//! Accounts on a Reiner's Music server (`--serve`): sign in with Google, and every device
//! of the same Google account knows the others, as places the music can go.
//!
//! - A device signs in with Google in the browser, and gives the server what Google gave
//!   back (a code, which the server trades with Google itself, so the computer app holds
//!   no secret). The server asks Google whether the sign-in is genuine (`tokeninfo`), made
//!   for this app (its client IDs), and for an allowed email (`REINERS_ALLOWED_EMAILS`:
//!   with none listed, nobody gets in, since a server fetches songs with its own sign-in).
//!
//!   Set up with `REINERS_GOOGLE_DESKTOP_CLIENT_ID` and `REINERS_GOOGLE_DESKTOP_SECRET` (a
//!   "Desktop app" OAuth client) and `REINERS_GOOGLE_IOS_CLIENT_ID` (an "iOS" one), made in
//!   Google Cloud Console. The apps read the IDs from the server (`config`).
//! - It gets a device key of its own (256-bit, kept hashed), sent with each request after.
//! - Devices tell the server what they play (`presence`), list each other (`devices`), and
//!   send each other commands, kept for the one they're for until it asks (`inbox`, which
//!   waits for one). So a phone and a computer reach each other through the server, from
//!   anywhere, with no address of their own.
//!
//! Songs are never kept here: only the accounts, their devices and what each plays now.

use std::collections::{HashMap, VecDeque};
use std::path::PathBuf;
use std::sync::Mutex;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

/// Seen this lately, a device counts as on.
const ONLINE: Duration = Duration::from_secs(70);
/// Commands kept for a device that hasn't asked yet; older ones go first.
const INBOX: usize = 32;
/// Devices one account may have.
const MAX_DEVICES: usize = 12;
/// What a device says it plays, at most.
const MAX_STATE: usize = 16 * 1024;
/// A command, at most: one handing the music over carries its songs.
const MAX_CMD: usize = 128 * 1024;

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
struct Store {
    users: Vec<User>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
struct User {
    /// Google's ID for the account: what stays the same when the email changes.
    sub: String,
    email: String,
    name: String,
    made: u64,
    devices: Vec<Device>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
struct Device {
    id: String,
    name: String,
    kind: String,
    /// SHA-256 of the device key, hex.
    hash: String,
    made: u64,
}

/// Who a device key belongs to.
#[derive(Clone, Debug, PartialEq)]
pub struct Who {
    pub sub: String,
    pub device: String,
}

#[derive(Default)]
struct Live {
    seen: Option<Instant>,
    state: Value,
    inbox: VecDeque<Value>,
}

pub struct Accounts {
    file: PathBuf,
    store: Mutex<Store>,
    live: Mutex<HashMap<String, Live>>,
    /// Woken when a command arrives: inboxes waiting look again.
    arrived: tokio::sync::Notify,
}

/// What Google says about an ID token (`tokeninfo`): the parts checked.
#[derive(Debug, Deserialize)]
pub struct Claims {
    pub iss: String,
    pub aud: String,
    pub sub: String,
    #[serde(default)]
    pub email: String,
    /// "true" or true, depending.
    #[serde(default)]
    pub email_verified: Value,
    #[serde(default)]
    pub name: String,
    /// Seconds since 1970, as a string or a number.
    pub exp: Value,
}

fn now_secs() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs())
}

fn list(var: &str) -> Vec<String> {
    std::env::var(var).unwrap_or_default().split(',').map(|s| s.trim().to_ascii_lowercase()).filter(|s| !s.is_empty()).collect()
}

/// Whether Google's answer is for this app and an allowed, verified email, and still good.
pub fn check(claims: &Claims, client_ids: &[String], allowed: &[String], now: u64) -> Result<(), &'static str> {
    if claims.iss != "accounts.google.com" && claims.iss != "https://accounts.google.com" {
        return Err("not a Google sign-in");
    }
    if !client_ids.iter().any(|id| id.eq_ignore_ascii_case(&claims.aud)) {
        return Err("that sign-in isn't for Reiner's Music");
    }
    let exp = claims.exp.as_u64().or_else(|| claims.exp.as_str()?.parse().ok()).unwrap_or(0);
    if exp <= now {
        return Err("that sign-in has expired: sign in again");
    }
    let verified = claims.email_verified == json!(true) || claims.email_verified == json!("true");
    if !verified || claims.sub.is_empty() || claims.sub.len() > 64 {
        return Err("Google hasn't verified that email");
    }
    if !allowed.iter().any(|e| e == &claims.email.to_ascii_lowercase()) {
        return Err("this server isn't open to that Google account: ask its owner to add it");
    }
    Ok(())
}

