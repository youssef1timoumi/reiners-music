//! Playlists changed from the linked phone (`phone.rs`): what it asks for is checked here,
//! and kept for a while, as YouTube Music goes on listing a playlist as it was for a
//! minute or two after taking a change. The phone sees the playlist as it now is.

use std::time::{Duration, Instant};

use serde::Deserialize;

use crate::backend::Collection;
use crate::model::{Card, Target, Track};
use crate::phone::{Song, is_video_id};

/// How long YouTube Music may go on listing the old state.
const LAG: Duration = Duration::from_secs(180);
/// Songs in one request, as many as YouTube Music takes at once.
const MAX_SONGS: usize = 200;
const MAX_TITLE: usize = 150;

/// A change YouTube Music took, for the window here to show too.
#[derive(Clone, Debug, PartialEq)]
pub enum Change {
    Created { songs: usize },
    Added { id: String, tracks: Vec<Track> },
    /// `(videoId, setVideoId)` each, the second empty when the song has no known entry.
    Removed { id: String, items: Vec<(String, String)> },
    Renamed { id: String, title: String },
    /// Its picture changed.
    Cover { id: String },
    Deleted { id: String },
}

#[derive(Deserialize)]
struct NewList {
    title: String,
    #[serde(default)]
    songs: Vec<Song>,
}

#[derive(Deserialize)]
struct Adding {
    songs: Vec<Song>,
    /// Also the ones it has already.
    #[serde(default)]
    again: bool,
}

#[derive(Deserialize)]
struct Removing {
    id: String,
    #[serde(default)]
    entry: Option<String>,
}

/// Playlists of the account's own: only these can be changed.
pub fn is_own_list_id(id: &str) -> bool {
    id.starts_with("PL") && is_video_id(id)
}

fn tracks(songs: Vec<Song>) -> Option<Vec<Track>> {
    (songs.len() <= MAX_SONGS && songs.iter().all(|s| is_video_id(&s.id))).then(|| songs.into_iter().map(Song::checked_track).collect())
}

/// A playlist's new name.
pub fn parse_title(body: &[u8]) -> Option<String> {
    parse_new(body).map(|(title, _)| title)
}

/// A new playlist's name and songs. YouTube Music refuses names with `<` or `>`.
pub fn parse_new(body: &[u8]) -> Option<(String, Vec<Track>)> {
    let new: NewList = serde_json::from_slice(body).ok()?;
    let title: String = new.title.chars().filter(|c| !c.is_control() && !matches!(c, '<' | '>')).collect();
    let title: String = title.trim().chars().take(MAX_TITLE).collect();
    (!title.is_empty()).then_some(())?;
    Some((title, tracks(new.songs)?))
}

/// Songs to add, and whether to add ones already there again.
pub fn parse_add(body: &[u8]) -> Option<(Vec<Track>, bool)> {
    let add: Adding = serde_json::from_slice(body).ok()?;
    let tracks = tracks(add.songs).filter(|t| !t.is_empty())?;
    Some((tracks, add.again))
}

/// The entry to take out, `(videoId, setVideoId)`.
pub fn parse_remove(body: &[u8]) -> Option<(String, String)> {
    let r: Removing = serde_json::from_slice(body).ok()?;
    let entry = r.entry.unwrap_or_default();
    (is_video_id(&r.id) && (entry.is_empty() || is_video_id(&entry))).then_some((r.id, entry))
}

enum Edit {
    Created(Card),
    Added(Track),
    Removed(String, String),
    Renamed(String),
    Deleted,
}

/// The phone's changes of the last minutes.
#[derive(Default)]
pub struct Edits {
    /// The sign-in they were made with (`Api::epoch`): another account has none of them.
    epoch: u64,
    /// Each with its playlist.
    edits: Vec<(String, Instant, Edit)>,
}

impl Edits {
    fn fresh(&mut self, epoch: u64) {
        if self.epoch != epoch {
            self.edits.clear();
            self.epoch = epoch;
        }
        self.edits.retain(|(_, at, _)| at.elapsed() < LAG);
    }

