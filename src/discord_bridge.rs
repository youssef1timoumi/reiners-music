//! Play on › Discord: the voice channels Reiner's AI can play this computer's music in
//! (`discord_voice` sends it there). Only in builds made with `REINERS_DISCORD_OUT=1`, as
//! releases are: without it nothing of this shows.
//!
//! The bot gives each person a key of their own for it (never the bot's token, which
//! controls the bot in every server). It's never kept: closing the app forgets it. It's
//! sent to the bot's bridge, at the music server's address under `/discord`, which lists
//! only the servers and voice channels that person may use there.

use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use serde::Deserialize;
use serde_json::Value;

use crate::backend::Backend;
use crate::discord_voice::Speaker;

/// Whether this build has Play on › Discord.
pub const ENABLED: bool = match option_env!("REINERS_DISCORD_OUT") {
    Some(v) => matches!(v.as_bytes(), b"1"),
    None => false,
};

/// The music server and key `discord_voice` connects with.
static ACCESS: Mutex<Option<(String, String)>> = Mutex::new(None);
/// The channels listed, which a `Destination` names by their ID.
static CHANNELS: Mutex<Vec<Speaker>> = Mutex::new(Vec::new());

pub fn access() -> Option<(String, String)> {
    ACCESS.lock().unwrap().clone()
}

pub fn set_access(to: Option<(String, String)>) {
    *ACCESS.lock().unwrap() = to;
}

/// The voice channels listed so far.
pub fn speakers() -> Vec<Speaker> {
    CHANNELS.lock().unwrap().clone()
}

/// Where earlier builds kept the key: cleared, not read.
const VAULT: &str = "reiners-music discord";

#[derive(Clone, Debug, PartialEq, Deserialize)]
pub struct Guild {
    pub id: String,
    pub name: String,
    /// The one voice channel the key is for, when it's for one.
    #[serde(default)]
    pub only: Option<String>,
}

impl Guild {
    /// Its voice channel `c`, as an output.
    pub fn speaker(&self, c: &Channel) -> Speaker {
        Speaker { id: format!("{}-{}", self.id, c.id), name: format!("{} · {}", plain(&c.name), self.name), guild: self.id.clone(), channel: c.id.clone() }
    }
}

#[derive(Clone, Debug, PartialEq, Deserialize)]
pub struct Channel {
    pub id: String,
    pub name: String,
    /// The category it's under.
    #[serde(default)]
    pub category: Option<String>,
    /// People in it now.
    #[serde(default)]
    pub members: u32,
}

/// A channel's name without the decorations in front of it ("🔊・General"): its row has an
/// icon of its own, and fonts don't have all of them. One of decorations only stays.
pub fn plain(name: &str) -> &str {
    let name = name.trim();
    match name.trim_start_matches(|c: char| !c.is_alphanumeric()) {
        "" => name,
        rest => rest,
    }
}

#[derive(Default)]
struct Shared {
    key: Mutex<Option<String>>,
    guilds: Mutex<Option<Vec<Guild>>>,
    channels: Mutex<HashMap<String, Vec<Channel>>>,
    error: Mutex<Option<String>>,
    loading: AtomicBool,
}

pub struct Bridge {
    backend: Backend,
    shared: Arc<Shared>,
}

/// A key as the bot makes them: 64 hex digits.
pub fn is_key(key: &str) -> bool {
    key.len() == 64 && key.bytes().all(|b| b.is_ascii_hexdigit())
}

fn is_id(id: &str) -> bool {
    (17..=20).contains(&id.len()) && id.bytes().all(|b| b.is_ascii_digit())
}

impl Bridge {
    pub fn new(backend: Backend) -> Self {
        if ENABLED {
            crate::vault::delete(VAULT, backend.data_dir());
        }
        Self { backend, shared: Arc::default() }
    }

    pub fn has_key(&self) -> bool {
        self.shared.key.lock().unwrap().is_some()
    }

    /// Uses `key` till the app closes, in place of the one before; false if it isn't one.
    pub fn set_key(&self, key: &str) -> bool {
        let key = key.trim().to_ascii_lowercase();
        if !is_key(&key) {
            return false;
        }
        self.forget_key();
        *self.shared.key.lock().unwrap() = Some(key);
        true
    }

