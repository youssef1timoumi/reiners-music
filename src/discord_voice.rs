//! A Discord voice channel as an output device: Reiner's AI joins it and plays what plays
//! here. Only in builds made for it (`discord_bridge::ENABLED`).
//!
//! The same mixed, equalized samples a sound card gets go out as 20 ms Opus packets over a
//! WebSocket to the bot's bridge (`discord_bridge`), which hands them to Discord as they
//! are. They run `LEAD` ahead of what's heard; the bridge says how much it holds, which
//! keeps the two clocks together. A pause, seek or skip empties what it holds, so it's
//! heard in the channel at once.

use std::sync::{Arc, LazyLock, Mutex};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use anyhow::{Context, anyhow, bail};
use crossbeam_channel::{Receiver, Sender, unbounded};
use futures_util::{SinkExt, StreamExt};
use rusty_opus::{Application, OpusEncoder};
use serde_json::{Value, json};
use tokio::net::TcpStream;
use tokio_tungstenite::tungstenite::client::IntoClientRequest;
use tokio_tungstenite::tungstenite::{Error as WsError, Message};
use tokio_tungstenite::{MaybeTlsStream, WebSocketStream};

/// Discord plays 48 kHz stereo.
pub const RATE: u32 = 48_000;
/// Samples per side in a packet: 20 ms, the length Discord sends.
pub const FRAME: usize = 960;
const PACKET: Duration = Duration::from_millis(20);
/// Discord's best for a server without boosts.
const BITRATE: i32 = 128_000;
/// The most a packet may be, as Opus has it.
const MAX_PACKET: usize = 1275;
/// How far ahead of what's heard the packets run, for the network's hiccups.
const LEAD: Duration = Duration::from_millis(800);
/// How long after it's sent the channel hears a sample.
pub const LATENCY: Duration = Duration::from_millis(950);
/// The bridge joins the channel before it answers.
const CONNECT_WAIT: Duration = Duration::from_secs(20);
/// The bridge says how much it holds every second: this long without it, it's gone.
const SILENT_FOR: Duration = Duration::from_secs(12);

/// How long one message may take to leave.
const STUCK_FOR: Duration = Duration::from_secs(5);

/// A voice channel, and how to reach it.
#[derive(Clone, Debug, PartialEq)]
pub struct Speaker {
    /// `<server>-<channel>`, Discord's IDs.
    pub id: String,
    pub name: String,
    pub guild: String,
    pub channel: String,
}

/// How much of the queue the bot's message lists.
pub const QUEUE_SHOWN: usize = 5;

/// The song playing, which the bot posts in the channel's chat.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Song {
    pub id: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub seconds: Option<u32>,
    /// The titles and artists of the songs after it in its playlist or album, the first
    /// `QUEUE_SHOWN`.
    pub queue: Vec<(String, String)>,
    /// The song before it was changed before its end.
    pub skipped: bool,
}

/// Where a stream finds the song it's playing.
pub type NowCell = Arc<Mutex<Option<Song>>>;

/// The one playing here, for Discord as this app's output.
static NOW: LazyLock<NowCell> = LazyLock::new(NowCell::default);

pub fn now_here() -> NowCell {
    NOW.clone()
}

pub fn set_now(song: Option<Song>) {
    let mut now = NOW.lock().unwrap();
    if *now != song {
        *now = song;
    }
}

impl Song {
    /// The message that says so. The bridge takes 16 KB at most, so long names are cut.
    fn message(&self) -> String {
        let cut = |s: &str, max: usize| s.chars().filter(|c| !c.is_control()).take(max).collect::<String>();
        let queue: Vec<_> = self.queue.iter().take(QUEUE_SHOWN).map(|(title, artist)| json!({ "title": cut(title, 70), "artist": cut(artist, 50) })).collect();
        let now = json!({
            "id": cut(&self.id, 20), "title": cut(&self.title, 120), "artist": cut(&self.artist, 100),
            "album": cut(&self.album, 60), "seconds": self.seconds, "queue": queue,
        });
        if self.skipped { json!({ "now": now, "skipped": true }) } else { json!({ "now": now }) }.to_string()
    }
}