    pub fn created(&mut self, epoch: u64, id: &str, title: &str, songs: &[Track]) {
        self.fresh(epoch);
        let thumbs = songs.first().map(|t| t.thumbs.clone()).unwrap_or_default();
        let card = Card { title: title.to_owned(), subtitle: String::new(), thumbs, target: Target::Playlist(id.to_owned()), round: false, links: Vec::new(), album: None };
        self.edits.push((id.to_owned(), Instant::now(), Edit::Created(card)));
        self.added(epoch, id, songs);
    }

    pub fn added(&mut self, epoch: u64, id: &str, songs: &[Track]) {
        self.fresh(epoch);
        for t in songs {
            // Taken out by the song a moment ago: that hides every entry of it, this one too.
            self.edits.retain(|(l, _, e)| !(l == id && matches!(e, Edit::Removed(v, entry) if entry.is_empty() && *v == t.id) || l == id && matches!(e, Edit::Added(x) if x.id == t.id)));
            self.edits.push((id.to_owned(), Instant::now(), Edit::Added(t.clone())));
        }
    }

    pub fn removed(&mut self, epoch: u64, id: &str, video: &str, entry: &str) {
        self.fresh(epoch);
        self.edits.retain(|(l, _, e)| !(l == id && matches!(e, Edit::Added(t) if t.id == video)));
        self.edits.push((id.to_owned(), Instant::now(), Edit::Removed(video.to_owned(), entry.to_owned())));
    }

    pub fn renamed(&mut self, epoch: u64, id: &str, title: &str) {
        self.fresh(epoch);
        self.edits.retain(|(l, _, e)| !(l == id && matches!(e, Edit::Renamed(_))));
        self.edits.push((id.to_owned(), Instant::now(), Edit::Renamed(title.to_owned())));
    }

    pub fn deleted(&mut self, epoch: u64, id: &str) {
        self.fresh(epoch);
        self.edits.retain(|(l, ..)| l != id);
        self.edits.push((id.to_owned(), Instant::now(), Edit::Deleted));
    }

    /// A playlist as YouTube Music lists it, made what it is after the changes.
    pub fn apply(&mut self, epoch: u64, c: &mut Collection) {
        self.fresh(epoch);
        // One it lists by now needs no more help: taken out since, it stays out.
        self.edits.retain(|(l, _, e)| !(*l == c.id && matches!(e, Edit::Added(t) if c.tracks.iter().any(|x| x.id == t.id))));
        let entry = |c: &Collection, i: usize| c.set_ids.get(i).cloned().flatten().unwrap_or_default();
        for (list, _, e) in &self.edits {
            match e {
                _ if *list != c.id => {}
                Edit::Created(_) | Edit::Deleted => {}
                Edit::Renamed(title) => c.title.clone_from(title),
                Edit::Added(t) => {
                    c.set_ids.resize(c.tracks.len(), None);
                    c.tracks.push(t.clone());
                    c.set_ids.push(None);
                }
                Edit::Removed(video, gone) => {
                    let rows: Vec<usize> = (0..c.tracks.len()).filter(|&i| c.tracks[i].id == *video && (gone.is_empty() || entry(c, i) == *gone)).collect();
                    c.remove_rows(&rows);
                }
            }
        }
    }

