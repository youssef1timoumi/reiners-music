//! Signed in to a Reiner's Music server with Google: this computer is one of the account's
//! devices, and the others (an iPhone, another computer) show in Play on. See `accounts`
//! for the server's side.
//!
//! Signing in opens Google in the browser, which comes back to this computer only
//! (`127.0.0.1`, a port picked then) with a code. The server trades it with Google, so no
//! secret is kept in the app; what's kept is the device key the server gives back, in the
//! system's credential store.
//!
//! While signed in it tells the server what plays here every few seconds, lists the other
//! devices, and waits for commands sent to it (play this, pause, next…).

use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use base64::Engine;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use tokio::io::{AsyncReadExt, AsyncWriteExt};

use crate::backend::Backend;

const VAULT: &str = "reiners-music account";
/// How often it tells the server what plays here, and asks for the other devices.
const EVERY: Duration = Duration::from_secs(5);
/// How long the browser has to come back with a sign-in.
const SIGN_IN_WAIT: Duration = Duration::from_secs(300);

/// The server to sign in to when none was typed: set when building a release.
pub fn default_server() -> &'static str {
    option_env!("REINERS_DEFAULT_SERVER").unwrap_or("")
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
struct Saved {
    server: String,
    key: String,
    device: String,
    email: String,
    #[serde(default)]
    name: String,
}

/// Another device of the account.
#[derive(Clone, Debug, PartialEq)]
pub struct Device {
    pub id: String,
    pub name: String,
    /// "iphone", "windows", …
    pub kind: String,
    pub online: bool,
    pub title: String,
    pub artist: String,
    pub playing: bool,
}

impl Device {
    pub fn is_phone(&self) -> bool {
        matches!(self.kind.as_str(), "iphone" | "android")
    }
}

#[derive(Default)]
struct Shared {
    saved: Mutex<Option<Saved>>,
    devices: Mutex<Vec<Device>>,
    cmds: Mutex<Vec<crate::phone::Cmd>>,
    /// What plays here, told with the next presence.
    now: Mutex<Value>,
    /// Signing in now.
    busy: AtomicBool,
    /// What went wrong last, to show.
    error: Mutex<Option<String>>,
    /// Goes up when signed out or in again: loops of an older one end.
    round: AtomicU64,
}

pub struct Account {
    backend: Backend,
    data_dir: PathBuf,
    shared: Arc<Shared>,
}

/// A server address as typed: `https://` added when left out, no slash at the end.
pub fn normalize(server: &str) -> Option<String> {
    let s = server.trim().trim_end_matches('/');
    let s = if s.contains("://") { s.to_owned() } else { format!("https://{s}") };
    let url = url::Url::parse(&s).ok()?;
    // Plain HTTP only to this computer: anywhere else the device key would cross in the clear.
    let local = matches!(url.host_str(), Some("127.0.0.1" | "localhost"));
    (url.scheme() == "https" || (url.scheme() == "http" && local)).then_some(s).filter(|_| url.host_str().is_some_and(|h| !h.is_empty()))
}

impl Account {
    pub fn new(backend: Backend) -> Self {
        let data_dir = backend.data_dir().to_path_buf();
        let saved = crate::vault::get(VAULT, &data_dir).and_then(|b| serde_json::from_slice::<Saved>(&b).ok());
        let me = Self { backend, data_dir, shared: Arc::default() };
        if let Some(saved) = saved {
            *me.shared.saved.lock().unwrap() = Some(saved);
            me.start();
        }
        me
    }

    /// The Google account signed in here, and its server.
    pub fn signed_in(&self) -> Option<(String, String)> {
        self.shared.saved.lock().unwrap().as_ref().map(|s| (s.email.clone(), s.server.clone()))
    }

    pub fn busy(&self) -> bool {
        self.shared.busy.load(Ordering::Relaxed)
    }

    pub fn take_error(&self) -> Option<String> {
        self.shared.error.lock().unwrap().take()
    }

    /// The account's other devices, as last heard.
    pub fn devices(&self) -> Vec<Device> {
        self.shared.devices.lock().unwrap().clone()
    }

    pub fn drain(&self) -> Vec<crate::phone::Cmd> {
        std::mem::take(&mut *self.shared.cmds.lock().unwrap())
    }

    /// What plays here, for the others to see.
    pub fn publish(&self, now: Value) {
        *self.shared.now.lock().unwrap() = now;
    }