type Ws = WebSocketStream<MaybeTlsStream<TcpStream>>;

/// Why the bridge said no, for people.
#[derive(Debug)]
struct Refused(String);

impl std::fmt::Display for Refused {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for Refused {}

/// Whether the bridge itself said no, rather than the network.
pub fn refused(e: &anyhow::Error) -> bool {
    e.is::<Refused>()
}

pub fn describe(e: &anyhow::Error) -> String {
    match e.downcast_ref::<Refused>() {
        Some(r) => r.0.clone(),
        None => crate::tr!("discord-out-unreachable").to_owned(),
    }
}

/// The bridge's WebSocket `path` for `speaker`, under the music server's address.
fn socket_url(server: &str, path: &str, speaker: &Speaker, more: Option<(&str, &str)>) -> anyhow::Result<url::Url> {
    let base = crate::account::normalize(server).ok_or_else(|| Refused(crate::tr!("account-bad-server").to_owned()))?;
    // "https" to "wss", and "http" (only ever to this computer) to "ws".
    let base = base.replacen("http", "ws", 1);
    Ok(url::Url::parse_with_params(&format!("{base}/discord/v1/{path}"), [("guild", speaker.guild.as_str()), ("channel", &speaker.channel)].into_iter().chain(more))?)
}

/// In the channel, ready to play.
pub struct Session {
    rt: tokio::runtime::Runtime,
    ws: Ws,
    /// What the bridge said once it was ready.
    hello: Value,
}

impl Session {
    /// The bot joins the channel: blocks till it has.
    pub fn connect(speaker: &Speaker) -> anyhow::Result<Self> {
        Self::open("stream", speaker, None, None)
    }

    /// The bot joins for a playlist of `count` songs, which `send_list` then sends.
    pub fn begin_list(speaker: &Speaker, title: &str, count: usize) -> anyhow::Result<Self> {
        let title: String = title.chars().take(100).collect();
        Self::open("list", speaker, Some(("count", &count.to_string())), Some(json!({ "list": title }).to_string()))
    }

    /// Back to the playlist `id` after its connection broke.
    pub fn resume_list(speaker: &Speaker, id: &str) -> anyhow::Result<Self> {
        Self::open("list", speaker, Some(("again", id)), None)
    }

    /// What the bridge calls the playlist.
    pub fn list_id(&self) -> &str {
        self.hello["id"].as_str().unwrap_or_default()
    }

    fn open(path: &str, speaker: &Speaker, more: Option<(&str, &str)>, first: Option<String>) -> anyhow::Result<Self> {
        let (server, key) = crate::discord_bridge::access().ok_or_else(|| Refused(crate::tr!("discord-out-bad-key").to_owned()))?;
        let url = socket_url(&server, path, speaker, more)?;
        let rt = tokio::runtime::Builder::new_current_thread().enable_all().build()?;
        let (ws, hello) = rt.block_on(async {
            tokio::time::timeout(CONNECT_WAIT, async {
                let mut request = url.as_str().into_client_request()?;
                // In a header, never the address: addresses end up in logs.
                request.headers_mut().insert("Authorization", format!("Bearer {key}").parse()?);
                let host = url.host_str().unwrap_or_default().to_owned();
                let tcp = crate::proxy::connect(&host, url.port_or_known_default().unwrap_or(443)).await?;
                let _ = tcp.set_nodelay(true);
                let (mut ws, _) = tokio_tungstenite::client_async_tls(request, tcp).await.map_err(refusal)?;
                if let Some(first) = first {
                    ws.send(Message::text(first)).await?;
                }
                loop {
                    match ws.next().await.context("hung up")? {
                        Ok(Message::Text(t)) => {
                            let said = serde_json::from_str::<Value>(&t).unwrap_or_default();
                            if said["ready"] == true {
                                return Ok((ws, said));
                            }
                        }
                        Ok(Message::Close(why)) => {
                            let why = why.map(|w| w.reason.to_string()).filter(|w| !w.is_empty());
                            bail!(Refused(why.unwrap_or_else(|| crate::tr!("discord-out-unreachable").to_owned())));
                        }
                        Ok(_) => {}
                        Err(e) => return Err(e.into()),
                    }
                }
            })
            .await
            .map_err(|_| anyhow!("timed out"))?
        })?;
        Ok(Self { rt, ws, hello })
    }