fn var(name: &str) -> Option<String> {
    std::env::var(name).ok().map(|v| v.trim().to_owned()).filter(|v| !v.is_empty())
}

/// The OAuth clients sign-ins may be made for.
fn client_ids() -> Vec<String> {
    let mut ids = list("REINERS_GOOGLE_CLIENT_IDS");
    ids.extend(["REINERS_GOOGLE_DESKTOP_CLIENT_ID", "REINERS_GOOGLE_IOS_CLIENT_ID"].iter().filter_map(|v| var(v)).map(|v| v.to_ascii_lowercase()));
    ids
}

/// What the apps need to sign in here: the client IDs, which aren't secret.
pub fn config() -> Value {
    json!({
        "google": Accounts::enabled(),
        "desktop_client_id": var("REINERS_GOOGLE_DESKTOP_CLIENT_ID"),
        "ios_client_id": var("REINERS_GOOGLE_IOS_CLIENT_ID"),
    })
}

/// A redirect Google may send a sign-in back to: this computer only, or the iPhone app's.
fn redirect_ok(client: &str, redirect: &str) -> bool {
    match client {
        "desktop" => redirect.strip_prefix("http://127.0.0.1:").is_some_and(|rest| {
            let port = rest.split('/').next().unwrap_or_default();
            !port.is_empty() && port.parse::<u16>().is_ok() && rest[port.len()..].bytes().all(|b| b.is_ascii_alphanumeric() || b == b'/')
        }),
        "ios" => var("REINERS_GOOGLE_IOS_CLIENT_ID").is_some_and(|id| {
            let scheme = format!("com.googleusercontent.apps.{}", id.trim_end_matches(".apps.googleusercontent.com"));
            redirect == format!("{scheme}:/oauth2redirect")
        }),
        _ => false,
    }
}

/// Trades the code Google gave the app (with its PKCE verifier) for an ID token.
pub async fn exchange(http: &reqwest::Client, client: &str, code: &str, verifier: &str, redirect: &str) -> anyhow::Result<String> {
    anyhow::ensure!(redirect_ok(client, redirect), "that sign-in didn't come back to this app");
    anyhow::ensure!(code.len() < 1024 && (43..=128).contains(&verifier.len()), "not a sign-in");
    let (id, secret) = match client {
        "desktop" => (var("REINERS_GOOGLE_DESKTOP_CLIENT_ID"), var("REINERS_GOOGLE_DESKTOP_SECRET")),
        _ => (var("REINERS_GOOGLE_IOS_CLIENT_ID"), None),
    };
    let id = id.ok_or_else(|| anyhow::anyhow!("signing in from this app isn't set up on this server"))?;
    let mut form = vec![("code", code), ("client_id", &id), ("code_verifier", verifier), ("redirect_uri", redirect), ("grant_type", "authorization_code")];
    if let Some(secret) = &secret {
        form.push(("client_secret", secret));
    }
    #[derive(Deserialize)]
    struct Tokens {
        id_token: String,
    }
    let reply = http.post("https://oauth2.googleapis.com/token").form(&form).timeout(Duration::from_secs(15)).send().await?;
    anyhow::ensure!(reply.status().is_success(), "Google didn't accept that sign-in ({})", reply.status());
    Ok(reply.json::<Tokens>().await?.id_token)
}

/// Asks Google whether `id_token` is genuine, and what it says.
pub async fn verify(http: &reqwest::Client, id_token: &str) -> anyhow::Result<Claims> {
    anyhow::ensure!(id_token.len() < 4096 && id_token.bytes().all(|b| b.is_ascii_graphic()), "not a sign-in token");
    let reply = http
        .get("https://oauth2.googleapis.com/tokeninfo")
        .query(&[("id_token", id_token)])
        .timeout(Duration::from_secs(10))
        .send()
        .await?;
    anyhow::ensure!(reply.status().is_success(), "Google didn't accept that sign-in");
    Ok(reply.json().await?)
}

