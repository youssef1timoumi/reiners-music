//! A whole playlist or album played in a Discord voice channel, apart from what plays here.
//! Only in builds made for it (`discord_bridge::ENABLED`).
//!
//! The bot plays it by itself: the songs are opened and encoded here one after another, much
//! faster than they play, and sent to its bridge, which keeps them till they're over. Once
//! they're all there this app can close and the music goes on. The bridge is asked now and
//! then what plays, so an app opened later shows and controls it too.

use std::num::NonZero;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use crossbeam_channel::{Receiver, RecvTimeoutError, SendTimeoutError, Sender, TryRecvError, bounded};
use serde::Deserialize;

use crate::backend::Backend;
use crate::discord_voice::{FRAME, Packer, QUEUE_SHOWN, Session, Song, Speaker, Unsent, Upload, describe};
use crate::model::{Target, Track};
use crate::stream::Shared as SongStream;

const RATE: u32 = 48_000;
/// How often a wait looks whether it's still wanted.
const LOOK: Duration = Duration::from_millis(50);
/// Songs in a row that won't play before it gives up.
const GIVE_UP: u32 = 5;
/// How many times one song is opened, the first included.
const TRIES: u32 = 4;
/// The bridge takes no more songs than this, and none longer.
const MAX_SONGS: usize = 1000;
const MAX_SECONDS: u32 = 3600;
/// How many times a connection that broke is made again.
const RECONNECTS: u32 = 6;
/// How often the bridge is asked what plays: while something does, and else.
const ASK_OFTEN: Duration = Duration::from_secs(2);
const ASK_SELDOM: Duration = Duration::from_secs(20);

/// What's playing there, for the UI, as the bridge says it.
#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
pub struct Playing {
    /// The bridge's name for it; empty till the bot has joined.
    pub id: String,
    pub title: String,
    /// The song, once it's started.
    pub song: Option<String>,
    pub paused: bool,
    /// Songs there, of how many, and whether no more are coming.
    pub have: usize,
    pub count: usize,
    pub sent: bool,
}

#[derive(Default)]
struct State {
    playing: Option<Playing>,
    error: Option<String>,
    /// The one being sent from here.
    run: Option<Arc<Run>>,
    asked: Option<Instant>,
    asking: bool,
}

/// One playlist being sent.
#[derive(Default)]
struct Run {
    stop: AtomicBool,
}

impl Run {
    fn stopped(&self) -> bool {
        self.stop.load(Ordering::Relaxed)
    }
}

pub struct Player {
    backend: Backend,
    state: Arc<Mutex<State>>,
}

/// Changes the state, unless another playlist has taken `run`'s place.
fn tell(state: &Mutex<State>, backend: &Backend, run: &Arc<Run>, change: impl FnOnce(&mut State)) {
    let mut state = state.lock().unwrap();
    if state.run.as_ref().is_some_and(|r| Arc::ptr_eq(r, run)) {
        change(&mut state);
    }
    drop(state);
    backend.wake();
}

/// What the bridge says plays, over what's known here. One still starting isn't there yet.
fn learn(state: &mut State, list: Vec<Playing>) {
    if state.playing.as_ref().is_none_or(|p| !p.id.is_empty()) {
        state.playing = list.into_iter().next();
    }
}

impl Player {
    pub fn new(backend: Backend) -> Self {
        Self { backend, state: Arc::default() }
    }

    pub fn playing(&self) -> Option<Playing> {
        self.state.lock().unwrap().playing.clone()
    }

    pub fn take_error(&self) -> Option<String> {
        self.state.lock().unwrap().error.take()
    }

    /// Asks the bridge what plays, when it's time.
    pub fn follow(&self) {
        let Some((base, key)) = crate::discord_bridge::access() else { return };
        {
            let mut state = self.state.lock().unwrap();
            let every = if state.playing.is_some() { ASK_OFTEN } else { ASK_SELDOM };
            if state.asking || state.asked.is_some_and(|t| t.elapsed() < every) {
                return;
            }
            state.asking = true;
            state.asked = Some(Instant::now());
        }
        let (http, state, backend) = (self.backend.http(), self.state.clone(), self.backend.clone());
        self.backend.spawn(async move {
            let asked = http.get(format!("{base}/discord/v1/playing")).bearer_auth(key).timeout(Duration::from_secs(10)).send();
            let list = match asked.await.and_then(reqwest::Response::error_for_status) {
                Ok(reply) => reply.json::<Vec<Playing>>().await.ok(),
                Err(_) => None,
            };
            let mut state = state.lock().unwrap();
            state.asking = false;
            let before = state.playing.clone();
            if let Some(list) = list {
                learn(&mut state, list);
            }
            if state.playing != before {
                backend.wake();
            }
        });
    }

