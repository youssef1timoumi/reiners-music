//! Phone link: the companion iPhone app (`ios/`) on the same network controls playback,
//! browses the library and takes songs to play or keep on the phone.
//!
//! A small HTTP/1.1 server, off until Settings › Connections turns it on. Every request
//! carries the secret in the QR code shown there (`Authorization: Bearer …`), and only
//! private addresses are answered. It's plain HTTP: someone able to read the network's
//! traffic could read the secret, so it's for a network you trust, not a café's. Away from
//! home, a phone and computer on the same Tailscale network reach each other the same way,
//! encrypted by Tailscale.
//!
//! Requests may say what the phone is called (`X-Phone-Name`, percent-encoded): while it
//! asks, "Play on" offers it, and picking it sends the music there. Each request may also
//! say what the phone plays (`X-Phone-Now`): while that's the phone, the buttons here work
//! the phone, through `asks` in the state it reads.
//!
//! | Request | Answer |
//! | --- | --- |
//! | `GET /v1/state` | [`State`]: what plays here, and the queue, this computer's name, and `handoff`, which goes up when the music is sent to the phone |
//! | `POST /v1/cmd` | a `remote` command, or `seek`, `jump`, `pause`, `resume` |
//! | `POST /v1/play` | [`Play`]: play these songs here, from a position |
//! | `GET /v1/search?q=` | songs |
//! | `GET /v1/library` | liked songs, playlists, albums |
//! | `GET /v1/list?kind=&id=` | an album's or playlist's songs |
//! | `POST /v1/playlists` | makes a playlist, with songs or none (see `phone_lists`) |
//! | `POST /v1/playlists/<id>/add` | adds songs to one of the account's own |
//! | `POST /v1/playlists/<id>/remove` | takes a song out of one |
//! | `POST /v1/playlists/<id>/rename`, `/delete` | gives one a new name, or deletes it |
//! | `POST /v1/playlists/<id>/cover` | a JPEG or PNG for its picture, made square and sent to YouTube Music |
//! | `GET /v1/outputs` | where this computer can play: its sound cards, and speakers on the network; `{"cmd":"output"}` picks one |
//! | `GET /v1/downloads` | songs downloaded here |
//! | `GET /v1/lyrics?id=&title=&artist=&album=&duration=` | the song's lyrics, from the source picked here, timed when they are |
//! | `GET /v1/offline` | playlists kept downloaded here, and albums and playlists downloaded into folders of their own, with their songs |
//! | `GET /v1/song/<id>` | the song as a plain .m4a |
//!
//! On a server (`reiners-music --serve`, see `serve.rs`) the same requests are answered with
//! no window and nothing playing: each person has a key of their own instead of the one
//! secret ([`Keys`]), `/v1/state` says `server`, and playing there is refused.

use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, RwLock};
use std::time::{Duration, Instant, SystemTime};

use crossbeam_channel::{Receiver, Sender, unbounded};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::{Semaphore, oneshot};

use crate::backend::Backend;
use crate::phone_lists::{self, Change};
use crate::model::{Card, Link, Target, Thumb, Track};
use crate::remote;
use crate::ytm::Duplicates;

pub const PORT: u16 = 26541;

const MAX_HEAD: usize = 16 * 1024;
const MAX_BODY: usize = 2 * 1024 * 1024;
/// Connections served at once; more wait.
const CONNECTIONS: usize = 16;
const SERVER_CONNECTIONS: usize = 256;
/// How long a request may take to arrive, and an answer to leave.
const READ_WAIT: Duration = Duration::from_secs(10);
const WRITE_WAIT: Duration = Duration::from_secs(120);
/// Songs of the queue told about, from a few before the one playing.
pub const QUEUE_SHOWN: usize = 200;

/// A song as the phone sees it.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Song {
    pub id: String,
    pub title: String,
    #[serde(default)]
    pub artist: String,
    #[serde(default)]
    pub album: Option<String>,
    /// Seconds.
    #[serde(default)]
    pub duration: Option<u32>,
    #[serde(default)]
    pub cover: Option<String>,
}

impl From<&Track> for Song {
    fn from(t: &Track) -> Self {
        Self {
            id: t.id.clone(),
            title: t.title.clone(),
            artist: t.artist_line(),
            album: t.album.as_ref().map(|a| a.name.clone()),
            duration: t.duration,
            cover: crate::backend::art_url(t),
        }
    }
}

impl Song {
    fn into_track(self) -> Track {
        let link = |name| Link { name, id: None };
        Track {
            id: self.id,
            title: self.title,
            artists: Some(self.artist).filter(|a| !a.is_empty()).map(link).into_iter().collect(),
            album: self.album.map(link),
            duration: self.duration,
            thumbs: self.cover.map(|url| Thumb { url, width: 544, height: 544 }).into_iter().collect(),
            ..Default::default()
        }
    }

    /// One sent from a phone. Only pictures of the web's: never a file or another scheme.
    pub(crate) fn checked_track(self) -> Track {
        Song { cover: self.cover.filter(|c| c.starts_with("https://")), ..self }.into_track()
    }
}

/// What plays here.
#[derive(Clone, Debug, Default, PartialEq, Serialize)]
pub struct State {
    #[serde(flatten)]
    pub player: remote::Snapshot,
    pub position_ms: u64,
    pub queue: Vec<Song>,
    /// The song playing's place in `queue`.
    pub index: Option<usize>,
    /// How many songs of the whole queue come before `queue`'s first.
    pub offset: usize,
    /// Where the music plays here (`Destination::key`).
    pub output: String,
}

/// Songs sent here from the phone.
#[derive(Debug, PartialEq, Deserialize)]
struct Play {
    songs: Vec<Song>,
    #[serde(default)]
    index: usize,
    #[serde(default)]
    position_ms: u64,
}

#[derive(Debug, PartialEq)]
pub enum Cmd {
    Player(remote::Cmd),
    Pause,
    Resume,
    /// Seconds.
    Seek(f32),
    /// A song of the whole queue.
    Jump(usize),
    Play { tracks: Vec<Track>, index: usize, at: Duration },
    /// Where this computer plays, as `Destination::key` saves it.
    Output(String),
    /// The phone changed a playlist: YouTube Music has it, and it's to show here.
    List(Change),
}

struct Inner {
    backend: Backend,
    token: RwLock<String>,
    state: RwLock<State>,
    cmds: Sender<Cmd>,
    /// Why it isn't listening, while it isn't.
    error: Mutex<Option<String>>,
    /// The phone's name, when it last asked anything, and what it said it plays.
    seen: Mutex<Option<(String, Instant, Option<PhoneNow>)>>,
    /// Asked of the phone while it's where the music plays: its own number each, so the
    /// phone does each once. The last few only.
    asks: Mutex<Asks>,
    /// Goes up each time the music is sent to the phone: the phone takes it when it sees it go up.
    handoff: AtomicU64,
    /// The music was taken back from the phone: until it says it stopped, or until then,
    /// what it says it plays doesn't count.
    released: Mutex<Option<Instant>>,
    /// On a server: the people let in, each by their own key. None on a computer.
    keys: Option<Keys>,
    /// Playlists changed from the phone lately.
    edits: Mutex<phone_lists::Edits>,
    /// On a server: Google accounts and their devices (see `accounts`).
    accounts: Option<Arc<crate::accounts::Accounts>>,
    /// Where it listens.
    addr: SocketAddr,
}