/// A device's name or kind as given: printable, short.
fn clean(text: &str, max: usize, or: &str) -> String {
    let t: String = text.chars().filter(|c| !c.is_control()).take(max).collect();
    let t = t.trim();
    if t.is_empty() { or.to_owned() } else { t.to_owned() }
}

impl Accounts {
    pub fn open(file: PathBuf) -> Self {
        let store = std::fs::read(&file).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default();
        Self { file, store: Mutex::new(store), live: Mutex::new(HashMap::new()), arrived: tokio::sync::Notify::new() }
    }

    /// Whether signing in with Google is set up here.
    pub fn enabled() -> bool {
        !client_ids().is_empty()
    }

    fn save(&self, store: &Store) -> anyhow::Result<()> {
        crate::phone::write_private(&self.file, &serde_json::to_vec_pretty(store)?)
    }

    /// A Google sign-in checked: the account (made the first time) gets a new device, whose
    /// key is returned, shown to this device only.
    pub fn sign_in(&self, claims: &Claims, device_name: &str, kind: &str) -> anyhow::Result<(String, Who)> {
        check(claims, &client_ids(), &list("REINERS_ALLOWED_EMAILS"), now_secs()).map_err(|e| anyhow::anyhow!(e))?;
        self.add_device(&claims.sub, &claims.email, &claims.name, device_name, kind)
    }

    fn add_device(&self, sub: &str, email: &str, name: &str, device_name: &str, kind: &str) -> anyhow::Result<(String, Who)> {
        let key = crate::phone::new_key()?;
        let id = crate::phone::new_key()?[..16].to_owned();
        let mut store = self.store.lock().unwrap();
        let user = match store.users.iter().position(|u| u.sub == sub) {
            Some(i) => &mut store.users[i],
            None => {
                store.users.push(User { sub: sub.to_owned(), email: String::new(), name: String::new(), made: now_secs(), devices: Vec::new() });
                store.users.last_mut().unwrap()
            }
        };
        user.email = email.to_owned();
        user.name = clean(name, 60, "");
        let device_name = clean(device_name, 40, "Device");
        let kind = clean(kind, 16, "other").to_ascii_lowercase();
        // Signing in again on the same device takes its place, rather than adding another.
        user.devices.retain(|d| !(d.name == device_name && d.kind == kind));
        if user.devices.len() >= MAX_DEVICES {
            user.devices.remove(0);
        }
        user.devices.push(Device { id: id.clone(), name: device_name, kind, hash: crate::phone::hash_key(&key), made: now_secs() });
        let snapshot = store.clone();
        drop(store);
        self.save(&snapshot)?;
        Ok((key, Who { sub: sub.to_owned(), device: id }))
    }

    /// The device a key belongs to. Every device is compared, in constant time each.
    pub fn who(&self, key: &str) -> Option<Who> {
        if key.len() != 64 || !key.bytes().all(|b| b.is_ascii_hexdigit()) {
            return None;
        }
        let hash = crate::phone::hash_key(key);
        let store = self.store.lock().unwrap();
        let mut found = None;
        for user in &store.users {
            for d in &user.devices {
                if crate::phone::same_text(&d.hash, &hash) {
                    found = Some(Who { sub: user.sub.clone(), device: d.id.clone() });
                }
            }
        }
        found
    }

    /// What `who` plays now, said every few seconds: it also counts as being seen.
    pub fn presence(&self, who: &Who, state: &[u8]) {
        let state = (state.len() <= MAX_STATE).then(|| serde_json::from_slice(state).ok()).flatten().unwrap_or(Value::Null);
        let mut live = self.live.lock().unwrap();
        let l = live.entry(who.device.clone()).or_default();
        l.seen = Some(Instant::now());
        l.state = state;
    }

    /// The account's devices, `who`'s own first, with whether each is on and what it plays.
    pub fn devices(&self, who: &Who) -> Value {
        let store = self.store.lock().unwrap();
        let live = self.live.lock().unwrap();
        let Some(user) = store.users.iter().find(|u| u.sub == who.sub) else { return json!([]) };
        let mut out: Vec<Value> = user
            .devices
            .iter()
            .map(|d| {
                let l = live.get(&d.id);
                json!({
                    "id": d.id,
                    "name": d.name,
                    "kind": d.kind,
                    "me": d.id == who.device,
                    "online": l.and_then(|l| l.seen).is_some_and(|s| s.elapsed() < ONLINE),
                    "now": l.map_or(Value::Null, |l| l.state.clone()),
                })
            })
            .collect();
        out.sort_by_key(|d| !d["me"].as_bool().unwrap_or(false));
        json!({ "email": user.email, "name": user.name, "devices": out })
    }

