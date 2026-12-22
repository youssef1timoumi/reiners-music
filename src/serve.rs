//! `reiners-music --serve`: Reiner's Music with no window, on a server you own, for phones.
//! It answers what the iPhone app asks a computer (search, albums and playlists, songs to
//! keep, lyrics) so the phone can do those with the computer off, and plays nothing itself.
//!
//! Everyone has a key of their own (`add-key`), shown once with a pairing link and its QR
//! code, and taken away with `revoke-key` while the server runs. Keys are kept hashed.
//!
//! It answers private and Tailscale addresses only (see `phone::local`), in plain HTTP:
//! put it on a Tailscale network, never on a public port.
//!
//! ```text
//! reiners-music --serve                     run it (REINERS_LISTEN, default 0.0.0.0:26541)
//! reiners-music --serve add-key <name>      a key for someone, with its link and QR code
//! reiners-music --serve revoke-key <name>   take it away
//! reiners-music --serve list-keys           who has one
//! reiners-music --serve list-accounts       Google accounts signed in, and their devices
//! reiners-music --serve export-session      (on a computer) a sign-in, moved out to stdout
//! reiners-music --serve import-session      (on the server) that sign-in, from stdin
//! ```
//!
//! Signed out, YouTube may stop songs on a server's address with a bot check. A spare
//! Google account's sign-in gets past it: sign in to it in Reiner's Music on a computer,
//! in a profile of its own (`YTM_DATA_DIR`), then move it over with `export-session |
//! import-session`. It's *moved*: the computer forgets it, as two places using one sign-in
//! is what Google signs out as stolen.
//!
//! The data folder is `YTM_DATA_DIR` (in the Docker image, /data), else the usual one.

use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use anyhow::{Context, bail};

use crate::phone::{self, KeyEntry, Keys};

pub const FLAG: &str = "--serve";

/// Most people a server is meant for: a guard against keys handed out by mistake.
const MAX_KEYS: usize = 25;

pub fn main(args: &[String]) -> anyhow::Result<()> {
    let dir = crate::data_dir();
    std::fs::create_dir_all(&dir).with_context(|| format!("making {}", dir.display()))?;
    let keys = dir.join("server-keys.json");
    match args.first().map(String::as_str) {
        None | Some("run") => run(dir, keys),
        Some("add-key") => add_key(&keys, args.get(1).context("add-key needs a name")?),
        Some("revoke-key") => revoke_key(&keys, args.get(1).context("revoke-key needs a name")?),
        Some("list-keys") => {
            list_keys(&keys);
            Ok(())
        }
        Some("list-accounts") => {
            let accounts = crate::accounts::Accounts::open(dir.join("accounts.json"));
            let all = accounts.summary();
            if all.is_empty() {
                println!("No accounts yet.");
            }
            for (email, devices) in all {
                println!("{email}  ({devices} devices)");
            }
            Ok(())
        }
        Some("export-session") => export_session(&dir),
        Some("import-session") => import_session(&dir, std::io::stdin()),
        Some(other) => bail!("unknown: {other} (run, add-key, revoke-key, list-keys, export-session or import-session)"),
    }
}

fn run(dir: PathBuf, keys: PathBuf) -> anyhow::Result<()> {
    env_logger::Builder::from_env(env_logger::Env::default().default_filter_or("warn,reiners_music=info")).init();
    crate::proxy::init(&dir);
    crate::i18n::init(None);
    // The temp folder asked for (deploy/compose.yml's, for yt-dlp) is made if it isn't there.
    if let Some(tmp) = std::env::var_os("TMPDIR") {
        let _ = std::fs::create_dir_all(tmp);
    }
    let addr: SocketAddr = std::env::var("REINERS_LISTEN")
        .ok()
        .filter(|a| !a.trim().is_empty())
        .unwrap_or_else(|| format!("0.0.0.0:{}", phone::PORT))
        .trim()
        .parse()
        .context("REINERS_LISTEN should look like 100.101.102.103:26541")?;
    if phone::read_keys(&keys).is_empty() {
        log::warn!("no keys yet: make one with `reiners-music --serve add-key <name>`");
    }

    // The engine the desktop app uses, with no speakers and no window to tell.
    let (resp_tx, resp_rx) = crossbeam_channel::unbounded();
    let backend = crate::backend::Backend::new(dir, resp_tx, crate::audio::AudioHandle::silent(), Arc::new(|| {}))?;
    // What it reports is for a window: let it go.
    std::thread::Builder::new().name("responses".into()).spawn(move || for _ in resp_rx {})?;

    let mut server = phone::Phone::server(backend, Keys::new(keys), addr);
    server.start();
    log::info!("Reiner's Music server listening on {addr}");
    loop {
        std::thread::park();
    }
}