    /// Sends the songs `next` hands over till there are no more (`Some(None)`); `None` is
    /// not yet. `upload` is where it got to, to go on over another connection.
    pub fn send_list(&mut self, upload: &mut Upload, stop: &AtomicBool, next: impl FnMut() -> Option<Option<Ready>>) -> Result<(), Unsent> {
        let Self { rt, ws, hello } = self;
        upload.heard(hello);
        let sent = rt.block_on(send_songs(ws, upload, stop, next));
        rt.block_on(async { tokio::time::timeout(Duration::from_secs(2), ws.close(None)).await.ok() });
        sent
    }

    /// `now`: the song `source` is playing, which the bot is told.
    pub fn play<S>(self, source: S, now: NowCell, lost: impl Fn() + Send + 'static) -> anyhow::Result<Stream>
    where
        S: rodio::Source + Send + 'static,
    {
        let encoder = encoder()?;
        let (ctl, ctls) = unbounded();
        let stop = Arc::new(AtomicBool::new(false));
        std::thread::Builder::new().name("discord-voice".into()).spawn({
            let stop = stop.clone();
            move || {
                let Self { rt, mut ws, .. } = self;
                let gone = rt.block_on(run(&mut ws, source, encoder, &now, &stop, &ctls));
                // The mixer is handed back by now (it went with `source`). A goodbye, so
                // the bot leaves at once; a hung connection doesn't hold it up.
                rt.block_on(async { tokio::time::timeout(Duration::from_secs(2), ws.close(None)).await.ok() });
                if let Err(e) = gone {
                    log::warn!("discord voice: {e:#}");
                    lost();
                }
            }
        })?;
        Ok(Stream { ctl, stop })
    }
}

/// The handshake's "no" in words.
fn refusal(e: WsError) -> anyhow::Error {
    let WsError::Http(reply) = &e else { return e.into() };
    let said = reply.body().as_ref().and_then(|b| serde_json::from_slice::<Value>(b).ok()).and_then(|v| v["error"].as_str().map(str::to_owned));
    match (reply.status().as_u16(), said) {
        (401, _) => Refused(crate::tr!("discord-out-bad-key").to_owned()).into(),
        (_, Some(why)) => Refused(why).into(),
        _ => e.into(),
    }
}

fn encoder() -> anyhow::Result<OpusEncoder> {
    let mut encoder = OpusEncoder::new(RATE as i32, 2, Application::Audio).map_err(|e| anyhow!("{e:?}"))?;
    encoder.bitrate_bps = BITRATE;
    Ok(encoder)
}

/// A song's sound as the bridge takes it for a playlist: its packets, each behind its length,
/// in messages no longer than it reads.
pub struct Packer {
    encoder: OpusEncoder,
    done: Vec<Vec<u8>>,
    filling: Vec<u8>,
}

/// The bridge reads 16 KB at most.
const MAX_MESSAGE: usize = 16_000;

impl Packer {
    pub fn new() -> anyhow::Result<Self> {
        Ok(Self { encoder: encoder()?, done: Vec::new(), filling: Vec::new() })
    }