    /// The library's playlists after the changes: ones made a moment ago that it doesn't
    /// list yet come first, and deleted ones go.
    pub fn apply_library(&mut self, epoch: u64, playlists: &mut Vec<Card>) {
        self.fresh(epoch);
        for (_, _, e) in &self.edits {
            if let Edit::Created(card) = e
                && !playlists.iter().any(|c| c.target == card.target)
            {
                playlists.insert(0, card.clone());
            }
        }
        for (id, _, e) in &self.edits {
            let is = |c: &Card| matches!(&c.target, Target::Playlist(p) if p == id);
            match e {
                Edit::Deleted => playlists.retain(|c| !is(c)),
                Edit::Renamed(title) => playlists.iter_mut().filter(|c| is(c)).for_each(|c| c.title.clone_from(title)),
                _ => {}
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn song(id: &str) -> Track {
        Track { id: id.to_owned(), title: id.to_owned(), ..Default::default() }
    }

    fn list(rows: &[(&str, &str)]) -> Collection {
        Collection {
            id: "PLx".into(),
            is_album: false,
            save_id: None,
            mix: None,
            title: "Mine".into(),
            subtitle: String::new(),
            artists: vec![],
            description: None,
            thumbs: vec![],
            tracks: rows.iter().map(|(id, _)| song(id)).collect(),
            set_ids: rows.iter().map(|(_, s)| Some((*s).to_owned())).collect(),
            count: None,
            owned: true,
            sorts: vec![],
        }
    }

    fn ids(c: &Collection) -> Vec<&str> {
        assert_eq!(c.tracks.len(), c.set_ids.len());
        c.tracks.iter().map(|t| t.id.as_str()).collect()
    }

    #[test]
    fn what_the_phone_asks_for_is_checked() {
        assert_eq!(parse_new(br#"{"title":"  Gym <3 "}"#), Some(("Gym 3".to_owned(), vec![])));
        assert_eq!(parse_new(br#"{"title":" <> "}"#), None);
        assert_eq!(parse_new(br#"{"title":"A","songs":[{"id":"../x","title":""}]}"#), None);
        assert!(parse_add(br#"{"songs":[]}"#).is_none());
        let (tracks, again) = parse_add(br#"{"songs":[{"id":"aaa","title":"A","cover":"file:///x"}],"again":true}"#).unwrap();
        assert!(again && tracks[0].thumbs.is_empty());
        assert_eq!(parse_remove(br#"{"id":"aaa","entry":"56B4"}"#), Some(("aaa".to_owned(), "56B4".to_owned())));
        assert_eq!(parse_remove(br#"{"id":"aaa","entry":"a b"}"#), None);
        assert!(is_own_list_id("PLabc_-1"));
        for bad in ["LM", "RDabc", "PL/../x", "OLAK5uy", ""] {
            assert!(!is_own_list_id(bad), "{bad}");
        }
    }

    #[test]
    fn an_old_list_is_shown_with_the_changes() {
        let mut e = Edits::default();
        e.added(1, "PLx", &[song("c")]);
        e.removed(1, "PLx", "a", "s1");
        e.added(1, "PLother", &[song("z")]);
        // The same song's other entry stays.
        let mut c = list(&[("a", "s1"), ("b", "s2"), ("a", "s3")]);
        e.apply(1, &mut c);
        assert_eq!(ids(&c), ["b", "a", "c"]);
        // Another account has none of it.
        let mut c = list(&[("a", "s1")]);
        e.apply(2, &mut c);
        assert_eq!(ids(&c), ["a"]);
    }

    #[test]
    fn a_song_listed_once_is_not_put_back() {
        let mut e = Edits::default();
        e.added(1, "PLx", &[song("c")]);
        e.apply(1, &mut list(&[("c", "s9")]));
        // Taken out on the computer since.
        let mut c = list(&[]);
        e.apply(1, &mut c);
        assert!(ids(&c).is_empty());
    }

    #[test]
    fn a_song_can_be_taken_out_and_put_back() {
        let mut e = Edits::default();
        e.added(1, "PLx", &[song("c")]);
        e.removed(1, "PLx", "c", "");
        let mut c = list(&[("c", "s9")]);
        e.apply(1, &mut c);
        assert!(ids(&c).is_empty());
        e.added(1, "PLx", &[song("c")]);
        let mut c = list(&[("c", "s10")]);
        e.apply(1, &mut c);
        assert_eq!(ids(&c), ["c"]);
    }

    #[test]
    fn a_playlist_just_made_is_in_the_library_once() {
        let mut e = Edits::default();
        e.created(1, "PLx", "New", &[song("a")]);
        let mut cards = vec![];
        e.apply_library(1, &mut cards);
        e.apply_library(1, &mut cards);
        assert_eq!(cards.len(), 1);
        assert_eq!(cards[0].title, "New");
        e.renamed(1, "PLx", "Newer");
        e.apply_library(1, &mut cards);
        assert_eq!(cards[0].title, "Newer");
        let mut c = list(&[]);
        e.apply(1, &mut c);
        assert_eq!(c.title, "Newer");
        // The library still lists it for a while: it's gone all the same.
        e.deleted(1, "PLx");
        e.apply_library(1, &mut cards);
        assert!(cards.is_empty());
    }
}