    /// A command for another device of the same account. False when there's no such device.
    pub fn send(&self, who: &Who, to: &str, command: &[u8]) -> bool {
        let Ok(command) = serde_json::from_slice::<Value>(command) else { return false };
        if command.to_string().len() > MAX_CMD || !self.same_account(who, to) {
            return false;
        }
        let mut live = self.live.lock().unwrap();
        let inbox = &mut live.entry(to.to_owned()).or_default().inbox;
        inbox.push_back(json!({ "from": who.device, "cmd": command }));
        while inbox.len() > INBOX {
            inbox.pop_front();
        }
        drop(live);
        self.arrived.notify_waiters();
        true
    }

    fn same_account(&self, who: &Who, device: &str) -> bool {
        let store = self.store.lock().unwrap();
        store.users.iter().find(|u| u.sub == who.sub).is_some_and(|u| u.devices.iter().any(|d| d.id == device))
    }

    /// The commands waiting for `who`, waiting up to `wait` for one if there are none.
    pub async fn inbox(&self, who: &Who, wait: Duration) -> Vec<Value> {
        let until = tokio::time::Instant::now() + wait;
        loop {
            // Asked to be woken before looking, so a command sent in between isn't missed.
            let woken = self.arrived.notified();
            {
                let mut live = self.live.lock().unwrap();
                let l = live.entry(who.device.clone()).or_default();
                l.seen = Some(Instant::now());
                if !l.inbox.is_empty() {
                    return l.inbox.drain(..).collect();
                }
            }
            if tokio::time::timeout_at(until, woken).await.is_err() {
                return Vec::new();
            }
        }
    }

    /// Signs a device of the account out: its key stops working at once.
    pub fn remove(&self, who: &Who, device: &str) -> bool {
        let mut store = self.store.lock().unwrap();
        let Some(user) = store.users.iter_mut().find(|u| u.sub == who.sub) else { return false };
        let before = user.devices.len();
        user.devices.retain(|d| d.id != device);
        let removed = user.devices.len() != before;
        let snapshot = store.clone();
        drop(store);
        if removed {
            let _ = self.save(&snapshot);
            self.live.lock().unwrap().remove(device);
        }
        removed
    }