/// The last number given, and the asks with theirs: (number, what, its value).
type Asks = (u64, Vec<(u64, &'static str, Option<f64>)>);

/// How long since it last asked a phone is taken to have the app open. It asks every few seconds.
const NEARBY: Duration = Duration::from_secs(12);

/// How long the phone may go on saying it plays what it gave back.
const GAVE_WAIT: Duration = Duration::from_secs(15);

pub struct Phone {
    inner: Arc<Inner>,
    cmds: Receiver<Cmd>,
    file: PathBuf,
    /// Dropping it (or `stop`) ends the server.
    stop: Option<oneshot::Sender<()>>,
}

impl Phone {
    pub fn new(backend: Backend) -> Self {
        let file = backend.data_dir().join("phone-link.json");
        let token = load_token(&file).unwrap_or_default();
        let (tx, cmds) = unbounded();
        let inner = Inner {
            backend,
            token: RwLock::new(token),
            state: Default::default(),
            cmds: tx,
            error: Default::default(),
            seen: Default::default(),
            asks: Default::default(),
            handoff: AtomicU64::new(0),
            released: Default::default(),
            keys: None,
            edits: Default::default(),
            accounts: None,
            addr: SocketAddr::from((Ipv4Addr::UNSPECIFIED, PORT)),
        };
        Self { inner: Arc::new(inner), cmds, file, stop: None }
    }

    /// For a server: no window, nothing playing, the keys in `keys` let in, at `addr`.
    pub fn server(backend: Backend, keys: Keys, addr: SocketAddr) -> Self {
        let mut phone = Self::new(backend);
        let inner = Arc::get_mut(&mut phone.inner).expect("not shared yet");
        // The computer's one secret is no way in here.
        *inner.token.get_mut().unwrap() = String::new();
        inner.accounts = Some(Arc::new(crate::accounts::Accounts::open(keys.file.with_file_name("accounts.json"))));
        inner.keys = Some(keys);
        inner.addr = addr;
        phone
    }

    pub fn is_running(&self) -> bool {
        self.stop.is_some()
    }

    pub fn start(&mut self) {
        if self.stop.is_some() {
            return;
        }
        // No secret, no server (a server's keys are its own).
        if self.inner.keys.is_none() && self.inner.token.read().unwrap().is_empty() && !self.new_code() {
            return;
        }
        let (tx, rx) = oneshot::channel();
        let inner = self.inner.clone();
        self.inner.backend.spawn(async move {
            tokio::select! {
                _ = rx => {}
                _ = listen(inner) => {}
            }
        });
        self.stop = Some(tx);
    }

    pub fn stop(&mut self) {
        self.stop = None;
        *self.inner.error.lock().unwrap() = None;
    }

    /// A new secret: phones linked with the old one are out. False when there was no
    /// randomness to be had.
    pub fn new_code(&self) -> bool {
        let mut raw = [0u8; 32];
        if let Err(e) = getrandom::fill(&mut raw) {
            *self.inner.error.lock().unwrap() = Some(e.to_string());
            return false;
        }
        let token: String = raw.iter().map(|b| format!("{b:02x}")).collect();
        if let Err(e) = std::fs::write(&self.file, json!({ "token": token }).to_string()) {
            log::warn!("phone link: the code isn't kept: {e}");
        }
        *self.inner.token.write().unwrap() = token;
        true
    }

    pub fn error(&self) -> Option<String> {
        self.inner.error.lock().unwrap().clone()
    }

    /// What the QR code says: the phone's Camera opens it in the app.
    pub fn link(&self) -> String {
        pair_link(&hosts(), &self.inner.token.read().unwrap())
    }

    pub fn publish(&self, state: State) {
        *self.inner.state.write().unwrap() = state;
    }

    pub fn drain(&self) -> Vec<Cmd> {
        self.cmds.try_iter().collect()
    }

    /// The linked phone's name, while its app is open.
    pub fn nearby(&self) -> Option<String> {
        if !self.is_running() {
            return None;
        }
        let seen = self.inner.seen.lock().unwrap();
        seen.as_ref().filter(|(_, at, _)| at.elapsed() < NEARBY).map(|(name, ..)| name.clone())
    }

    /// The linked phone's name as last heard, even with its app closed now.
    pub fn last_heard(&self) -> Option<String> {
        if !self.is_running() {
            return None;
        }
        self.inner.seen.lock().unwrap().as_ref().map(|(name, ..)| name.clone())
    }

    /// What the phone plays, while the music plays there and not here: then the buttons
    /// here work the phone (`ask`).
    pub fn speaker(&self) -> Option<PhoneNow> {
        if !self.is_running() {
            return None;
        }
        if self.is_released() {
            return None;
        }
        let seen = self.inner.seen.lock().unwrap();
        seen.as_ref().filter(|(_, at, _)| at.elapsed() < NEARBY).and_then(|(.., now)| now.clone()).filter(|now| now.here)
    }

    fn is_released(&self) -> bool {
        self.inner.released.lock().unwrap().is_some_and(|until| Instant::now() < until)
    }

    /// What the phone played when it was last heard, if it went silent (its app closed)
    /// while the music was there.
    pub fn left_playing(&self) -> Option<PhoneNow> {
        if !self.is_running() || self.is_released() {
            return None;
        }
        let seen = self.inner.seen.lock().unwrap();
        seen.as_ref().filter(|(_, at, _)| at.elapsed() >= NEARBY).and_then(|(.., now)| now.clone()).filter(|now| now.here && !now.id.is_empty())
    }

    /// The music the phone gave plays here now: what it said before that is out of date.
    pub fn gave(&self) {
        *self.inner.released.lock().unwrap() = Some(Instant::now() + GAVE_WAIT);
    }

    /// The music goes on here though the phone didn't answer. If it wakes up, it pauses,
    /// rather than giving back what it has by then.
    ///
    /// What it was playing when last heard.
    pub fn take_back(&self) -> Option<PhoneNow> {
        self.inner.asks.lock().unwrap().1.retain(|(_, cmd, _)| *cmd != "give");
        self.ask("release", None);
        *self.inner.released.lock().unwrap() = Some(Instant::now() + Duration::from_secs(24 * 3600));
        let seen = self.inner.seen.lock().unwrap();
        seen.as_ref().and_then(|(.., now)| now.clone()).filter(|now| now.here && !now.id.is_empty())
    }

    /// Asks the phone to `toggle`, go to the `next` or `prev` song, `seek` to `value`
    /// seconds, or `give` the music back here.
    pub fn ask(&self, cmd: &'static str, value: Option<f64>) {
        let mut asks = self.inner.asks.lock().unwrap();
        asks.0 += 1;
        let n = asks.0;
        asks.1.push((n, cmd, value));
        let extra = asks.1.len().saturating_sub(16);
        asks.1.drain(..extra);
    }

    /// The music goes on on the phone, from where it is: the phone takes it and pauses it here.
    pub fn hand_off(&self) {
        *self.inner.released.lock().unwrap() = None;
        self.inner.handoff.fetch_add(1, Ordering::Relaxed);
    }
}

/// What the phone says, with each request, about what it plays (`X-Phone-Now`).
#[derive(Clone, Debug, Default, PartialEq)]
pub struct PhoneNow {
    /// The music plays on the phone (or is on its way there), not here.
    pub here: bool,
    pub id: String,
    pub title: String,
    pub artist: String,
    pub position: Duration,
    pub playing: bool,
}

impl PhoneNow {
    /// The song it plays.
    pub fn track(&self) -> Track {
        Song { id: self.id.clone(), title: self.title.clone(), artist: self.artist.clone(), album: None, duration: None, cover: None }.into_track()
    }

    fn parse(text: &str) -> Option<Self> {
        let mut now = Self::default();
        for (k, v) in url::form_urlencoded::parse(text.as_bytes()) {
            match &*k {
                "out" => now.here = v == "phone",
                "id" if is_video_id(&v) => now.id = v.into_owned(),
                "title" => now.title = said(&v),
                "artist" => now.artist = said(&v),
                "pos" => now.position = Duration::from_millis(v.parse::<u64>().ok()?.min(86_400_000)),
                "play" => now.playing = v == "1",
                _ => {}
            }
        }
        Some(now)
    }
}

/// A song's title or artist as the phone gives it, for showing.
fn said(text: &str) -> String {
    text.chars().filter(|c| !c.is_control()).take(200).collect()
}

/// What a server calls itself to phones: `REINERS_SERVER_NAME`, else a plain name.
fn server_name() -> String {
    std::env::var("REINERS_SERVER_NAME").ok().and_then(|n| phone_name(&n)).unwrap_or_else(|| "Reiner's Music server".to_owned())
}

/// A server's keys, one per person, kept in a file as SHA-256 hashes: the keys themselves
/// are shown once, when made (`serve.rs`), and a copy of the file lets no one in. Read
/// again whenever the file changes, so a key added or taken away counts at once, with
/// the server running.
pub struct Keys {
    file: PathBuf,
    seen: Mutex<(Option<SystemTime>, Vec<KeyEntry>)>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct KeyEntry {
    pub name: String,
    /// SHA-256 of the key, hex.
    pub hash: String,
    /// Unix seconds.
    pub made: u64,
}

impl Keys {
    pub fn new(file: PathBuf) -> Self {
        Self { file, seen: Mutex::new((None, Vec::new())) }
    }

    /// Who `key` is, when it's one of theirs.
    pub fn who(&self, key: &str) -> Option<String> {
        if key.len() != 64 || !key.bytes().all(|b| b.is_ascii_hexdigit()) {
            return None;
        }
        let hash = hash_key(key);
        let mut seen = self.seen.lock().unwrap_or_else(|e| e.into_inner());
        let changed = std::fs::metadata(&self.file).and_then(|m| m.modified()).ok();
        if changed != seen.0 || changed.is_none() {
            *seen = (changed, read_keys(&self.file));
        }
        seen.1.iter().find(|k| same(&k.hash, &hash)).map(|k| k.name.clone())
    }
}

pub fn hash_key(key: &str) -> String {
    use sha2::{Digest, Sha256};
    Sha256::digest(key.to_ascii_lowercase().as_bytes()).iter().map(|b| format!("{b:02x}")).collect()
}

pub fn read_keys(file: &Path) -> Vec<KeyEntry> {
    std::fs::read(file).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default()
}

/// Written whole to a copy that then takes the file's place, readable by this user only.
pub fn write_keys(file: &Path, keys: &[KeyEntry]) -> std::io::Result<()> {
    write_private(file, &serde_json::to_vec_pretty(keys).unwrap_or_default()).map_err(std::io::Error::other)
}

/// Written whole (beside it, then renamed over it), readable by this user only.
pub fn write_private(file: &Path, bytes: &[u8]) -> anyhow::Result<()> {
    let part = file.with_extension("part");
    std::fs::write(&part, bytes)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&part, std::fs::Permissions::from_mode(0o600))?;
    }
    std::fs::rename(&part, file)?;
    Ok(())
}

/// A new key: 256 random bits, as 64 hex digits.
pub fn new_key() -> anyhow::Result<String> {
    let mut raw = [0u8; 32];
    getrandom::fill(&mut raw).map_err(|e| anyhow::anyhow!("no randomness: {e}"))?;
    Ok(raw.iter().map(|b| format!("{b:02x}")).collect())
}

/// Two secrets (or their hashes) compared in constant time.
pub fn same_text(a: &str, b: &str) -> bool {
    same(a, b)
}

/// A server's pairing link for one key: `server` tells the phone it's a server.
pub fn server_link(hosts: &[String], port: u16, key: &str) -> String {
    let mut q = url::form_urlencoded::Serializer::new(String::new());
    q.append_pair("host", &hosts.join(",")).append_pair("port", &port.to_string()).append_pair("token", key).append_pair("server", "1");
    format!("reinersmusic://pair?{}", q.finish())
}

/// This machine's addresses a phone can use: private and Tailscale ones, Tailscale's first.
pub fn server_hosts() -> Vec<String> {
    let mut ips: Vec<Ipv4Addr> = if_addrs::get_if_addrs()
        .unwrap_or_default()
        .into_iter()
        .filter_map(|i| match i.ip() {
            IpAddr::V4(ip) if tailnet(ip) || ip.is_private() => Some(ip),
            _ => None,
        })
        .collect();
    ips.sort_by_key(|ip| !tailnet(*ip));
    ips.dedup();
    ips.into_iter().take(3).map(|ip| ip.to_string()).collect()
}

fn computer_name() -> String {
    ["COMPUTERNAME", "HOSTNAME"].iter().find_map(|v| std::env::var(v).ok().filter(|n| !n.is_empty())).unwrap_or_else(|| "Computer".to_owned())
}

/// What the phone says it's called, made safe to show: printable, and not too long.
fn phone_name(raw: &str) -> Option<String> {
    let name: String = raw.chars().filter(|c| !c.is_control()).take(40).collect();
    let name = name.trim();
    (!name.is_empty()).then(|| name.to_owned())
}

fn load_token(file: &Path) -> Option<String> {
    let v: Value = serde_json::from_slice(&std::fs::read(file).ok()?).ok()?;
    let token = v.get("token")?.as_str()?;
    (token.len() == 64 && token.bytes().all(|b| b.is_ascii_hexdigit())).then(|| token.to_owned())
}

fn pair_link(hosts: &[String], token: &str) -> String {
    let mut q = url::form_urlencoded::Serializer::new(String::new());
    q.append_pair("host", &hosts.join(",")).append_pair("port", &PORT.to_string()).append_pair("token", token);
    format!("reinersmusic://pair?{}", q.finish())
}

/// Where this computer may be reached: its home network addresses, the likeliest first,
/// then its name, which still works once its address changes. The phone tries each.
fn hosts() -> Vec<String> {
    let mut ips: Vec<Ipv4Addr> = if_addrs::get_if_addrs()
        .unwrap_or_default()
        .into_iter()
        .filter_map(|i| match i.ip() {
            IpAddr::V4(ip) if ip.is_private() || tailnet(ip) => Some(ip),
            _ => None,
        })
        .collect();
    // Docker and WSL take theirs from 172.16/12; home routers rarely do. A Tailscale
    // address reaches the computer from anywhere, so it's kept ahead of those.
    ips.sort_by_key(|ip| match ip.octets()[0] {
        192 => 0,
        10 => 1,
        _ if tailnet(*ip) => 2,
        _ => 3,
    });
    ips.dedup();
    let mut hosts: Vec<String> = ips.into_iter().take(4).map(|ip| ip.to_string()).collect();
    if let Ok(name) = std::env::var("COMPUTERNAME") {
        hosts.push(format!("{}.local", name.to_lowercase()));
    }
    hosts
}

async fn listen(inner: Arc<Inner>) {
    // A server has devices waiting on their inbox (see `accounts`): room for them all.
    let slots = Arc::new(Semaphore::new(if inner.accounts.is_some() { SERVER_CONNECTIONS } else { CONNECTIONS }));
    loop {
        match TcpListener::bind(inner.addr).await {
            Ok(listener) => {
                log::info!("phone link on {}", inner.addr);
                *inner.error.lock().unwrap() = None;
                loop {
                    let Ok(slot) = slots.clone().acquire_owned().await else { return };
                    let (stream, peer) = match listener.accept().await {
                        Ok(c) => c,
                        Err(e) => {
                            log::debug!("phone link: {e}");
                            tokio::time::sleep(Duration::from_millis(200)).await;
                            continue;
                        }
                    };
                    if !local(peer.ip()) {
                        log::warn!("phone link: refused a connection from outside the network");
                        continue;
                    }
                    let inner = inner.clone();
                    tokio::spawn(async move {
                        let _slot = slot;
                        if let Err(e) = serve(stream, &inner).await {
                            log::debug!("phone link: {e}");
                        }
                    });
                }
            }
            Err(e) => {
                *inner.error.lock().unwrap() = Some(e.to_string());
                tokio::time::sleep(Duration::from_secs(2)).await;
            }
        }
    }
}

/// Tailscale's addresses (100.64.0.0/10): a phone on its private network reaches the
/// computer from anywhere, encrypted, as if at home.
fn tailnet(ip: Ipv4Addr) -> bool {
    let [a, b, ..] = ip.octets();
    a == 100 && (64..128).contains(&b)
}

fn local(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(ip) => ip.is_private() || ip.is_loopback() || ip.is_link_local() || tailnet(ip),
        IpAddr::V6(ip) => ip.is_loopback(),
    }
}