    pub fn forget_key(&self) {
        *self.shared.key.lock().unwrap() = None;
        *self.shared.guilds.lock().unwrap() = None;
        self.shared.channels.lock().unwrap().clear();
        CHANNELS.lock().unwrap().clear();
        set_access(None);
    }

    pub fn guilds(&self) -> Option<Vec<Guild>> {
        self.shared.guilds.lock().unwrap().clone()
    }

    pub fn channels(&self, guild: &str) -> Option<Vec<Channel>> {
        self.shared.channels.lock().unwrap().get(guild).cloned()
    }

    pub fn take_error(&self) -> Option<String> {
        self.shared.error.lock().unwrap().take()
    }

    /// The servers this key may use, asked again.
    pub fn load_guilds(&self, server: &str) {
        let shared = self.shared.clone();
        self.ask(server, "/v1/guilds".into(), move |reply| {
            if let Ok(list) = serde_json::from_value::<Vec<Guild>>(reply) {
                *shared.guilds.lock().unwrap() = Some(list.into_iter().filter(|g| is_id(&g.id)).collect());
            }
        });
    }

    pub fn load_channels(&self, server: &str, guild: &Guild) {
        if !is_id(&guild.id) {
            return;
        }
        let (shared, guild) = (self.shared.clone(), guild.clone());
        self.ask(server, format!("/v1/guilds/{}/voice", guild.id), move |reply| {
            if let Ok(list) = serde_json::from_value::<Vec<Channel>>(reply) {
                let list: Vec<Channel> = list.into_iter().filter(|c| is_id(&c.id)).collect();
                let mut all = CHANNELS.lock().unwrap();
                all.retain(|s| s.guild != guild.id);
                all.extend(list.iter().map(|c| guild.speaker(c)));
                shared.channels.lock().unwrap().insert(guild.id, list);
            }
        });
    }

    fn ask(&self, server: &str, path: String, done: impl FnOnce(Value) + Send + 'static) {
        let Some(key) = self.shared.key.lock().unwrap().clone() else { return };
        let Some(base) = crate::account::normalize(server) else {
            *self.shared.error.lock().unwrap() = Some(crate::tr!("account-bad-server").to_owned());
            return;
        };
        set_access(Some((base.clone(), key.clone())));
        let (http, shared, backend) = (self.backend.http(), self.shared.clone(), self.backend.clone());
        shared.loading.store(true, Ordering::Relaxed);
        self.backend.spawn(async move {
            let url = format!("{base}/discord{path}");
            let used = key.clone();
            let mut unknown = false;
            let result = async {
                let reply = http.get(url).bearer_auth(key).timeout(Duration::from_secs(20)).send().await?;
                let status = reply.status();
                unknown = status.as_u16() == 401;
                let value: Value = reply.json().await.unwrap_or(Value::Null);
                if status.is_success() {
                    return Ok(value);
                }
                let why = value.get("error").and_then(Value::as_str).unwrap_or_default().to_owned();
                Err(anyhow::anyhow!(match status.as_u16() {
                    401 => crate::tr!("discord-out-bad-key").to_owned(),
                    502 | 503 | 404 if why.is_empty() => crate::tr!("discord-out-unreachable").to_owned(),
                    _ => why,
                }))
            }
            .await;
            shared.loading.store(false, Ordering::Relaxed);
            match result {
                Ok(v) => done(v),
                Err(e) => {
                    *shared.error.lock().unwrap() = Some(format!("{e:#}"));
                    // Not the bot's, or no longer: it's asked for again, unless another is in already.
                    let mut kept = shared.key.lock().unwrap();
                    if unknown && kept.as_ref() == Some(&used) {
                        *kept = None;
                        *shared.guilds.lock().unwrap() = None;
                    }
                }
            }
            backend.wake();
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keys_and_ids_are_checked_before_anything_is_sent() {
        assert!(is_key(&"ab".repeat(32)));
        assert!(!is_key("MTE0NTk.bot-token-looking.thing"));
        assert!(is_id("123456789012345678"));
        assert!(!is_id("12345/../../admin"));
    }

    #[test]
    fn names_lose_the_decorations_in_front() {
        assert_eq!(plain("🔊・General"), "General");
        assert_eq!(plain("🧱 The Wall"), "The Wall");
        assert_eq!(plain(" Private Talk (PI)"), "Private Talk (PI)");
        assert_eq!(plain("音楽"), "音楽");
        assert_eq!(plain("🎵🎵"), "🎵🎵");
    }
}