    /// `frame`: 20 ms of stereo.
    pub fn add(&mut self, frame: &[f32]) -> anyhow::Result<()> {
        let mut packet = [0u8; MAX_PACKET];
        let len = self.encoder.encode(frame, FRAME, &mut packet).map_err(|e| anyhow!("encoding: {e:?}"))?;
        if self.filling.len() + 2 + len > MAX_MESSAGE {
            self.done.push(std::mem::take(&mut self.filling));
        }
        self.filling.extend_from_slice(&u16::try_from(len)?.to_be_bytes());
        self.filling.extend_from_slice(&packet[..len]);
        Ok(())
    }

    pub fn finish(mut self) -> Vec<Vec<u8>> {
        if !self.filling.is_empty() {
            self.done.push(self.filling);
        }
        self.done
    }
}

/// Why a playlist's songs aren't all there.
pub enum Unsent {
    /// Asked to stop.
    Stopped,
    /// The bridge ended it, and why if it wasn't asked to.
    Over(String),
    /// The connection broke: another may go on.
    Lost(anyhow::Error),
}

/// A song and its sound, as `Packer` made it.
pub type Ready = (Song, Vec<Vec<u8>>);

/// How far a playlist being sent is.
#[derive(Default)]
pub struct Upload {
    /// Songs handed over so far, the one on its way included.
    taken: u64,
    on_its_way: Option<Ready>,
    /// Songs the bridge has whole, and whether it has room for more.
    have: u64,
    room: bool,
}

impl Upload {
    fn heard(&mut self, said: &Value) {
        if let Some(have) = said["have"].as_u64() {
            self.have = have;
        }
        if let Some(room) = said["room"].as_bool() {
            self.room = room;
        }
        if self.have >= self.taken {
            self.on_its_way = None;
        }
    }
}

async fn send_songs(ws: &mut Ws, upload: &mut Upload, stop: &AtomicBool, mut next: impl FnMut() -> Option<Option<Ready>>) -> Result<(), Unsent> {
    // Whether the one on its way was sent over this connection.
    let mut sent = false;
    let mut heard = Instant::now();
    let mut tick = tokio::time::interval(Duration::from_millis(20));
    tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    loop {
        tokio::select! {
            got = ws.next() => {
                match got {
                    Some(Ok(Message::Text(t))) => upload.heard(&serde_json::from_str(&t).unwrap_or_default()),
                    // A goodbye is the bridge's own; anything else is the network.
                    Some(Ok(Message::Close(Some(why)))) if u16::from(why.code) == 1000 => return Err(Unsent::Over(why.reason.to_string())),
                    Some(Ok(Message::Close(_))) | None => return Err(Unsent::Lost(anyhow!("hung up"))),
                    Some(Ok(_)) => {}
                    Some(Err(e)) => return Err(Unsent::Lost(e.into())),
                }
                heard = Instant::now();
            }
            _ = tick.tick() => {}
        }
        if stop.load(Ordering::Relaxed) {
            return Err(Unsent::Stopped);
        }
        if heard.elapsed() > SILENT_FOR {
            return Err(Unsent::Lost(anyhow!("the bridge stopped answering")));
        }
        if upload.on_its_way.is_none() {
            match next() {
                None => continue,
                Some(None) => return send(ws, Message::text(json!({ "done": true }).to_string()), stop).await.map_err(Unsent::Lost),
                Some(Some(song)) => {
                    upload.taken += 1;
                    upload.on_its_way = Some(song);
                    sent = false;
                }
            }
        }
        if let Some((song, sound)) = upload.on_its_way.as_ref().filter(|_| !sent && upload.room) {
            let end = Message::text(json!({ "end": true }).to_string());
            let messages = std::iter::once(Message::text(song.message())).chain(sound.iter().map(|s| Message::binary(s.clone()))).chain([end]);
            for message in messages {
                send(ws, message, stop).await.map_err(Unsent::Lost)?;
                if stop.load(Ordering::Relaxed) {
                    return Err(Unsent::Stopped);
                }
            }
            sent = true;
            heard = Instant::now();
        }
    }
}

enum Ctl {
    Flush,
    Volume(f32),
}

/// When each packet is due: ahead of the clock, nudged by what the bridge holds.
struct Pace {
    started: Instant,
    sent: u32,
}

impl Pace {
    fn new(now: Instant) -> Self {
        Self { started: now, sent: 0 }
    }