struct Request {
    method: String,
    path: String,
    query: Vec<(String, String)>,
    token: Option<String>,
    /// What the phone says it's called (`X-Phone-Name`, percent-encoded).
    phone: Option<String>,
    /// What it says it plays (`X-Phone-Now`).
    now: Option<PhoneNow>,
    body: Vec<u8>,
    /// On a server, the signed-in device the key is for (see `accounts`).
    device: Option<crate::accounts::Who>,
}

impl Request {
    fn arg(&self, name: &str) -> Option<&str> {
        self.query.iter().find(|(k, _)| k == name).map(|(_, v)| v.as_str()).filter(|v| !v.is_empty())
    }
}

/// The request's line and headers; the body is read only once the secret checks out.
async fn read_head(stream: &mut (impl AsyncRead + Unpin)) -> anyhow::Result<(Request, usize)> {
    let mut buf = Vec::new();
    let end = loop {
        let mut part = [0u8; 2048];
        let n = stream.read(&mut part).await?;
        anyhow::ensure!(n > 0, "closed early");
        buf.extend_from_slice(&part[..n]);
        if let Some(i) = buf.windows(4).position(|w| w == b"\r\n\r\n") {
            break i;
        }
        anyhow::ensure!(buf.len() < MAX_HEAD, "headers too long");
    };
    let head = std::str::from_utf8(&buf[..end])?;
    let mut lines = head.split("\r\n");
    let mut first = lines.next().unwrap_or_default().split(' ');
    let (Some(method), Some(target)) = (first.next(), first.next()) else { anyhow::bail!("not a request") };
    let (path, query) = target.split_once('?').unwrap_or((target, ""));
    let (mut token, mut phone, mut now, mut length) = (None, None, None, 0);
    for line in lines {
        let Some((name, value)) = line.split_once(':') else { continue };
        let value = value.trim();
        if name.eq_ignore_ascii_case("authorization") {
            token = value.strip_prefix("Bearer ").map(str::to_owned);
        } else if name.eq_ignore_ascii_case("x-phone-name") {
            phone = url::form_urlencoded::parse(format!("n={value}").as_bytes()).next().and_then(|(_, n)| phone_name(&n));
        } else if name.eq_ignore_ascii_case("x-phone-now") {
            now = PhoneNow::parse(value);
        } else if name.eq_ignore_ascii_case("content-length") {
            length = value.parse()?;
        }
    }
    let req = Request {
        method: method.to_owned(),
        path: path.to_owned(),
        query: url::form_urlencoded::parse(query.as_bytes()).into_owned().collect(),
        token,
        phone,
        now,
        body: buf.split_off(end + 4),
        device: None,
    };
    Ok((req, length))
}