    /// Opens Google in the browser to sign in, then signs this computer in to `server`.
    pub fn sign_in(&self, server: &str) {
        let Some(server) = normalize(server) else {
            *self.shared.error.lock().unwrap() = Some(crate::tr!("account-bad-server").to_owned());
            return;
        };
        if self.shared.busy.swap(true, Ordering::Relaxed) {
            return;
        }
        let (shared, http, data_dir, backend) = (self.shared.clone(), self.backend.http(), self.data_dir.clone(), self.backend.clone());
        self.backend.spawn(async move {
            let result = sign_in(&http, &server).await;
            shared.busy.store(false, Ordering::Relaxed);
            match result {
                Ok(saved) => {
                    if let Err(e) = crate::vault::set(VAULT, &data_dir, &serde_json::to_vec(&saved).unwrap_or_default()) {
                        log::warn!("account: couldn't keep the sign-in: {e:#}");
                    }
                    *shared.saved.lock().unwrap() = Some(saved);
                    run(shared.clone(), backend.clone());
                }
                Err(e) => *shared.error.lock().unwrap() = Some(format!("{e:#}")),
            }
            backend.wake();
        });
    }

    /// This computer stops being one of the account's devices.
    pub fn sign_out(&self) {
        self.shared.round.fetch_add(1, Ordering::Relaxed);
        let saved = self.shared.saved.lock().unwrap().take();
        self.shared.devices.lock().unwrap().clear();
        crate::vault::delete(VAULT, &self.data_dir);
        if let Some(saved) = saved {
            let http = self.backend.http();
            self.backend.spawn(async move {
                let _ = http.post(format!("{}/v1/account/signout", saved.server)).bearer_auth(&saved.key).timeout(Duration::from_secs(10)).send().await;
            });
        }
    }

    /// Sends `cmd` to another device of the account (see `phone::parse_cmd` and `play`).
    pub fn send(&self, device: &str, cmd: Value) {
        let Some(saved) = self.shared.saved.lock().unwrap().clone() else { return };
        let (http, device, shared, backend) = (self.backend.http(), device.to_owned(), self.shared.clone(), self.backend.clone());
        self.backend.spawn(async move {
            let sent = http.post(format!("{}/v1/devices/{device}/cmd", saved.server)).bearer_auth(&saved.key).json(&cmd).timeout(Duration::from_secs(10)).send().await;
            if !sent.is_ok_and(|r| r.status().is_success()) {
                *shared.error.lock().unwrap() = Some(crate::tr!("account-not-sent").to_owned());
                backend.wake();
            }
        });
    }

    fn start(&self) {
        run(self.shared.clone(), self.backend.clone());
    }
}

/// The music handed to another device: these songs, from `index`, at `position`.
pub fn play(tracks: &[crate::model::Track], index: usize, position: Duration) -> Value {
    let songs: Vec<crate::phone::Song> = tracks.iter().map(Into::into).collect();
    json!({ "cmd": "play", "songs": songs, "index": index, "position_ms": position.as_millis() as u64 })
}

/// Telling the server what plays, listing devices, and waiting for commands, until signed
/// out (or the key stops working).
fn run(shared: Arc<Shared>, backend: Backend) {
    let round = shared.round.load(Ordering::Relaxed);
    let live = {
        let shared = shared.clone();
        move || shared.round.load(Ordering::Relaxed) == round
    };
    let Some(saved) = shared.saved.lock().unwrap().clone() else { return };
    let http = backend.http();
    {
        let (shared, saved, http, backend, live) = (shared.clone(), saved.clone(), http.clone(), backend.clone(), live.clone());
        backend.clone().spawn(async move {
            while live() {
                let now = shared.now.lock().unwrap().clone();
                let _ = http.post(format!("{}/v1/presence", saved.server)).bearer_auth(&saved.key).json(&now).timeout(Duration::from_secs(10)).send().await;
                match http.get(format!("{}/v1/devices", saved.server)).bearer_auth(&saved.key).timeout(Duration::from_secs(10)).send().await {
                    Ok(r) if r.status() == reqwest::StatusCode::UNAUTHORIZED => {
                        // Signed out elsewhere (or the server forgot it): not a device any more.
                        if live() {
                            shared.round.fetch_add(1, Ordering::Relaxed);
                            shared.saved.lock().unwrap().take();
                            shared.devices.lock().unwrap().clear();
                            *shared.error.lock().unwrap() = Some(crate::tr!("account-signed-out").to_owned());
                            backend.wake();
                        }
                        return;
                    }
                    Ok(r) if r.status().is_success() => {
                        if let Ok(list) = r.json::<Value>().await {
                            let devices = parse_devices(&list);
                            let mut kept = shared.devices.lock().unwrap();
                            if *kept != devices {
                                *kept = devices;
                                backend.wake();
                            }
                        }
                    }
                    _ => {}
                }
                tokio::time::sleep(EVERY).await;
            }
        });
    }
    backend.clone().spawn(async move {
        while live() {
            let got = http.get(format!("{}/v1/inbox?wait=20", saved.server)).bearer_auth(&saved.key).timeout(Duration::from_secs(40)).send().await;
            let list = match got {
                Ok(r) if r.status().is_success() => r.json::<Vec<Value>>().await.unwrap_or_default(),
                _ => {
                    tokio::time::sleep(EVERY).await;
                    continue;
                }
            };
            if !live() {
                return;
            }
            let cmds: Vec<_> = list.iter().filter_map(|m| m.get("cmd")).filter_map(parse_cmd).collect();
            if !cmds.is_empty() {
                shared.cmds.lock().unwrap().extend(cmds);
                backend.wake();
            }
        }
    });
}