    /// Plays all of `target` in `speaker`, in place of what played there.
    pub fn play(&self, target: Target, title: String, speaker: Speaker, hide_explicit: bool) {
        self.stop();
        let run = Arc::new(Run::default());
        {
            let mut state = self.state.lock().unwrap();
            state.playing = Some(Playing { title: title.clone(), ..Default::default() });
            state.error = None;
            state.run = Some(run.clone());
        }
        let (backend, state) = (self.backend.clone(), self.state.clone());
        let spawned = std::thread::Builder::new().name("discord-playlist".into()).spawn(move || {
            let done = perform(&run, &backend, &state, &target, &title, &speaker, hide_explicit);
            let stopped = run.stop.swap(true, Ordering::Relaxed);
            match done {
                // All there: the bot goes on with it.
                Ok(true) => log::info!("discord playlist: all sent"),
                Ok(false) => tell(&state, &backend, &run, |s| s.playing = None),
                Err(e) => {
                    log::warn!("discord playlist: {e}");
                    tell(&state, &backend, &run, |s| {
                        s.playing = None;
                        // Stopped by hand, nothing went wrong.
                        s.error = (!stopped).then_some(e);
                    });
                }
            }
        });
        if let Err(e) = spawned {
            let mut state = self.state.lock().unwrap();
            state.playing = None;
            state.error = Some(e.to_string());
        }
    }

    fn ask(&self, what: &str) {
        let (Some((base, key)), Some(p)) = (crate::discord_bridge::access(), self.playing()) else { return };
        if p.id.is_empty() {
            return;
        }
        let (http, state) = (self.backend.http(), self.state.clone());
        let url = format!("{base}/discord/v1/playing/{}/{what}", p.id);
        self.backend.spawn(async move {
            if let Err(e) = http.post(url).bearer_auth(key).timeout(Duration::from_secs(10)).send().await {
                log::warn!("discord playlist: {}", e.without_url());
            }
            // What came of it.
            state.lock().unwrap().asked = None;
        });
    }

    /// On to the next song.
    pub fn next(&self) {
        self.ask("skip");
    }

    /// Pauses it, or goes on.
    pub fn pause(&self) {
        let Some(paused) = self.playing().map(|p| p.paused) else { return };
        self.ask(if paused { "resume" } else { "pause" });
        if let Some(p) = &mut self.state.lock().unwrap().playing {
            p.paused = !paused;
        }
    }

    /// Stops it, and the bot leaves.
    pub fn stop(&self) {
        self.ask("stop");
        self.leave();
        self.state.lock().unwrap().playing = None;
    }

    /// No more is sent from here: what's there plays on.
    fn leave(&self) {
        if let Some(run) = self.state.lock().unwrap().run.take() {
            run.stop.store(true, Ordering::Relaxed);
        }
    }
}

impl Drop for Player {
    fn drop(&mut self) {
        self.leave();
    }
}

/// `work`'s answer; `None` if it was stopped meanwhile.
fn wait<T>(run: &Run, work: &Receiver<T>) -> Option<T> {
    loop {
        match work.recv_timeout(LOOK) {
            Ok(v) => return Some(v),
            Err(RecvTimeoutError::Timeout) if !run.stopped() => {}
            Err(_) => return None,
        }
    }
}

type Opening = Receiver<anyhow::Result<Arc<SongStream>>>;

fn open(backend: &Backend, track: &Track, ahead: bool) -> Opening {
    let (tx, rx) = bounded(1);
    let (this, id) = (backend.clone(), track.id.clone());
    backend.spawn(async move {
        let _ = tx.send(this.open_song(&id, ahead).await);
    });
    rx
}