/// Compared whole, so how long it takes doesn't tell how much was right.
fn same(a: &str, b: &str) -> bool {
    !a.is_empty() && a.len() == b.len() && a.bytes().zip(b.bytes()).fold(0, |d, (x, y)| d | (x ^ y)) == 0
}

struct Answer {
    status: &'static str,
    kind: &'static str,
    body: Vec<u8>,
}

impl Answer {
    fn json(v: &impl Serialize) -> Self {
        Self { status: "200 OK", kind: "application/json", body: serde_json::to_vec(v).unwrap_or_default() }
    }

    fn error(status: &'static str, why: &str) -> Self {
        Self { status, kind: "application/json", body: json!({ "error": why }).to_string().into_bytes() }
    }
}

async fn serve(mut stream: TcpStream, inner: &Inner) -> anyhow::Result<()> {
    let (mut req, length) = tokio::time::timeout(READ_WAIT, read_head(&mut stream)).await??;
    // Signing in with Google is the one thing asked with no key yet.
    let signing_in = inner.accounts.is_some() && ((req.method == "POST" && req.path == "/v1/account/google") || (req.method == "GET" && req.path == "/v1/account/config"));
    let known = match (&inner.keys, req.token.as_deref()) {
        _ if signing_in => true,
        (Some(keys), Some(t)) => match keys.who(t) {
            Some(name) => {
                log::debug!("server: {} {} from {name}", req.method, req.path);
                true
            }
            None => match inner.accounts.as_ref().and_then(|a| a.who(t)) {
                Some(who) => {
                    log::debug!("server: {} {} from device {}", req.method, req.path, who.device);
                    req.device = Some(who);
                    true
                }
                None => false,
            },
        },
        (None, Some(t)) => same(t, &inner.token.read().unwrap()),
        (_, None) => false,
    };
    if known && inner.keys.is_none() {
        let name = req.phone.take().unwrap_or_else(|| "Phone".to_owned());
        let now = req.now.take();
        if now.as_ref().is_some_and(|n| !n.here) {
            *inner.released.lock().unwrap() = None;
        }
        *inner.seen.lock().unwrap() = Some((name, Instant::now(), now));
    }
    let answer = if !known {
        Answer::error("401 Unauthorized", "link this phone again")
    } else if length > MAX_BODY {
        Answer::error("413 Content Too Large", "too long")
    } else {
        let missing = length.saturating_sub(req.body.len());
        let mut rest = vec![0; missing];
        tokio::time::timeout(READ_WAIT, stream.read_exact(&mut rest)).await??;
        req.body.extend_from_slice(&rest);
        req.body.truncate(length);
        answer(&req, inner).await.unwrap_or_else(|e| {
            log::warn!("phone link: {} {}: {e:#}", req.method, req.path);
            Answer::error("502 Bad Gateway", &format!("{e:#}"))
        })
    };
    let head = format!("HTTP/1.1 {}\r\nContent-Type: {}\r\nContent-Length: {}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n", answer.status, answer.kind, answer.body.len());
    tokio::time::timeout(WRITE_WAIT, async {
        stream.write_all(head.as_bytes()).await?;
        stream.write_all(&answer.body).await?;
        stream.shutdown().await
    })
    .await??;
    Ok(())
}

