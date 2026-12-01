//! One-time copy of settings from the product's previous name.
//!
//! The first run that finds no config directory copies the old one. The
//! original is left untouched. Only settings move: sockets, logs, saved
//! sessions and installed plugins stay behind.

use std::ffi::OsStr;
use std::fs;
use std::io;
use std::path::Path;

use crate::fork_identity::{APP_DIR_NAME, LEGACY_APP_DIR_NAME};

/// Name the in-app toast settings carried before the rename.
const LEGACY_TOAST_NAME: &str = "herdr";

/// Entries that are runtime state, or that point back into the old directory.
const SKIPPED_ENTRIES: &[&str] = &[
    "plugins",
    "plugins.json",
    "session-history.json",
    "session-snapshots",
    "session.json",
    "sessions",
];

/// Must run at the start of `main`, before anything creates the config
/// directory. A failure is reported and never blocks startup.
pub(crate) fn migrate_legacy_settings() {
    let config_dir = crate::config::config_dir();
    let state_dir = crate::config::state_dir();
    let legacy_name = if cfg!(debug_assertions) {
        format!("{LEGACY_APP_DIR_NAME}-dev")
    } else {
        LEGACY_APP_DIR_NAME.to_string()
    };
    let legacy_config = config_dir.with_file_name(&legacy_name);
    let legacy_state = state_dir.with_file_name(&legacy_name);
    match migrate(&legacy_config, &config_dir, &legacy_state, &state_dir) {
        Ok(false) => {}
        Ok(true) => eprintln!(
            "copied settings from {} to {}",
            legacy_config.display(),
            config_dir.display()
        ),
        Err(err) => eprintln!(
            "warning: could not copy settings from {}: {err}",
            legacy_config.display()
        ),
    }
}

/// Returns whether settings were copied. The config directory appears
/// atomically, so a concurrent start either sees all of it or wins the rename.
fn migrate(
    legacy_config: &Path,
    config_dir: &Path,
    legacy_state: &Path,
    state_dir: &Path,
) -> io::Result<bool> {
    if config_dir.symlink_metadata().is_ok() || !legacy_config.is_dir() {
        return Ok(false);
    }
    let staging = config_dir.with_file_name(format!(
        ".{}-migration-{}",
        APP_DIR_NAME,
        std::process::id()
    ));
    let published =
        copy_settings(legacy_config, &staging).and_then(|()| fs::rename(&staging, config_dir));
    if let Err(err) = published {
        let _ = fs::remove_dir_all(&staging);
        // Another process finished the same migration first.
        return if config_dir.is_dir() {
            Ok(false)
        } else {
            Err(err)
        };
    }
    if legacy_state.is_dir() {
        copy_settings(legacy_state, state_dir)?;
    }
    Ok(true)
}

/// Copies a directory tree without replacing anything that already exists.
fn copy_settings(source: &Path, target: &Path) -> io::Result<()> {
    fs::create_dir_all(target)?;
    fs::set_permissions(target, fs::metadata(source)?.permissions())?;
    for entry in fs::read_dir(source)? {
        let entry = entry?;
        let name = entry.file_name();
        if name.to_str().is_some_and(is_runtime_entry) {
            continue;
        }
        let from = entry.path();
        let to = target.join(&name);
        let kind = entry.file_type()?;
        if kind.is_dir() {
            copy_settings(&from, &to)?;
        } else if to.symlink_metadata().is_ok() {
            continue;
        } else if let Some(renamed) = renamed_config(&name, &from) {
            fs::write(&to, renamed)?;
            fs::set_permissions(&to, fs::metadata(&from)?.permissions())?;
        } else if kind.is_symlink() {
            copy_symlink(&from, &to)?;
        } else if kind.is_file() {
            fs::copy(&from, &to)?;
        }
    }
    Ok(())
}

fn is_runtime_entry(name: &str) -> bool {
    SKIPPED_ENTRIES.contains(&name) || name.contains(".sock") || name.contains(".log")
}

/// The main config file with its old setting names replaced, or `None` when
/// the file needs no change and can be copied as it is.
fn renamed_config(name: &OsStr, path: &Path) -> Option<String> {
    if name != "config.toml" {
        return None;
    }
    let content = fs::read_to_string(path).ok()?;
    rename_toast_settings(&content)
}

fn rename_toast_settings(content: &str) -> Option<String> {
    let mut document = content.parse::<toml_edit::DocumentMut>().ok()?;
    let toast = document
        .get_mut("ui")?
        .as_table_like_mut()?
        .get_mut("toast")?
        .as_table_like_mut()?;
    let mut changed = false;
    if toast.get("delivery").and_then(toml_edit::Item::as_str) == Some(LEGACY_TOAST_NAME) {
        toast.insert("delivery", toml_edit::value(APP_DIR_NAME));
        changed = true;
    }
    if let Some(settings) = toast.remove(LEGACY_TOAST_NAME) {
        toast.insert(APP_DIR_NAME, settings);
        changed = true;
    }
    changed.then(|| document.to_string())
}

/// Keeps a link into a dotfiles repository a link. The new directory is a
/// sibling of the old one, so relative targets still resolve.
#[cfg(unix)]
fn copy_symlink(from: &Path, to: &Path) -> io::Result<()> {
    std::os::unix::fs::symlink(fs::read_link(from)?, to)
}