/// A command from another device: the same as a linked phone's.
fn parse_cmd(cmd: &Value) -> Option<crate::phone::Cmd> {
    if cmd.get("cmd").and_then(Value::as_str) == Some("play") {
        return crate::phone::parse_play(cmd.to_string().as_bytes());
    }
    crate::phone::parse_cmd(&cmd.to_string())
}

fn parse_devices(list: &Value) -> Vec<Device> {
    let text = |v: &Value, k: &str| v.get(k).and_then(Value::as_str).unwrap_or_default().chars().filter(|c| !c.is_control()).take(80).collect::<String>();
    list.get("devices")
        .and_then(Value::as_array)
        .map(|all| {
            all.iter()
                .filter(|d| d.get("me").and_then(Value::as_bool) != Some(true))
                .map(|d| {
                    let now = d.get("now").cloned().unwrap_or(Value::Null);
                    Device {
                        id: text(d, "id"),
                        name: text(d, "name"),
                        kind: text(d, "kind"),
                        online: d.get("online").and_then(Value::as_bool).unwrap_or(false),
                        title: text(&now, "title"),
                        artist: text(&now, "artist"),
                        playing: now.get("playing").and_then(Value::as_bool).unwrap_or(false),
                    }
                })
                .filter(|d| !d.id.is_empty())
                .collect()
        })
        .unwrap_or_default()
}

/// 32 random bytes, URL-safe base64: a PKCE verifier or a state.
fn random_text() -> anyhow::Result<String> {
    let mut raw = [0u8; 32];
    getrandom::fill(&mut raw).map_err(|e| anyhow::anyhow!("no randomness: {e}"))?;
    Ok(base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(raw))
}

fn challenge(verifier: &str) -> String {
    base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(Sha256::digest(verifier.as_bytes()))
}

/// What Google's redirect brought: its code, if its state is ours.
fn code_from(request_line: &str, state: &str) -> Result<String, String> {
    let target = request_line.split(' ').nth(1).unwrap_or_default();
    let query = target.split_once('?').map(|(_, q)| q).unwrap_or_default();
    let args: Vec<(String, String)> = url::form_urlencoded::parse(query.as_bytes()).into_owned().collect();
    let arg = |k: &str| args.iter().find(|(n, _)| n == k).map(|(_, v)| v.clone());
    if arg("state").as_deref() != Some(state) {
        return Err("that sign-in wasn't started here".into());
    }
    if let Some(e) = arg("error") {
        return Err(if e == "access_denied" { "signing in was cancelled".into() } else { format!("Google said: {e}") });
    }
    arg("code").filter(|c| !c.is_empty()).ok_or_else(|| "Google sent no sign-in".into())
}