/// Sends it all: whether it got there, or was stopped or over before. The error is for people.
fn perform(run: &Arc<Run>, backend: &Backend, state: &Mutex<State>, target: &Target, title: &str, speaker: &Speaker, hide_explicit: bool) -> Result<bool, String> {
    let (tx, rx) = bounded(1);
    let (this, wanted) = (backend.clone(), target.clone());
    backend.spawn(async move {
        let _ = tx.send(this.songs_of(&wanted).await);
    });
    let Some(found) = wait(run, &rx) else { return Ok(false) };
    let (_, mut tracks) = found.map_err(|e| format!("{e:#}"))?;
    tracks.retain(|t| !t.id.is_empty() && !(hide_explicit && t.explicit) && t.duration.is_none_or(|d| d <= MAX_SECONDS));
    tracks.truncate(MAX_SONGS);
    if tracks.is_empty() {
        return Err(crate::tr!("discord-list-empty").to_owned());
    }
    let count = tracks.len();
    let mut session = Session::begin_list(speaker, title, count).map_err(|e| {
        log::warn!("discord playlist: {e:#}");
        describe(&e)
    })?;
    let id = session.list_id().to_owned();
    log::info!("discord playlist: {count} songs");
    tell(state, backend, run, |s| {
        if let Some(p) = &mut s.playing {
            (p.id, p.count) = (id.clone(), count);
        }
    });
    // The songs are made ready on a thread of their own, so the connection never waits.
    let (ready, songs) = bounded(1);
    let maker = std::thread::Builder::new().name("discord-songs".into()).spawn({
        let (run, backend) = (run.clone(), backend.clone());
        move || encode_all(&run, &backend, &tracks, &ready)
    });
    let maker = maker.map_err(|e| e.to_string())?;
    let mut upload = Upload::default();
    let mut broken = 0;
    loop {
        let next = || match songs.try_recv() {
            Ok(song) => Some(Some(song)),
            Err(TryRecvError::Empty) => None,
            Err(TryRecvError::Disconnected) => Some(None),
        };
        match session.send_list(&mut upload, &run.stop, next) {
            Ok(()) => break,
            Err(Unsent::Stopped) => return Ok(false),
            Err(Unsent::Over(why)) if why.is_empty() => return Ok(false),
            Err(Unsent::Over(why)) => return Err(why),
            Err(Unsent::Lost(e)) => log::info!("discord playlist: connecting again ({e:#})"),
        }
        session = loop {
            broken += 1;
            if broken > RECONNECTS {
                return Err(crate::tr!("discord-list-cut").to_owned());
            }
            let until = Instant::now() + Duration::from_secs(1 << broken.min(4));
            while Instant::now() < until {
                if run.stopped() {
                    return Ok(false);
                }
                std::thread::sleep(LOOK);
            }
            match Session::resume_list(speaker, &id) {
                Ok(session) => break session,
                Err(e) if crate::discord_voice::refused(&e) => return Ok(false),
                Err(e) => log::info!("discord playlist: {e:#}"),
            }
        };
    }
    match maker.join() {
        Ok(true) => Ok(true),
        _ => Err(crate::tr!("discord-list-wont-play").to_owned()),
    }
}

/// Makes the songs ready one by one. False when none would play, or too many in a row.
fn encode_all(run: &Run, backend: &Backend, tracks: &[Track], ready: &Sender<(Song, Vec<Vec<u8>>)>) -> bool {
    let mut ahead: Option<Opening> = None;
    let mut failed = 0;
    let mut any = false;
    for (i, track) in tracks.iter().enumerate() {
        let opening = ahead.take();
        ahead = tracks.get(i + 1).map(|t| open(backend, t, true));
        match encode_song(run, backend, track, opening) {
            Ok(None) => return true,
            Ok(Some(sound)) => {
                (failed, any) = (0, true);
                let after = tracks.iter().skip(i + 1).take(QUEUE_SHOWN);
                let song = Song {
                    id: track.id.clone(),
                    title: track.title.clone(),
                    artist: track.artist_line(),
                    album: track.album.as_ref().map(|a| a.name.clone()).unwrap_or_default(),
                    seconds: track.duration,
                    queue: after.map(|t| (t.title.clone(), t.artist_line())).collect(),
                    skipped: false,
                };
                let mut sending = (song, sound);
                loop {
                    match ready.send_timeout(sending, LOOK) {
                        Ok(()) => break,
                        Err(SendTimeoutError::Timeout(back)) if !run.stopped() => sending = back,
                        Err(_) => return true,
                    }
                }
            }
            Err(e) => {
                log::warn!("discord playlist: {} won't play: {e:#}", track.id);
                failed += 1;
                if failed >= GIVE_UP {
                    return false;
                }
            }
        }
    }
    any
}