#[cfg(not(unix))]
fn copy_symlink(from: &Path, to: &Path) -> io::Result<()> {
    fs::copy(from, to).map(|_| ())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;

    struct Root(PathBuf);

    impl Root {
        fn new(name: &str) -> Self {
            let path = std::env::temp_dir().join(format!(
                "orchestrator-legacy-migration-{name}-{}",
                std::process::id()
            ));
            let _ = fs::remove_dir_all(&path);
            fs::create_dir_all(path.join("config/old")).unwrap();
            fs::create_dir_all(path.join("state")).unwrap();
            Self(path)
        }

        fn write(&self, path: &str, contents: &str) {
            let path = self.0.join(path);
            fs::create_dir_all(path.parent().unwrap()).unwrap();
            fs::write(path, contents).unwrap();
        }

        fn migrate(&self) -> bool {
            migrate(
                &self.0.join("config/old"),
                &self.0.join("config/new"),
                &self.0.join("state/old"),
                &self.0.join("state/new"),
            )
            .unwrap()
        }
    }

    impl Drop for Root {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn copies_settings_and_leaves_runtime_files_and_the_original() {
        let root = Root::new("copy");
        root.write("config/old/config.toml", "onboarding = false\n");
        root.write("config/old/agent-detection/pi.toml", "x = 1\n");
        for runtime in [
            "old.sock",
            "old.sock.agent",
            "old-server.log",
            "old-server.log.1",
            "session.json",
            "session-snapshots/one.json",
            "sessions/work/session.json",
            "plugins/github/x/plugin.toml",
            "plugins.json",
        ] {
            root.write(&format!("config/old/{runtime}"), "runtime");
        }
        root.write("state/old/client-shell/local.json", "{}");

        assert!(root.migrate());

        let new = root.0.join("config/new");
        assert_eq!(
            fs::read_to_string(new.join("config.toml")).unwrap(),
            "onboarding = false\n"
        );
        assert!(new.join("agent-detection/pi.toml").exists());
        let mut names: Vec<_> = fs::read_dir(&new)
            .unwrap()
            .map(|entry| entry.unwrap().file_name().into_string().unwrap())
            .collect();
        names.sort();
        assert_eq!(names, ["agent-detection", "config.toml"]);
        assert!(root.0.join("state/new/client-shell/local.json").exists());
        assert!(root.0.join("config/old/old.sock").exists());
        assert!(root.0.join("config/old/session.json").exists());
        assert!(!root.migrate(), "a second run must not copy again");
    }

    #[test]
    fn an_existing_config_dir_is_never_touched() {
        let root = Root::new("existing");
        root.write("config/old/config.toml", "old");
        root.write("config/new/config.toml", "mine");

        assert!(!root.migrate());
        assert_eq!(
            fs::read_to_string(root.0.join("config/new/config.toml")).unwrap(),
            "mine"
        );
    }

    #[test]
    fn existing_state_files_win_over_migrated_ones() {
        let root = Root::new("state");
        root.write("config/old/config.toml", "old");
        root.write("state/old/client-shell/local.json", "old");
        root.write("state/new/client-shell/local.json", "mine");

        assert!(root.migrate());
        assert_eq!(
            fs::read_to_string(root.0.join("state/new/client-shell/local.json")).unwrap(),
            "mine"
        );
    }

    #[test]
    fn nothing_happens_without_an_old_config_dir() {
        let root = Root::new("absent");
        fs::remove_dir_all(root.0.join("config/old")).unwrap();

        assert!(!root.migrate());
        assert!(!root.0.join("config/new").exists());
    }

    #[test]
    fn old_toast_settings_are_renamed_so_the_new_config_accepts_them() {
        let root = Root::new("toast");
        root.write(
            "config/old/config.toml",
            "# mine\n[ui.toast]\ndelivery = \"herdr\"\n\n[ui.toast.herdr]\nposition = \"top-left\"\n",
        );

        assert!(root.migrate());

        let migrated = fs::read_to_string(root.0.join("config/new/config.toml")).unwrap();
        assert!(migrated.starts_with("# mine\n"), "{migrated}");
        let config: crate::config::Config = toml::from_str(&migrated).unwrap();
        assert_eq!(
            config.ui.toast.delivery,
            crate::config::ToastDelivery::Orchestrator
        );
        assert_eq!(
            config.ui.toast.orchestrator.position,
            crate::config::ToastOrchestratorPosition::TopLeft
        );
    }

    #[test]
    fn unrelated_config_text_is_not_rewritten() {
        for content in [
            "onboarding = false\n",
            "[ui.toast]\ndelivery = \"system\"\n",
            "[ui\n",
        ] {
            assert_eq!(rename_toast_settings(content), None);
        }
    }

    #[cfg(unix)]
    #[test]
    fn config_permissions_and_dotfile_links_survive() {
        use std::os::unix::fs::PermissionsExt;

        let root = Root::new("modes");
        root.write("dotfiles/config.toml", "linked");
        std::os::unix::fs::symlink(
            "../../dotfiles/config.toml",
            root.0.join("config/old/config.toml"),
        )
        .unwrap();
        fs::set_permissions(root.0.join("config/old"), fs::Permissions::from_mode(0o700)).unwrap();

        assert!(root.migrate());

        let new = root.0.join("config/new");
        assert_eq!(
            fs::metadata(&new).unwrap().permissions().mode() & 0o777,
            0o700
        );
        assert!(new.join("config.toml").is_symlink());
        assert_eq!(
            fs::read_to_string(new.join("config.toml")).unwrap(),
            "linked"
        );
    }
}