async fn sign_in(http: &reqwest::Client, server: &str) -> anyhow::Result<Saved> {
    #[derive(Deserialize)]
    struct Config {
        #[serde(default)]
        google: bool,
        desktop_client_id: Option<String>,
    }
    let config: Config = http.get(format!("{server}/v1/account/config")).timeout(Duration::from_secs(15)).send().await?.error_for_status()?.json().await.map_err(|_| anyhow::anyhow!("{}", crate::tr!("account-not-a-server")))?;
    let client_id = config.desktop_client_id.filter(|_| config.google).ok_or_else(|| anyhow::anyhow!("{}", crate::tr!("account-no-google")))?;

    let listener = tokio::net::TcpListener::bind(("127.0.0.1", 0)).await?;
    let redirect = format!("http://127.0.0.1:{}", listener.local_addr()?.port());
    let (verifier, state) = (random_text()?, random_text()?);
    let mut auth = url::Url::parse("https://accounts.google.com/o/oauth2/v2/auth")?;
    auth.query_pairs_mut()
        .append_pair("client_id", &client_id)
        .append_pair("redirect_uri", &redirect)
        .append_pair("response_type", "code")
        .append_pair("scope", "openid email profile")
        .append_pair("code_challenge", &challenge(&verifier))
        .append_pair("code_challenge_method", "S256")
        .append_pair("state", &state)
        .append_pair("prompt", "select_account");
    crate::lastfm::open_browser(auth.as_str());

    // The browser comes back here; anything else that knocks without our state is turned away.
    let code = tokio::time::timeout(SIGN_IN_WAIT, async {
        loop {
            let (mut stream, _) = listener.accept().await?;
            let mut buf = vec![0u8; 8192];
            let n = tokio::time::timeout(Duration::from_secs(10), stream.read(&mut buf)).await.unwrap_or(Ok(0)).unwrap_or(0);
            let head = String::from_utf8_lossy(&buf[..n]);
            let line = head.lines().next().unwrap_or_default();
            if !line.starts_with("GET ") || line.contains("favicon") {
                let _ = stream.write_all(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n").await;
                continue;
            }
            let got = code_from(line, &state);
            let page = match &got {
                Ok(_) => crate::tr!("account-browser-done").to_owned(),
                Err(e) => e.clone(),
            };
            let body = format!("<!doctype html><meta charset=utf-8><title>Reiner's Music</title><body style=\"font:16px system-ui;background:#111;color:#eee;display:grid;place-items:center;height:90vh\"><p>{}</p>", html_escape(&page));
            let reply = format!("HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n{body}", body.len());
            let _ = stream.write_all(reply.as_bytes()).await;
            let _ = stream.shutdown().await;
            return got.map_err(|e| anyhow::anyhow!(e));
        }
    })
    .await
    .map_err(|_| anyhow::anyhow!("{}", crate::tr!("account-timed-out")))??;
    drop(listener);

    #[derive(Deserialize)]
    struct Signed {
        key: String,
        device: String,
        email: String,
        #[serde(default)]
        name: String,
    }
    let name = std::env::var("COMPUTERNAME").or_else(|_| std::env::var("HOSTNAME")).unwrap_or_else(|_| "Computer".into());
    let reply = http
        .post(format!("{server}/v1/account/google"))
        .json(&json!({ "code": code, "code_verifier": verifier, "redirect_uri": redirect, "client": "desktop", "device_name": name, "device_kind": std::env::consts::OS }))
        .timeout(Duration::from_secs(30))
        .send()
        .await?;
    if !reply.status().is_success() {
        #[derive(Deserialize)]
        struct Why {
            error: String,
        }
        let why = reply.json::<Why>().await.map(|w| w.error).unwrap_or_else(|_| "the server turned that sign-in down".into());
        anyhow::bail!(why);
    }
    let signed: Signed = reply.json().await?;
    anyhow::ensure!(signed.key.len() == 64 && signed.key.bytes().all(|b| b.is_ascii_hexdigit()), "the server sent no key");
    Ok(Saved { server: server.to_owned(), key: signed.key, device: signed.device, email: signed.email, name: signed.name })
}

fn html_escape(text: &str) -> String {
    text.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn servers_are_https_or_this_computer() {
        assert_eq!(normalize("reinersbot.space/music/").as_deref(), Some("https://reinersbot.space/music"));
        assert_eq!(normalize("https://example.com").as_deref(), Some("https://example.com"));
        assert_eq!(normalize("http://127.0.0.1:26541").as_deref(), Some("http://127.0.0.1:26541"));
        assert_eq!(normalize("http://example.com"), None);
        assert_eq!(normalize("  "), None);
    }

    #[test]
    fn only_our_sign_in_is_taken() {
        assert_eq!(code_from("GET /?state=abc&code=4%2Fxyz HTTP/1.1", "abc"), Ok("4/xyz".into()));
        assert!(code_from("GET /?state=other&code=x HTTP/1.1", "abc").is_err());
        assert!(code_from("GET /?state=abc&error=access_denied HTTP/1.1", "abc").is_err());
        assert!(code_from("GET / HTTP/1.1", "abc").is_err());
    }

    #[test]
    fn pkce_matches_the_rfc() {
        // RFC 7636, appendix B.
        assert_eq!(challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM");
    }

    #[test]
    fn the_others_are_listed_not_this_one() {
        let list = json!({ "devices": [
            { "id": "a", "name": "PC", "kind": "windows", "me": true, "online": true, "now": null },
            { "id": "b", "name": "iPhone", "kind": "iphone", "me": false, "online": true, "now": { "title": "Song", "artist": "Band", "playing": true } },
        ]});
        let devices = parse_devices(&list);
        assert_eq!(devices.len(), 1);
        assert_eq!((devices[0].name.as_str(), devices[0].title.as_str(), devices[0].playing), ("iPhone", "Song", true));
    }

    #[test]
    fn commands_from_devices_are_the_phones() {
        assert_eq!(parse_cmd(&json!({ "cmd": "pause" })), Some(crate::phone::Cmd::Pause));
        let track = crate::model::Track { id: "abcdefghijk".into(), title: "T".into(), ..Default::default() };
        assert!(matches!(parse_cmd(&play(&[track], 0, Duration::from_secs(3))), Some(crate::phone::Cmd::Play { index: 0, .. })));
    }
}