fn add_key(file: &Path, name: &str) -> anyhow::Result<()> {
    let name = name.trim();
    if name.is_empty() || name.len() > 32 || !name.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_' || c == '.') {
        bail!("a name is 1 to 32 letters, digits, '-', '_' or '.'");
    }
    let mut keys = phone::read_keys(file);
    if keys.iter().any(|k| k.name.eq_ignore_ascii_case(name)) {
        bail!("{name} has a key already: revoke-key it first to make a new one");
    }
    if keys.len() >= MAX_KEYS {
        bail!("already {MAX_KEYS} keys: revoke some first");
    }
    let mut raw = [0u8; 32];
    getrandom::fill(&mut raw).map_err(|e| anyhow::anyhow!("no randomness: {e}"))?;
    let key: String = raw.iter().map(|b| format!("{b:02x}")).collect();
    let made = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_secs());
    keys.push(KeyEntry { name: name.to_owned(), hash: phone::hash_key(&key), made });
    phone::write_keys(file, &keys).with_context(|| format!("writing {}", file.display()))?;

    if let Some(url) = public_url() {
        let link = format!("reinersmusic://pair?url={}&token={key}&server=1", percent(&url));
        println!("Key for {name} (shown only now; anyone with it can use this server):\n\n  {key}\n");
        println!("On {name}'s iPhone, scan this with the Camera, or open the link:\n\n  {link}\n");
        print_qr(&link);
        return Ok(());
    }
    let hosts = match std::env::var("REINERS_PUBLIC_HOST") {
        Ok(h) if !h.trim().is_empty() => h.split(',').map(|h| h.trim().to_owned()).collect(),
        _ => phone::server_hosts(),
    };
    let port = std::env::var("REINERS_LISTEN").ok().and_then(|a| a.trim().parse::<SocketAddr>().ok()).map_or(phone::PORT, |a| a.port());
    let link = phone::server_link(&hosts, port, &key);
    println!("Key for {name} (shown only now; anyone with it can use this server):\n\n  {key}\n");
    println!("On {name}'s iPhone, scan this with the Camera, or open the link:\n\n  {link}\n");
    print_qr(&link);
    if hosts.is_empty() {
        println!("\nNo private or Tailscale address found here: set REINERS_PUBLIC_HOST to the server's Tailscale address.");
    }
    Ok(())
}

/// Prints this profile's sign-in, and forgets it here (without signing it out at Google).
fn export_session(dir: &Path) -> anyhow::Result<()> {
    let session = crate::webmusic::Session::load(dir).context("not signed in, in this profile (YTM_DATA_DIR)")?;
    println!("{}", serde_json::to_string(&session)?);
    crate::webmusic::Session::forget_here(dir);
    eprintln!("Moved out: this profile no longer has the sign-in. Treat what was printed as a password.");
    Ok(())
}

/// Keeps the sign-in `export-session` printed, read from `input`.
fn import_session(dir: &Path, input: impl std::io::Read) -> anyhow::Result<()> {
    let mut text = String::new();
    std::io::Read::read_to_string(&mut std::io::Read::take(input, 64 * 1024), &mut text)?;
    let session: crate::webmusic::Session = serde_json::from_str(text.trim()).context("that isn't what export-session prints")?;
    anyhow::ensure!(session.save(dir), "couldn't save the sign-in in {}", dir.display());
    println!("Signed in. Restart the server for it to count: docker compose restart");
    Ok(())
}

/// `REINERS_PUBLIC_URL`: the server's HTTPS address when it's behind a web server on the
/// internet (`https://example.com/music`), put in pairing links instead of its own addresses.
fn public_url() -> Option<String> {
    let url = std::env::var("REINERS_PUBLIC_URL").ok()?;
    let url = url.trim().trim_end_matches('/');
    url.starts_with("https://").then(|| url.to_owned())
}

/// Everything but letters, digits and `-._~` as %XX, for a value in a link.
fn percent(text: &str) -> String {
    text.bytes().map(|b| if b.is_ascii_alphanumeric() || b"-._~".contains(&b) { (b as char).to_string() } else { format!("%{b:02X}") }).collect()
}

fn revoke_key(file: &Path, name: &str) -> anyhow::Result<()> {
    let mut keys = phone::read_keys(file);
    let before = keys.len();
    keys.retain(|k| !k.name.eq_ignore_ascii_case(name.trim()));
    if keys.len() == before {
        bail!("no key named {name}");
    }
    phone::write_keys(file, &keys).with_context(|| format!("writing {}", file.display()))?;
    println!("{name}'s key no longer works.");
    Ok(())
}

fn list_keys(file: &Path) {
    let keys = phone::read_keys(file);
    if keys.is_empty() {
        println!("No keys yet.");
    }
    for k in keys {
        println!("{}  (made {})", k.name, made_date(k.made));
    }
}

