//! Moving in from ytm-rs, the app Reiner's Music is based on: the first time Reiner's
//! Music starts in its default data folder, and there's none yet, it copies over the
//! settings, the downloads' index, the lyrics picked, transfers and the phone link from
//! ytm-rs's, so nothing is set up twice. ytm-rs keeps its own: both can stay installed.
//! Caches it fetches again on its own (updates, cover thumbnails, web views, the JS
//! runtime) and logs stay behind. Sign-ins come over through the vault (see
//! `vault::OLD_SERVICE`).

use std::path::Path;

/// ytm-rs's folder name, under the system's data folder.
pub const OLD_NAME: &str = "ytm-rs";

/// Left behind: fetched again when wanted, or ytm-rs's own.
const SKIP: &[&str] = &["updates", "thumbs", "ejs", "webview-lyrics", "webview-spotify", "cache", "ytm-rs.log", "ytm-rs.prev.log"];

/// Copy ytm-rs's data into `new` when `new` doesn't exist yet and ytm-rs's does.
/// Returns whether it did.
pub fn import(old: &Path, new: &Path) -> bool {
    if new.exists() || !old.is_dir() {
        return false;
    }
    match copy_dir(old, new) {
        Ok(()) => {
            log::info!("moved in from {}", old.display());
            true
        }
        Err(e) => {
            log::warn!("couldn't copy the settings from {}: {e:#}", old.display());
            // A half copy is worse than none: start clean.
            let _ = std::fs::remove_dir_all(new);
            false
        }
    }
}

fn copy_dir(from: &Path, to: &Path) -> std::io::Result<()> {
    std::fs::create_dir_all(to)?;
    for entry in std::fs::read_dir(from)? {
        let entry = entry?;
        let name = entry.file_name();
        if SKIP.iter().any(|s| name == *s) {
            continue;
        }
        let kind = entry.file_type()?;
        let target = to.join(&name);
        if kind.is_dir() {
            copy_dir(&entry.path(), &target)?;
        } else if kind.is_file() {
            std::fs::copy(entry.path(), &target)?;
        }
        // Links are left: nothing of the app's is one.
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp(name: &str) -> std::path::PathBuf {
        let dir = std::env::temp_dir().join(format!("reiners-music-carry-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        dir
    }

    #[test]
    fn settings_come_over_and_caches_stay() {
        let (old, new) = (temp("old"), temp("new"));
        std::fs::create_dir_all(old.join("lyrics")).unwrap();
        std::fs::create_dir_all(old.join("thumbs")).unwrap();
        std::fs::write(old.join("app.ron"), "settings").unwrap();
        std::fs::write(old.join("lyrics/a.json"), "{}").unwrap();
        std::fs::write(old.join("thumbs/x.jpg"), "big").unwrap();
        std::fs::write(old.join("ytm-rs.log"), "log").unwrap();
        assert!(import(&old, &new));
        assert_eq!(std::fs::read_to_string(new.join("app.ron")).unwrap(), "settings");
        assert!(new.join("lyrics/a.json").exists());
        assert!(!new.join("thumbs").exists());
        assert!(!new.join("ytm-rs.log").exists());
        // Only ever once: an existing folder is never touched.
        std::fs::write(old.join("app.ron"), "changed").unwrap();
        assert!(!import(&old, &new));
        assert_eq!(std::fs::read_to_string(new.join("app.ron")).unwrap(), "settings");
        let _ = std::fs::remove_dir_all(&old);
        let _ = std::fs::remove_dir_all(&new);
    }

    #[test]
    fn nothing_to_bring_is_nothing_done() {
        let (old, new) = (temp("none-old"), temp("none-new"));
        assert!(!import(&old, &new));
        assert!(!new.exists());
    }
}