    fn due(&self, now: Instant, ahead: Duration) -> bool {
        PACKET * self.sent < now.saturating_duration_since(self.started) + ahead
    }

    /// The bridge holds `held`: one packet more or less brings it back towards `LEAD`.
    fn held(&mut self, held: Duration) {
        if held < LEAD / 2 {
            self.sent = self.sent.saturating_sub(1);
        } else if held > LEAD * 3 / 2 {
            self.sent += 1;
        }
    }
}

/// Sends `message`, unless it's stopped first. A connection that froze takes nothing more,
/// and waiting on it would keep the music from every other output.
async fn send<W>(ws: &mut W, message: Message, stop: &AtomicBool) -> anyhow::Result<()>
where
    W: futures_util::Sink<Message, Error = WsError> + Unpin,
{
    let started = Instant::now();
    let mut sending = ws.send(message);
    loop {
        match tokio::time::timeout(Duration::from_millis(20), &mut sending).await {
            Ok(sent) => return Ok(sent?),
            Err(_) if stop.load(Ordering::Relaxed) => return Ok(()),
            Err(_) => anyhow::ensure!(started.elapsed() < STUCK_FOR, "the connection froze"),
        }
    }
}

/// Sends until it's stopped (`Ok`) or the connection goes (`Err`).
async fn run<S: rodio::Source>(ws: &mut Ws, source: S, mut encoder: OpusEncoder, playing: &NowCell, stop: &AtomicBool, ctls: &Receiver<Ctl>) -> anyhow::Result<()> {
    let mut source = rodio::source::UniformSourceIterator::new(source, std::num::NonZero::new(2).unwrap(), std::num::NonZero::new(RATE).unwrap());
    let mut frame = vec![0.0f32; FRAME * 2];
    let mut packet = [0u8; MAX_PACKET];
    let mut pace = Pace::new(Instant::now());
    // Silence isn't sent ahead of sound: paused, or a seek still finishing, the bot is
    // quiet by itself, and the first sound isn't queued behind it.
    let mut waiting = true;
    let mut volume = 1.0f32;
    let mut heard = Instant::now();
    let mut told: Option<Song> = None;
    let mut tick = tokio::time::interval(Duration::from_millis(5));
    tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    while !stop.load(Ordering::Relaxed) {
        tokio::select! {
            got = ws.next() => {
                match got.context("the bridge hung up")? {
                    Ok(Message::Text(t)) => {
                        let told = serde_json::from_str::<Value>(&t).unwrap_or_default();
                        if let Some(held) = told["held_ms"].as_u64().filter(|_| !waiting) {
                            pace.held(Duration::from_millis(held));
                        }
                    }
                    Ok(Message::Close(why)) => bail!("the bridge closed: {}", why.map(|w| w.reason.to_string()).unwrap_or_default()),
                    Ok(_) => {}
                    Err(e) => return Err(e.into()),
                }
                heard = Instant::now();
                continue;
            }
            _ = tick.tick() => {}
        }
        anyhow::ensure!(heard.elapsed() < SILENT_FOR, "the bridge stopped answering");
        let mut flush = false;
        for ctl in ctls.try_iter() {
            match ctl {
                Ctl::Flush => flush = true,
                Ctl::Volume(v) => volume = v.clamp(0.0, 1.0),
            }
        }
        if flush {
            send(ws, Message::text(json!({ "cmd": "flush" }).to_string()), stop).await?;
            waiting = true;
            pace = Pace::new(Instant::now());
        }
        while pace.due(Instant::now(), if waiting { Duration::ZERO } else { LEAD }) && ctls.is_empty() && !stop.load(Ordering::Relaxed) {
            frame.fill_with(|| source.next().unwrap_or(0.0));
            pace.sent += 1;
            if waiting {
                if frame.iter().all(|s| *s == 0.0) {
                    continue;
                }
                waiting = false;
                pace = Pace { started: Instant::now(), sent: 1 };
            }
            // Squared, as loudness is heard.
            frame.iter_mut().for_each(|s| *s = (*s * volume * volume).clamp(-1.0, 1.0));
            let len = encoder.encode(&frame, FRAME, &mut packet).map_err(|e| anyhow!("encoding: {e:?}"))?;
            send(ws, Message::binary(packet[..len].to_vec()), stop).await?;
        }
        // Once it's heard, not while it's still loading or paused.
        if !waiting {
            let now = playing.lock().unwrap().clone();
            if now.is_some() && now != told {
                send(ws, Message::text(now.as_ref().map(Song::message).unwrap_or_default()), stop).await?;
                told = now;
            }
        }
    }
    Ok(())
}

/// A voice channel playing. Dropping it stops the music and the bot leaves.
pub struct Stream {
    ctl: Sender<Ctl>,
    stop: Arc<AtomicBool>,
}

impl Stream {
    /// Drops what the bridge holds, so what's next is heard now.
    pub fn flush(&self) {
        let _ = self.ctl.send(Ctl::Flush);
    }