/// One song to its end, as the bridge takes it; `None` when stopped. One whose download is
/// refused on the way goes on from there, from the next source in line. `opening`: opened ahead.
fn encode_song(run: &Run, backend: &Backend, track: &Track, mut opening: Option<Opening>) -> anyhow::Result<Option<Vec<Vec<u8>>>> {
    let mut packer = Packer::new()?;
    let mut at = Duration::ZERO;
    let mut tries = 0;
    loop {
        tries += 1;
        let work = opening.take().unwrap_or_else(|| open(backend, track, false));
        let Some(opened) = wait(run, &work) else { return Ok(None) };
        let tried = opened.and_then(|shared| {
            let mut source = crate::stream::decoder(shared.clone(), !at.is_zero())?;
            if !at.is_zero() {
                rodio::Source::try_seek(&mut source, at).map_err(|e| anyhow::anyhow!("seek: {e}"))?;
            }
            Ok((shared, source))
        });
        let (shared, source) = match tried {
            Ok(ready) => ready,
            Err(e) if tries < TRIES => {
                log::info!("discord playlist: opening {} again ({e:#})", track.id);
                continue;
            }
            Err(e) => return Err(e),
        };
        let gain = shared.loudness_db.map_or(1.0, |db| 10f32.powf(-db / 20.0)).min(1.0);
        let Some(took) = encode(run, source, gain, &mut packer)? else { return Ok(None) };
        at += took;
        match shared.error() {
            Some(e) if tries < TRIES => log::info!("discord playlist: {} goes on from {at:?} ({e})", track.id),
            Some(e) if at.is_zero() => anyhow::bail!("{e}"),
            _ => return Ok(Some(packer.finish())),
        }
    }
}

/// Encodes `source`: how much there was. `None` when stopped.
fn encode<S: rodio::Source>(run: &Run, source: S, gain: f32, packer: &mut Packer) -> anyhow::Result<Option<Duration>> {
    let mut source = rodio::source::UniformSourceIterator::new(source, NonZero::new(2).unwrap(), NonZero::new(RATE).unwrap());
    let mut frames = 0;
    let mut samples = Vec::with_capacity(FRAME * 2);
    loop {
        if run.stopped() {
            return Ok(None);
        }
        samples.clear();
        samples.extend(source.by_ref().take(FRAME * 2).map(|s| (s * gain).clamp(-1.0, 1.0)));
        if samples.is_empty() {
            return Ok(Some(Duration::from_millis(20) * frames));
        }
        // Whole frames, so the next song's sides aren't swapped.
        samples.resize(FRAME * 2, 0.0);
        packer.add(&samples)?;
        frames += 1;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn one(id: &str) -> Playing {
        Playing { id: id.into(), title: "Mine".into(), ..Default::default() }
    }

    #[test]
    fn a_song_is_encoded_whole_and_stops_when_told() {
        let tone = || rodio::buffer::SamplesBuffer::new(NonZero::new(2).unwrap(), NonZero::new(RATE).unwrap(), vec![0.3; FRAME * 2 * 100 + 10]);
        let run = Run::default();
        let mut packer = Packer::new().unwrap();
        assert_eq!(encode(&run, tone(), 1.0, &mut packer).unwrap(), Some(Duration::from_millis(2020)));
        assert!(!packer.finish().is_empty());
        run.stop.store(true, Ordering::Relaxed);
        assert_eq!(encode(&run, tone(), 1.0, &mut Packer::new().unwrap()).unwrap(), None);
    }

    #[test]
    fn what_the_bridge_says_plays_is_shown_but_not_over_one_that_starts() {
        let mut state = State::default();
        // An app opened later learns of it.
        learn(&mut state, vec![one("a")]);
        assert_eq!(state.playing, Some(one("a")));
        learn(&mut state, vec![]);
        assert_eq!(state.playing, None);
        state.playing = Some(one(""));
        learn(&mut state, vec![one("old")]);
        assert_eq!(state.playing, Some(one("")));
    }

    #[test]
    fn the_bridges_words_are_read() {
        let said = r#"[{"id":"00ff","guild":"1","channel":"2","name":"General","title":"Mine","song":null,"paused":false,"have":3,"count":9,"sent":false}]"#;
        let list: Vec<Playing> = serde_json::from_str(said).unwrap();
        assert_eq!((list[0].have, list[0].count, list[0].song.as_deref()), (3, 9, None));
    }
}