/// Accounts on a server: signing in, and devices finding and reaching each other. None
/// for every other request.
async fn account_answer(req: &Request, inner: &Inner) -> anyhow::Result<Option<Answer>> {
    let Some(accounts) = &inner.accounts else { return Ok(None) };
    let path = req.path.as_str();
    if req.method == "GET" && path == "/v1/account/config" {
        return Ok(Some(Answer::json(&crate::accounts::config())));
    }
    if req.method == "POST" && path == "/v1/account/google" {
        if !crate::accounts::Accounts::enabled() {
            return Ok(Some(Answer::error("404 Not Found", "this server has no accounts: link with its code instead")));
        }
        #[derive(Deserialize)]
        struct SignIn {
            #[serde(default)]
            id_token: String,
            /// Or a code to trade, from `client` ("desktop" or "ios").
            #[serde(default)]
            code: String,
            #[serde(default)]
            code_verifier: String,
            #[serde(default)]
            redirect_uri: String,
            #[serde(default)]
            client: String,
            #[serde(default)]
            device_name: String,
            #[serde(default)]
            device_kind: String,
        }
        let Ok(mut ask) = serde_json::from_slice::<SignIn>(&req.body) else { return Ok(Some(Answer::error("400 Bad Request", "not a sign-in"))) };
        if !ask.code.is_empty() {
            match crate::accounts::exchange(&inner.backend.http(), &ask.client, &ask.code, &ask.code_verifier, &ask.redirect_uri).await {
                Ok(token) => ask.id_token = token,
                Err(e) => return Ok(Some(Answer::error("401 Unauthorized", &format!("{e:#}")))),
            }
        }
        let claims = match crate::accounts::verify(&inner.backend.http(), &ask.id_token).await {
            Ok(c) => c,
            Err(e) => return Ok(Some(Answer::error("401 Unauthorized", &format!("{e:#}")))),
        };
        return Ok(Some(match accounts.sign_in(&claims, &ask.device_name, &ask.device_kind) {
            Ok((key, who)) => {
                log::info!("signed in: a device of {}", claims.email);
                Answer::json(&json!({ "key": key, "device": who.device, "email": claims.email, "name": claims.name, "server": server_name() }))
            }
            Err(e) => Answer::error("403 Forbidden", &format!("{e:#}")),
        }));
    }
    let is_account_route = path == "/v1/devices" || path == "/v1/presence" || path == "/v1/inbox" || path == "/v1/account/signout" || path.starts_with("/v1/devices/");
    if !is_account_route {
        return Ok(None);
    }
    let Some(who) = &req.device else {
        return Ok(Some(Answer::error("403 Forbidden", "sign in with Google for this")));
    };
    Ok(Some(match (req.method.as_str(), path) {
        ("GET", "/v1/devices") => Answer::json(&accounts.devices(who)),
        ("POST", "/v1/presence") => {
            accounts.presence(who, &req.body);
            Answer::json(&json!({ "ok": true }))
        }
        ("GET", "/v1/inbox") => {
            let wait = req.arg("wait").and_then(|w| w.parse::<u64>().ok()).unwrap_or(0).min(25);
            Answer::json(&accounts.inbox(who, Duration::from_secs(wait)).await)
        }
        ("POST", "/v1/account/signout") => {
            accounts.remove(who, &who.device);
            Answer::json(&json!({ "ok": true }))
        }
        ("POST", p) => match p.strip_prefix("/v1/devices/").and_then(|rest| rest.split_once('/')) {
            Some((id, "cmd")) if accounts.send(who, id, &req.body) => Answer::json(&json!({ "ok": true })),
            Some((id, "remove")) if accounts.remove(who, id) => Answer::json(&json!({ "ok": true })),
            _ => Answer::error("404 Not Found", "no such device on this account"),
        },
        _ => Answer::error("404 Not Found", "no such request"),
    }))
}