    pub fn set_volume(&self, v: f32) {
        let _ = self.ctl.send(Ctl::Volume(v));
    }
}

impl Drop for Stream {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Relaxed);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_stream_is_encrypted_and_its_address_names_only_the_channel() {
        let speaker = Speaker { id: String::new(), name: "General".into(), guild: "123456789012345678".into(), channel: "223456789012345678".into() };
        let url = socket_url("https://example.com/music/", "stream", &speaker, None).unwrap();
        assert_eq!(url.as_str(), "wss://example.com/music/discord/v1/stream?guild=123456789012345678&channel=223456789012345678");
        assert_eq!(socket_url("http://127.0.0.1:9", "list", &speaker, Some(("count", "2"))).unwrap().scheme(), "ws");
        assert!(socket_url("http://example.com", "stream", &speaker, None).is_err());
    }

    #[test]
    fn a_song_fits_in_a_message_however_long_its_name() {
        let long = "🎵".repeat(900);
        let song = Song { id: "dQw4w9WgXcQ".into(), title: long.clone(), artist: long.clone(), album: long.clone(), seconds: Some(197), queue: vec![(long.clone(), long); 40], skipped: true };
        assert!(song.message().len() < 16_384);
        assert!(song.message().starts_with("{\"now\":{") && song.message().ends_with(",\"skipped\":true}"));
    }

    #[test]
    fn a_songs_packets_come_in_messages_the_bridge_reads() {
        let mut packer = Packer::new().unwrap();
        let frame: Vec<f32> = (0..FRAME * 2).map(|i| ((i / 2) as f32 * 0.0576).sin() * 0.5).collect();
        (0..200).for_each(|_| packer.add(&frame).unwrap());
        let messages = packer.finish();
        assert!(messages.len() > 1 && messages.iter().all(|m| m.len() <= MAX_MESSAGE));
        let mut packets = 0;
        for message in &messages {
            let mut rest = message.as_slice();
            while let [a, b, after @ ..] = rest {
                rest = &after[usize::from(u16::from_be_bytes([*a, *b]))..];
                packets += 1;
            }
            assert!(rest.is_empty());
        }
        assert_eq!(packets, 200);
    }

    #[test]
    fn a_song_is_sent_again_unless_the_bridge_has_it() {
        let mut upload = Upload { taken: 3, on_its_way: Some((Song::default(), vec![vec![1]])), have: 2, room: true };
        upload.heard(&json!({ "room": false }));
        assert!(upload.on_its_way.is_some() && !upload.room);
        upload.heard(&json!({ "ready": true, "have": 2, "room": true }));
        assert!(upload.on_its_way.is_some() && upload.room);
        upload.heard(&json!({ "have": 3 }));
        assert!(upload.on_its_way.is_none());
    }