/// YYYY-MM-DD, from Unix seconds.
fn made_date(secs: u64) -> String {
    // Days to civil date (Howard Hinnant's algorithm).
    let z = (secs / 86_400) as i64 + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = yoe + era * 400 + i64::from(m <= 2);
    format!("{y:04}-{m:02}-{d:02}")
}

/// The QR code in the terminal, two rows to a line.
fn print_qr(text: &str) {
    let Ok(qr) = qrcodegen::QrCode::encode_text(text, qrcodegen::QrCodeEcc::Medium) else { return };
    let size = qr.size();
    let dark = |x: i32, y: i32| (0..size).contains(&x) && (0..size).contains(&y) && qr.get_module(x, y);
    for y in (-2..size + 2).step_by(2) {
        let line: String = (-2..size + 2)
            .map(|x| match (dark(x, y), dark(x, y + 1)) {
                // Light on dark terminals: a dark module is a space.
                (true, true) => ' ',
                (true, false) => '▄',
                (false, true) => '▀',
                (false, false) => '█',
            })
            .collect();
        println!("  {line}");
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("reiners-music-serve-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir.join("server-keys.json")
    }

    #[test]
    fn a_key_lets_its_person_in_until_revoked() {
        let file = temp("keys");
        add_key(&file, "brother").unwrap();
        let entries = phone::read_keys(&file);
        assert_eq!(entries.len(), 1);
        assert_eq!(entries[0].name, "brother");
        // Kept hashed: the key itself is nowhere in the file.
        assert_eq!(entries[0].hash.len(), 64);

        let key = "ab".repeat(32);
        let mut with_known = entries.clone();
        with_known.push(KeyEntry { name: "me".into(), hash: phone::hash_key(&key), made: 0 });
        phone::write_keys(&file, &with_known).unwrap();
        let keys = Keys::new(file.clone());
        assert_eq!(keys.who(&key).as_deref(), Some("me"));
        assert_eq!(keys.who(&key.to_uppercase()).as_deref(), Some("me"));
        assert_eq!(keys.who(&"cd".repeat(32)), None);
        assert_eq!(keys.who("short"), None);

        // Taken away while running: it no longer works. (A second later, so the file's
        // time changes even on coarse clocks.)
        std::thread::sleep(std::time::Duration::from_millis(1100));
        revoke_key(&file, "me").unwrap();
        assert_eq!(keys.who(&key), None);
        assert!(revoke_key(&file, "me").is_err());
        let _ = std::fs::remove_dir_all(file.parent().unwrap());
    }

    #[test]
    fn names_and_counts_are_kept_sane() {
        let file = temp("names");
        for bad in ["", "a b", "../x", &"x".repeat(33)] {
            assert!(add_key(&file, bad).is_err(), "{bad:?}");
        }
        add_key(&file, "friend").unwrap();
        assert!(add_key(&file, "Friend").is_err(), "one key a name");
        let _ = std::fs::remove_dir_all(file.parent().unwrap());
    }

    #[test]
    fn a_sign_in_moves_from_one_profile_to_another() {
        let from = temp("from").parent().unwrap().to_path_buf();
        let to = temp("to").parent().unwrap().to_path_buf();
        let s = crate::webmusic::Session::new("SAPISID=x; SID=y".into(), 0, None);
        assert!(s.save(&from));
        let text = serde_json::to_string(&crate::webmusic::Session::load(&from).unwrap()).unwrap();
        crate::webmusic::Session::forget_here(&from);
        assert!(crate::webmusic::Session::load(&from).is_none(), "moved, not copied");
        import_session(&to, text.as_bytes()).unwrap();
        assert_eq!(crate::webmusic::Session::load(&to).unwrap().cache_id(), s.cache_id());
        assert!(import_session(&to, &b"not a session"[..]).is_err());
        crate::webmusic::Session::forget_here(&to);
        let _ = std::fs::remove_dir_all(&from);
        let _ = std::fs::remove_dir_all(&to);
    }

    #[test]
    fn an_internet_address_goes_in_links_encoded() {
        assert_eq!(percent("https://reinersbot.space/music"), "https%3A%2F%2Freinersbot.space%2Fmusic");
    }

    #[test]
    fn dates_read_as_dates() {
        assert_eq!(made_date(0), "1970-01-01");
        assert_eq!(made_date(1_797_465_600), "2026-12-17");
    }

    #[test]
    fn the_link_says_it_is_a_server() {
        let link = phone::server_link(&["100.64.1.2".into()], 26541, &"ab".repeat(32));
        assert!(link.starts_with("reinersmusic://pair?host=100.64.1.2&port=26541&token="), "{link}");
        assert!(link.ends_with("&server=1"), "{link}");
    }
}