async fn answer(req: &Request, inner: &Inner) -> anyhow::Result<Answer> {
    let backend = &inner.backend;
    let songs = |t: &[Track]| t.iter().map(Song::from).collect::<Vec<_>>();
    let server = inner.keys.is_some();
    if server && let Some(answer) = account_answer(req, inner).await? {
        return Ok(answer);
    }
    Ok(match (req.method.as_str(), req.path.as_str()) {
        // Nothing plays on a server, and nothing of its own is offered.
        ("GET", "/v1/state") if server => Answer::json(&json!({ "server": true, "computer": server_name(), "playing": false, "title": "", "artist": "", "accounts": crate::accounts::Accounts::enabled() })),
        ("POST", "/v1/cmd" | "/v1/play") if server => Answer::error("409 Conflict", "this is a server: it plays nothing"),
        ("GET", "/v1/downloads" | "/v1/offline" | "/v1/outputs") if server => Answer::json(&json!([])),
        ("GET", "/v1/state") => {
            let mut state = serde_json::to_value(&*inner.state.read().unwrap())?;
            state["computer"] = computer_name().into();
            state["handoff"] = inner.handoff.load(Ordering::Relaxed).into();
            let asks = inner.asks.lock().unwrap();
            state["asks"] = asks.1.iter().map(|(n, cmd, value)| json!({ "n": n, "cmd": cmd, "value": value })).collect();
            Answer::json(&state)
        }
        ("POST", "/v1/cmd") => {
            let cmd = std::str::from_utf8(&req.body).ok().and_then(parse_cmd);
            tell(inner, cmd)
        }
        ("POST", "/v1/play") => tell(inner, parse_play(&req.body)),
        ("GET", "/v1/search") => match req.arg("q") {
            Some(q) => Answer::json(&songs(&backend.phone_search(q).await?)),
            None => Answer::error("400 Bad Request", "nothing to search for"),
        },
        ("GET", "/v1/library") => {
            let (mut playlists, albums) = backend.phone_library().await?;
            inner.edits.lock().unwrap().apply_library(backend.api().epoch(), &mut playlists);
            Answer::json(&json!({ "playlists": cards(&playlists), "albums": cards(&albums) }))
        }
        ("GET", "/v1/list") => {
            let id = req.arg("id").unwrap_or_default().to_owned();
            let target = match req.arg("kind") {
                _ if id.is_empty() => None,
                Some("album") => Some(Target::Album(id)),
                Some("playlist") => Some(Target::Playlist(id)),
                _ => None,
            };
            match target {
                Some(target) => {
                    let mut c = backend.phone_list(&target).await?;
                    inner.edits.lock().unwrap().apply(backend.api().epoch(), &mut c);
                    // Each song's entry, to take that one out; a server changes nothing.
                    let owned = !server && c.owned && phone_lists::is_own_list_id(&c.id);
                    Answer::json(&json!({ "title": c.title, "songs": songs(&c.tracks), "owned": owned, "entries": if owned { c.set_ids } else { Vec::new() } }))
                }
                None => Answer::error("400 Bad Request", "no such list"),
            }
        }
        // A server's sign-in, if it has one, is a spare account: not where these belong.
        ("POST", path) if server && path.starts_with("/v1/playlists") => Answer::error("409 Conflict", "playlists are changed through your computer"),
        ("GET", "/v1/outputs") => {
            let current = inner.state.read().unwrap().output.clone();
            Answer::json(&json!({ "outputs": tokio::task::spawn_blocking(outputs).await?, "current": current }))
        }
        ("POST", "/v1/playlists") => match phone_lists::parse_new(&req.body) {
            Some((title, tracks)) => {
                let ids: Vec<String> = tracks.iter().map(|t| t.id.clone()).collect();
                let epoch = backend.api().epoch();
                let id = backend.make_playlist(&title, &ids).await?;
                inner.edits.lock().unwrap().created(epoch, &id, &title, &tracks);
                tell(inner, Some(Cmd::List(Change::Created { songs: tracks.len() })));
                Answer::json(&json!({ "id": id, "title": title }))
            }
            None => Answer::error("400 Bad Request", "a playlist needs a name"),
        },
        ("POST", path) if path.starts_with("/v1/playlists/") => change_list(&path["/v1/playlists/".len()..], &req.body, inner).await?,
        ("GET", "/v1/downloads") => Answer::json(&songs(&tokio::task::spawn_blocking(crate::downloads::all).await?)),
        ("GET", "/v1/lyrics") => match req.arg("id").filter(|id| is_video_id(id)) {
            Some(id) => {
                let song = Song {
                    id: id.to_owned(),
                    title: req.arg("title").unwrap_or_default().to_owned(),
                    artist: req.arg("artist").unwrap_or_default().to_owned(),
                    album: req.arg("album").map(str::to_owned),
                    duration: req.arg("duration").and_then(|d| d.parse().ok()),
                    cover: None,
                };
                let set = backend.phone_lyrics(&song.into_track()).await;
                Answer::json(&lyrics_json(crate::downloads::chosen_lyrics(id, &set)))
            }
            None => Answer::error("400 Bad Request", "no such song"),
        },
        ("GET", "/v1/offline") => {
            let dir = backend.data_dir().to_owned();
            Answer::json(&tokio::task::spawn_blocking(move || offline_lists(&dir)).await?)
        }
        ("GET", path) if path.strip_prefix("/v1/song/").is_some_and(is_video_id) => {
            let body = backend.phone_song(&path["/v1/song/".len()..]).await?;
            Answer { status: "200 OK", kind: "audio/mp4", body }
        }
        _ => Answer::error("404 Not Found", "no such thing"),
    })
}

/// Where this computer can play, as "Play on" here lists it. Speakers on the network only
/// when Settings lets them be looked for; they turn up as they answer. Asks the system.
fn outputs() -> Vec<Value> {
    use crate::destination::{self, Destination, Kind};
    let item = |to: Destination, name: &str, kind: &str| json!({ "id": to.key(), "name": name, "kind": kind });
    let mut all = vec![item(Destination::Local(None), crate::tr!("phone-output-default"), "default")];
    all.extend(crate::audio::output_devices(None).into_iter().map(|d| item(Destination::Local(Some(d.id)), &d.name, "card")));
    destination::discover();
    all.extend(destination::receivers().iter().map(|r| {
        let kind = match r.best() {
            Kind::AirPlay => "airplay",
            Kind::Chromecast => "chromecast",
            Kind::Discord => "discord",
        };
        item(Destination::speaker(r), &r.name, kind)
    }));
    all
}

/// Changes a playlist of the account's own: `what` is its id, then `/add`, `/remove`,
/// `/rename`, `/cover` or `/delete`. Adding songs it has already says so (`duplicates`) and adds none.
async fn change_list(what: &str, body: &[u8], inner: &Inner) -> anyhow::Result<Answer> {
    let backend = &inner.backend;
    let epoch = backend.api().epoch();
    let Some((id, what)) = what.split_once('/').filter(|(id, _)| phone_lists::is_own_list_id(id)) else {
        return Ok(Answer::error("404 Not Found", "not a playlist of yours"));
    };
    Ok(match what {
        "add" => match phone_lists::parse_add(body) {
            Some((tracks, again)) => {
                let ids: Vec<String> = tracks.iter().map(|t| t.id.clone()).collect();
                let duplicates = if again { Duplicates::Add } else { Duplicates::Ask };
                if !crate::ytm::add_videos(&backend.api(), id, &ids, duplicates).await? {
                    return Ok(Answer::json(&json!({ "ok": false, "duplicates": true })));
                }
                inner.edits.lock().unwrap().added(epoch, id, &tracks);
                tell(inner, Some(Cmd::List(Change::Added { id: id.to_owned(), tracks })))
            }
            None => Answer::error("400 Bad Request", "no songs to add"),
        },
        "remove" => match phone_lists::parse_remove(body) {
            Some((video, entry)) => {
                let items = vec![(video, entry)];
                crate::ytm::remove_videos(&backend.api(), id, &items).await?;
                inner.edits.lock().unwrap().removed(epoch, id, &items[0].0, &items[0].1);
                tell(inner, Some(Cmd::List(Change::Removed { id: id.to_owned(), items })))
            }
            None => Answer::error("400 Bad Request", "no song to take out"),
        },
        "rename" => match phone_lists::parse_title(body) {
            Some(title) => {
                crate::ytm::rename_playlist(&backend.api(), id, &title).await?;
                inner.edits.lock().unwrap().renamed(epoch, id, &title);
                tell(inner, Some(Cmd::List(Change::Renamed { id: id.to_owned(), title })))
            }
            None => Answer::error("400 Bad Request", "a playlist needs a name"),
        },
        "cover" => {
            let api = backend.api();
            let Some(session) = api.account() else {
                return Ok(Answer::error("409 Conflict", "sign in on the computer to change the picture"));
            };
            let picture = body.to_vec();
            let Ok(jpeg) = tokio::task::spawn_blocking(move || crate::art::playlist_cover(&picture)).await? else {
                return Ok(Answer::error("400 Bad Request", "not a picture"));
            };
            let blob = session.upload_playlist_cover(&backend.http(), id, jpeg).await?;
            crate::ytm::set_playlist_cover(&api, id, &blob).await?;
            tell(inner, Some(Cmd::List(Change::Cover { id: id.to_owned() })))
        }
        "delete" => {
            crate::ytm::delete_playlist(&backend.api(), id).await?;
            inner.edits.lock().unwrap().deleted(epoch, id);
            tell(inner, Some(Cmd::List(Change::Deleted { id: id.to_owned() })))
        }
        _ => Answer::error("404 Not Found", "no such thing"),
    })
}