    #[test]
    fn a_frozen_connection_doesnt_hold_up_stopping() {
        // Takes nothing, ever.
        let frozen = || Box::pin(futures_util::sink::unfold((), |(), _: Message| std::future::pending::<Result<(), WsError>>()));
        let rt = tokio::runtime::Builder::new_current_thread().enable_all().build().unwrap();
        rt.block_on(async {
            let mut ws = frozen();
            let stop = AtomicBool::new(false);
            let started = Instant::now();
            let (sent, ()) = tokio::join!(send(&mut ws, Message::text("a"), &stop), async {
                tokio::time::sleep(Duration::from_millis(60)).await;
                stop.store(true, Ordering::Relaxed);
            });
            assert!(sent.is_ok() && started.elapsed() < Duration::from_secs(1));
            assert!(send(&mut frozen(), Message::text("a"), &AtomicBool::new(false)).await.is_err());
        });
    }

    #[test]
    fn packets_run_ahead_of_the_clock_and_follow_the_bridge() {
        let now = Instant::now();
        let mut pace = Pace::new(now);
        while pace.due(now, LEAD) {
            pace.sent += 1;
        }
        assert_eq!(pace.sent, 40);
        pace.held(LEAD);
        assert!(!pace.due(now, LEAD));
        pace.held(Duration::from_millis(100));
        assert!(pace.due(now, LEAD));
        pace.held(Duration::from_secs(3));
        assert!(!pace.due(now, LEAD));
    }

    #[test]
    fn a_packet_is_twenty_milliseconds_of_opus() {
        let pcm: Vec<f32> = (0..FRAME * 2).map(|i| ((i / 2) as f32 * 0.0576).sin() * 0.5).collect();
        let mut packet = [0u8; MAX_PACKET];
        let len = encoder().unwrap().encode(&pcm, FRAME, &mut packet).unwrap();
        let mut out = vec![0.0f32; 5760 * 2];
        let mut decoder = rusty_opus::OpusDecoder::new(RATE as i32, 2).unwrap();
        assert_eq!(decoder.decode(&packet[..len], 5760, &mut out).unwrap(), FRAME);
    }

    /// Plays 20 s of a tone to a bridge that's running, with a flush and a level change on
    /// the way: `DISCORD_TEST=<server>,<key>,<guild>,<channel> cargo test -- --ignored discord_bridge_live`
    #[test]
    #[ignore]
    fn discord_bridge_live() {
        let set = std::env::var("DISCORD_TEST").unwrap();
        let [server, key, guild, channel]: [&str; 4] = set.split(',').collect::<Vec<_>>().try_into().unwrap();
        crate::discord_bridge::set_access(Some((server.to_owned(), key.to_owned())));
        let speaker = Speaker { id: format!("{guild}-{channel}"), name: "Test".into(), guild: guild.into(), channel: channel.into() };
        let session = Session::connect(&speaker).map_err(|e| format!("{} ({e:#})", describe(&e))).unwrap();
        let lost = Arc::new(AtomicBool::new(false));
        let report = lost.clone();
        let stream = session.play(rodio::source::SineWave::new(440.0), now_here(), move || report.store(true, Ordering::Relaxed)).unwrap();
        set_now(Some(Song { id: "dQw4w9WgXcQ".into(), title: "A test".into(), artist: "Reiner's Music".into(), ..Default::default() }));
        std::thread::sleep(Duration::from_secs(8));
        stream.flush();
        std::thread::sleep(Duration::from_secs(4));
        stream.set_volume(0.5);
        std::thread::sleep(Duration::from_secs(8));
        assert!(!lost.load(Ordering::Relaxed));
        drop(stream);
        std::thread::sleep(Duration::from_secs(1));
    }
}