    /// Who has an account here, for `--serve list-accounts`.
    pub fn summary(&self) -> Vec<(String, usize)> {
        self.store.lock().unwrap().users.iter().map(|u| (u.email.clone(), u.devices.len())).collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn claims(aud: &str, email: &str, exp: u64) -> Claims {
        Claims {
            iss: "https://accounts.google.com".into(),
            aud: aud.into(),
            sub: "1234".into(),
            email: email.into(),
            email_verified: json!("true"),
            name: "Reiner".into(),
            exp: json!(exp.to_string()),
        }
    }

    #[test]
    fn only_this_apps_allowed_verified_unexpired_sign_ins() {
        let ids = ["app.apps.googleusercontent.com".to_owned()];
        let allowed = ["me@gmail.com".to_owned()];
        assert_eq!(check(&claims("app.apps.googleusercontent.com", "Me@Gmail.com", 200), &ids, &allowed, 100), Ok(()));
        assert!(check(&claims("other.apps.googleusercontent.com", "me@gmail.com", 200), &ids, &allowed, 100).is_err());
        assert!(check(&claims("app.apps.googleusercontent.com", "stranger@gmail.com", 200), &ids, &allowed, 100).is_err());
        assert!(check(&claims("app.apps.googleusercontent.com", "me@gmail.com", 50), &ids, &allowed, 100).is_err());
        let mut unverified = claims("app.apps.googleusercontent.com", "me@gmail.com", 200);
        unverified.email_verified = json!(false);
        assert!(check(&unverified, &ids, &allowed, 100).is_err());
        let mut forged = claims("app.apps.googleusercontent.com", "me@gmail.com", 200);
        forged.iss = "evil.example".into();
        assert!(check(&forged, &ids, &allowed, 100).is_err());
        // Nobody listed: nobody gets in.
        assert!(check(&claims("app.apps.googleusercontent.com", "me@gmail.com", 200), &ids, &[], 100).is_err());
    }

    fn temp(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("reiners-music-accounts-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir.join("accounts.json")
    }

    #[tokio::test]
    async fn devices_of_one_account_see_and_reach_each_other_only() {
        let file = temp("devices");
        let a = Accounts::open(file.clone());
        let (pc_key, pc) = a.add_device("1", "me@gmail.com", "Me", "My PC", "windows").unwrap();
        let (_, phone) = a.add_device("1", "me@gmail.com", "Me", "iPhone", "iphone").unwrap();
        let (_, stranger) = a.add_device("2", "x@gmail.com", "X", "Their PC", "windows").unwrap();
        assert_eq!(a.who(&pc_key), Some(pc.clone()));
        assert_eq!(a.who(&"ab".repeat(32)), None);

        a.presence(&phone, br#"{"title":"Song","playing":true}"#);
        let list = a.devices(&pc);
        let devices = list["devices"].as_array().unwrap();
        assert_eq!(devices.len(), 2, "only this account's");
        assert_eq!(devices[0]["me"], json!(true));
        assert_eq!(devices[1]["online"], json!(true));
        assert_eq!(devices[1]["now"]["title"], json!("Song"));

        assert!(a.send(&pc, &phone.device, br#"{"cmd":"pause"}"#));
        assert!(!a.send(&stranger, &phone.device, br#"{"cmd":"pause"}"#), "not another account's");
        let got = a.inbox(&phone, Duration::from_millis(10)).await;
        assert_eq!(got.len(), 1);
        assert_eq!(got[0]["from"], json!(pc.device));
        assert!(a.inbox(&phone, Duration::from_millis(10)).await.is_empty());

        // Kept on disk: a restart keeps everyone signed in.
        let again = Accounts::open(file.clone());
        assert_eq!(again.who(&pc_key), Some(pc.clone()));
        assert!(again.remove(&pc, &pc.device));
        assert_eq!(again.who(&pc_key), None);
        let _ = std::fs::remove_dir_all(file.parent().unwrap());
    }

    #[tokio::test]
    async fn an_inbox_waits_for_a_command() {
        let a = std::sync::Arc::new(Accounts::open(temp("wait")));
        let (_, pc) = a.add_device("1", "me@gmail.com", "Me", "PC", "windows").unwrap();
        let (_, phone) = a.add_device("1", "me@gmail.com", "Me", "iPhone", "iphone").unwrap();
        let waiting = tokio::spawn({
            let a = a.clone();
            async move { a.inbox(&phone, Duration::from_secs(5)).await }
        });
        tokio::time::sleep(Duration::from_millis(50)).await;
        assert!(a.send(&pc, &waiting_target(&a, &pc), br#"{"cmd":"next"}"#));
        assert_eq!(waiting.await.unwrap().len(), 1);
    }

    fn waiting_target(a: &Accounts, me: &Who) -> String {
        a.devices(me)["devices"].as_array().unwrap().iter().find(|d| d["me"] == json!(false)).unwrap()["id"].as_str().unwrap().to_owned()
    }

    #[test]
    fn sign_ins_come_back_to_this_computer_only() {
        assert!(redirect_ok("desktop", "http://127.0.0.1:53123"));
        assert!(redirect_ok("desktop", "http://127.0.0.1:53123/"));
        assert!(!redirect_ok("desktop", "http://127.0.0.1.evil.com:80/"));
        assert!(!redirect_ok("desktop", "https://evil.com/"));
        assert!(!redirect_ok("desktop", "http://127.0.0.1:99999/"));
        assert!(!redirect_ok("other", "http://127.0.0.1:53123/"));
    }

    #[test]
    fn signing_in_again_on_a_device_takes_its_place() {
        let a = Accounts::open(temp("again"));
        let (old, _) = a.add_device("1", "me@gmail.com", "Me", "iPhone", "iphone").unwrap();
        let (new, me) = a.add_device("1", "me@gmail.com", "Me", "iPhone", "iphone").unwrap();
        assert_eq!(a.who(&old), None);
        assert!(a.who(&new).is_some());
        assert_eq!(a.devices(&me)["devices"].as_array().unwrap().len(), 1);
    }
}