fn tell(inner: &Inner, cmd: Option<Cmd>) -> Answer {
    let Some(cmd) = cmd else { return Answer::error("400 Bad Request", "not a command") };
    let _ = inner.cmds.send(cmd);
    inner.backend.wake();
    Answer::json(&json!({ "ok": true }))
}

pub(crate) fn is_video_id(id: &str) -> bool {
    (1..=64).contains(&id.len()) && id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
}

pub(crate) fn parse_cmd(text: &str) -> Option<Cmd> {
    if let Some(cmd) = remote::parse_cmd(text) {
        return Some(Cmd::Player(cmd));
    }
    let v: Value = serde_json::from_str(text).ok()?;
    let value = v.get("value");
    Some(match v.get("cmd")?.as_str()? {
        "pause" => Cmd::Pause,
        "resume" => Cmd::Resume,
        "seek" => {
            let s = value?.as_f64().filter(|s| (0.0..=86_400.0).contains(s))?;
            Cmd::Seek(s as f32)
        }
        "jump" => Cmd::Jump(value?.as_u64()?.try_into().ok()?),
        "output" => Cmd::Output(value?.as_str().filter(|s| s.len() <= 512)?.to_owned()),
        _ => return None,
    })
}

pub(crate) fn parse_play(body: &[u8]) -> Option<Cmd> {
    let p: Play = serde_json::from_slice(body).ok()?;
    if p.index >= p.songs.len() || !p.songs.iter().all(|s| is_video_id(&s.id)) {
        return None;
    }
    let tracks = p.songs.into_iter().map(Song::checked_track).collect();
    Some(Cmd::Play { tracks, index: p.index, at: Duration::from_millis(p.position_ms.min(86_400_000)) })
}

/// The playlists kept downloaded here (Library's offline playlists, as last copied), then
/// albums and playlists downloaded into folders of their own: each with its songs, for
/// the phone to show and download too. Disk work.
fn offline_lists(dir: &Path) -> Vec<Value> {
    // Only what's needed of `ui::offline_playlists`' file.
    #[derive(Deserialize)]
    struct Kept {
        title: String,
        #[serde(default)]
        author: String,
        #[serde(default)]
        thumbs: Vec<Thumb>,
        tracks: Vec<Track>,
    }
    #[derive(Deserialize)]
    struct File {
        #[serde(default)]
        channels: std::collections::BTreeMap<String, std::collections::BTreeMap<String, Kept>>,
    }
    let list = |kind: &str, id: &str, title: &str, subtitle: &str, cover: Option<String>, tracks: &[Track]| {
        let songs: Vec<Song> = tracks.iter().map(Song::from).collect();
        let cover = cover.or_else(|| songs.iter().find_map(|s| s.cover.clone()));
        json!({ "kind": kind, "id": id, "title": title, "subtitle": subtitle, "cover": cover, "songs": songs })
    };
    let mut seen = std::collections::HashSet::new();
    let mut out = Vec::new();
    let kept: Option<File> = std::fs::read(dir.join("offline-playlists.json")).ok().and_then(|b| serde_json::from_slice(&b).ok());
    for (id, p) in kept.into_iter().flat_map(|f| f.channels.into_values()).flatten() {
        if p.tracks.is_empty() || !seen.insert(id.clone()) {
            continue;
        }
        let cover = crate::model::pick(&p.thumbs, 120).map(|u| crate::model::sized(u, 544));
        out.push(list("playlist", &id, &p.title, &p.author, cover, &p.tracks));
    }
    for (id, name, tracks) in crate::downloads::lists() {
        if tracks.is_empty() || !seen.insert(id.clone()) {
            continue;
        }
        let kind = if id.starts_with("MPRE") || id.starts_with("OLAK") { "album" } else { "playlist" };
        let subtitle = tracks.first().map(|t| t.artist_line()).filter(|_| kind == "album").unwrap_or_default();
        out.push(list(kind, &id, &name, &subtitle, None, &tracks));
    }
    out
}

/// Lyrics as the phone shows them: each line's start and length (ms, the song's own
/// timing applied) and words, whether they're timed, and where they're from.
fn lyrics_json(chosen: Option<(crate::lyrics::Lyrics, i32)>) -> Value {
    let Some((l, shift)) = chosen else { return json!({ "lines": [] }) };
    let lines: Vec<Value> = l
        .lines
        .iter()
        .map(|x| json!({ "t": (x.start + shift).max(0), "d": x.dur.max(0), "text": crate::lyrics::line_words(x), "gap": x.instrumental }))
        .collect();
    let synced = !matches!(l.sync, crate::lyrics::Sync::None);
    json!({ "lines": lines, "synced": synced, "source": l.provider.name() })
}

/// Albums and playlists; songs and artists among them are left out.
fn cards(cards: &[Card]) -> Vec<Value> {
    cards
        .iter()
        .filter_map(|c| {
            let (kind, id) = match &c.target {
                Target::Album(id) => ("album", id),
                Target::Playlist(id) => ("playlist", id),
                _ => return None,
            };
            let cover = crate::model::pick(&c.thumbs, 120).map(|u| crate::model::sized(u, 544));
            Some(json!({ "kind": kind, "id": id, "title": c.title, "subtitle": c.subtitle, "cover": cover }))
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn commands_parse() {
        assert_eq!(parse_cmd(r#"{"cmd":"next"}"#), Some(Cmd::Player(remote::Cmd::Next)));
        assert_eq!(parse_cmd(r#"{"cmd":"pause"}"#), Some(Cmd::Pause));
        assert_eq!(parse_cmd(r#"{"cmd":"seek","value":12.5}"#), Some(Cmd::Seek(12.5)));
        assert_eq!(parse_cmd(r#"{"cmd":"jump","value":3}"#), Some(Cmd::Jump(3)));
        for bad in ["", "{}", r#"{"cmd":"seek","value":-1}"#, r#"{"cmd":"seek"}"#, r#"{"cmd":"jump","value":1.5}"#, r#"{"cmd":"fly"}"#] {
            assert_eq!(parse_cmd(bad), None, "{bad}");
        }
    }

    #[test]
    fn songs_sent_here_are_checked() {
        let Some(Cmd::Play { tracks, index, at }) = parse_play(br#"{"songs":[{"id":"abc_-123","title":"A","artist":"B","cover":"file:///etc/passwd"}],"position_ms":1500}"#) else { panic!() };
        assert_eq!((tracks[0].id.as_str(), tracks[0].artist_line().as_str(), index, at), ("abc_-123", "B", 0, Duration::from_millis(1500)));
        assert!(tracks[0].thumbs.is_empty());
        for bad in [r#"{"songs":[]}"#, r#"{"songs":[{"id":"../x","title":""}]}"#, r#"{"songs":[{"id":"a","title":""}],"index":1}"#] {
            assert_eq!(parse_play(bad.as_bytes()), None, "{bad}");
        }
    }

    #[test]
    fn only_the_whole_secret_is_let_in() {
        assert!(same("abcd", "abcd"));
        for (a, b) in [("", ""), ("abcd", "abce"), ("abc", "abcd"), ("", "abcd")] {
            assert!(!same(a, b), "{a} {b}");
        }
    }

    #[test]
    fn only_the_home_network_is_answered() {
        for ip in ["192.168.1.7", "10.0.0.2", "172.20.1.1", "127.0.0.1", "100.101.7.3"] {
            assert!(local(ip.parse().unwrap()), "{ip}");
        }
        for ip in ["8.8.8.8", "172.32.0.1", "100.63.0.1", "100.128.0.1", "2001:db8::1"] {
            assert!(!local(ip.parse().unwrap()), "{ip}");
        }
    }

    #[test]
    fn playlists_kept_downloaded_are_offered() {
        let dir = std::env::temp_dir().join(format!("ytm-phone-offline-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let track = |id: &str| serde_json::to_value(Track { id: id.into(), title: format!("Song {id}"), ..Default::default() }).unwrap();
        let file = json!({
            "login": "someone",
            "channels": {
                "": {
                    "PL1": { "title": "Road trip", "author": "Me", "tracks": [track("aaaaaaaaaaa"), track("bbbbbbbbbbb")] },
                    "PL2": { "title": "Empty", "tracks": [] }
                }
            }
        });
        std::fs::write(dir.join("offline-playlists.json"), file.to_string()).unwrap();
        let lists = offline_lists(&dir);
        std::fs::remove_dir_all(&dir).unwrap();
        assert_eq!(lists.len(), 1, "{lists:?}");
        assert_eq!(lists[0]["id"], "PL1");
        assert_eq!(lists[0]["title"], "Road trip");
        assert_eq!(lists[0]["subtitle"], "Me");
        assert_eq!(lists[0]["songs"].as_array().map(Vec::len), Some(2));
        assert_eq!(lists[0]["songs"][1]["id"], "bbbbbbbbbbb");
        assert!(offline_lists(Path::new("/no/such/dir")).is_empty());
    }

    #[test]
    fn what_the_phone_plays_is_read() {
        let now = PhoneNow::parse("out=phone&id=aaaaaaaaaaa&title=One%20%2B%20one&artist=Her%0A&pos=61500&play=1").unwrap();
        assert_eq!(now, PhoneNow { here: true, id: "aaaaaaaaaaa".into(), title: "One + one".into(), artist: "Her".into(), position: Duration::from_millis(61_500), playing: true });
        assert!(!PhoneNow::parse("out=computer").unwrap().here);
        assert_eq!(PhoneNow::parse("out=phone&id=../etc").unwrap().id, "");
        assert_eq!(PhoneNow::parse("pos=lots"), None);
    }

    #[test]
    fn lyrics_go_to_the_phone_with_their_timing() {
        use crate::lyrics::{Line, Lyrics, Provider, Sync};
        let line = |start, text: &str| Line { start, dur: 2000, text: text.to_owned(), ..Line::default() };
        let l = Lyrics { lines: vec![line(1000, "first"), line(3000, "second")], sync: Sync::Line, provider: Provider::ALL[0], language: None, songwriters: vec![], unison: None };
        let v = lyrics_json(Some((l, -1500)));
        assert_eq!(v["synced"], true);
        assert_eq!(v["lines"][0]["t"], 0);
        assert_eq!(v["lines"][1]["t"], 1500);
        assert_eq!(v["lines"][1]["text"], "second");
        assert_eq!(lyrics_json(None)["lines"].as_array().map(Vec::len), Some(0));
    }

    #[test]
    fn a_phone_name_is_made_safe() {
        assert_eq!(phone_name("  Reiner’s iPhone "), Some("Reiner’s iPhone".to_owned()));
        assert_eq!(phone_name("a\r\nb"), Some("ab".to_owned()));
        assert_eq!(phone_name(" \t"), None);
        assert_eq!(phone_name(&"x".repeat(100)).map(|n| n.len()), Some(40));
    }

    #[test]
    fn the_link_carries_every_address() {
        assert_eq!(pair_link(&["192.168.1.2".into(), "pc.local".into()], "ab"), format!("reinersmusic://pair?host=192.168.1.2%2Cpc.local&port={PORT}&token=ab"));
    }

    #[tokio::test]
    async fn a_request_is_read_in_pieces() {
        let (mut a, mut b) = tokio::io::duplex(8);
        let send = tokio::spawn(async move { a.write_all(b"POST /v1/search?q=a%20b+c HTTP/1.1\r\nauthorization: Bearer xyz\r\nContent-Length: 2\r\n\r\n").await });
        let (req, length) = read_head(&mut b).await.unwrap();
        send.await.unwrap().unwrap();
        assert_eq!((req.method.as_str(), req.path.as_str(), req.arg("q"), req.token.as_deref(), length), ("POST", "/v1/search", Some("a b c"), Some("xyz"), 2));
    }

    /// Over a real socket: no secret, no answer; with it, state, commands and errors.
    #[test]
    fn the_server_asks_for_the_secret() {
        let dir = std::env::temp_dir().join(format!("ytm-phone-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let (resp, _keep) = unbounded();
        let backend = Backend::new(dir.clone(), resp, crate::audio::AudioHandle::silent(), Arc::new(|| {})).unwrap();
        let phone = Phone::new(backend.clone());
        assert!(phone.new_code());
        let token = phone.inner.token.read().unwrap().clone();
        assert_eq!(load_token(&dir.join("phone-link.json")), Some(token.clone()));
        phone.publish(State { player: remote::Snapshot { title: "Song".into(), ..Default::default() }, position_ms: 4200, ..Default::default() });
        let (done, answers) = std::sync::mpsc::channel();
        let inner = phone.inner.clone();
        backend.spawn(async move {
            let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
            let at = listener.local_addr().unwrap();
            tokio::spawn(async move {
                while let Ok((s, _)) = listener.accept().await {
                    let _ = serve(s, &inner).await;
                }
            });
            let asks = [
                "GET /v1/state HTTP/1.1\r\n\r\n".to_owned(),
                format!("GET /v1/state HTTP/1.1\r\nAuthorization: Bearer {token}\r\n\r\n"),
                format!("POST /v1/cmd HTTP/1.1\r\nAuthorization: Bearer {token}\r\nContent-Length: 14\r\n\r\n{{\"cmd\":\"next\"}}"),
                format!("GET /v1/song/..%2Fx HTTP/1.1\r\nAuthorization: Bearer {token}\r\n\r\n"),
            ];
            for ask in asks {
                let mut s = TcpStream::connect(at).await.unwrap();
                s.write_all(ask.as_bytes()).await.unwrap();
                let mut got = String::new();
                s.read_to_string(&mut got).await.unwrap();
                done.send(got).unwrap();
            }
        });
        let next = || answers.recv_timeout(Duration::from_secs(10)).unwrap();
        assert!(next().starts_with("HTTP/1.1 401"));
        let state = next();
        assert!(state.starts_with("HTTP/1.1 200") && state.contains(r#""title":"Song""#) && state.contains(r#""position_ms":4200"#), "{state}");
        assert!(next().starts_with("HTTP/1.1 200"));
        assert_eq!(phone.drain(), [Cmd::Player(remote::Cmd::Next)]);
        assert!(next().starts_with("HTTP/1.1 404"));
        let _ = std::fs::remove_dir_all(dir);
    }
}
