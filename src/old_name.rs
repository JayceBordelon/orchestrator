//! The product's previous name, for programs from before the rename.
//!
//! Remove after the first month: nothing here is for anything but the time in
//! which a runtime, a hook, a script or a shell from before may still be in use.

use std::io;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};

use portable_pty::CommandBuilder;

/// Prefix of the runtime variables now and before.
const ENV_PREFIX: &str = "ORCHESTRATOR_RT";
const OLD_ENV_PREFIX: &str = "BUILD_RT";

/// The command.
pub(crate) const COMMAND_NAME: &str = "build";

/// Labels of the jobs that start a server.
#[cfg(target_os = "macos")]
pub(crate) const LAUNCHD_LABEL_PREFIX: &str = "dev.build.server.";

/// Help in the name it was called by, so `build` stays the same command.
pub(crate) fn as_called(help: &str) -> std::borrow::Cow<'_, str> {
    static CALLED: std::sync::OnceLock<Option<std::ffi::OsString>> = std::sync::OnceLock::new();
    let called = CALLED.get_or_init(|| std::env::args_os().next());
    as_called_by(help, called.as_deref().map(Path::new))
}

fn as_called_by<'a>(help: &'a str, program: Option<&Path>) -> std::borrow::Cow<'a, str> {
    let name = program.and_then(Path::file_stem);
    if name.is_some_and(|name| name == COMMAND_NAME) {
        help.replace("orchestrator ", "build ").into()
    } else {
        help.into()
    }
}

/// The tasks that the scripts of before kept, for the first start that has its own.
/// Only the release of the default session, so no experiment takes them.
pub(crate) fn tasks_to_import() -> Option<PathBuf> {
    if cfg!(debug_assertions) || crate::session::active_name().is_some() {
        return None;
    }
    let state = crate::config::state_dir().parent()?.to_owned();
    ["orchestrator-work", "build-work"]
        .iter()
        .map(|name| state.join(name).join("tasks"))
        .find(|dir| dir.is_dir())
}

/// Where handoffs are kept, as a shell from before may set it.
pub(crate) const HANDOFF_DIR_ENV_VAR: &str = "BUILD_HANDOFF_DIR";

/// The handoffs of before, as long as there is no folder of today beside them.
pub(crate) fn unmoved_handoffs(dir: &Path) -> Option<PathBuf> {
    let state = dir.parent()?;
    if dir.exists() || state.file_name()? != "orchestrator" {
        return None;
    }
    let old = state.with_file_name("build").join(dir.file_name()?);
    old.is_dir().then_some(old)
}

/// Marks an installed skill that a binary from before wrote, see `handoff`.
pub(crate) const SKILL_MARKER: &str =
    "<!-- managed by the build binary: refreshed on launch, delete this line to keep your own edits -->";

/// The old name of a runtime variable. `None` when it is not one.
pub(crate) fn old_env_name(name: &str) -> Option<String> {
    let rest = name.strip_prefix(ENV_PREFIX)?;
    (rest.is_empty() || rest.starts_with('_')).then(|| format!("{OLD_ENV_PREFIX}{rest}"))
}

fn new_env_name(old: &str) -> Option<String> {
    let rest = old.strip_prefix(OLD_ENV_PREFIX)?;
    (rest.is_empty() || rest.starts_with('_')).then(|| format!("{ENV_PREFIX}{rest}"))
}

/// Takes the variables of an old pane or script under their new names. The old
/// ones go, so what a child must not see stays removed under either name. Must
/// run at the start of `main`, before any thread spawns.
pub(crate) fn adopt_env() {
    let old: Vec<_> = std::env::vars_os()
        .filter_map(|(name, value)| {
            let name = name.into_string().ok()?;
            Some((new_env_name(&name)?, name, value))
        })
        .collect();
    for (new, old, value) in old {
        // A pane of a current runtime sets both. The new one is its own.
        if std::env::var_os(&new).is_none() {
            std::env::set_var(&new, value);
        }
        std::env::remove_var(old);
    }
}

/// Who reported something. Hooks and saved sessions from before the rename say
/// `build:claude`, from here on that is `orchestrator:claude`.
fn new_source_tag(tag: String) -> String {
    match tag.strip_prefix("build:") {
        Some(agent) => format!("orchestrator:{agent}"),
        None => tag,
    }
}

pub(crate) fn source_tag<'de, D: serde::Deserializer<'de>>(input: D) -> Result<String, D::Error> {
    serde::Deserialize::deserialize(input).map(new_source_tag)
}

pub(crate) fn optional_source_tag<'de, D: serde::Deserializer<'de>>(
    input: D,
) -> Result<Option<String>, D::Error> {
    let tag: Option<String> = serde::Deserialize::deserialize(input)?;
    Ok(tag.map(new_source_tag))
}

/// What our integrations were called, and are called, in the configs of agents
/// and as files beside them.
const INTEGRATION_NAMES: &[(&str, &str)] = &[
    ("build-agent-state", "orchestrator-agent-state"),
    ("build-agent-session", "orchestrator-agent-session"),
    ("build-tui-session", "orchestrator-tui-session"),
    ("./build-opencode", "./orchestrator-opencode"),
    ("# >>> build kimi", "# >>> orchestrator kimi"),
    ("# <<< build kimi", "# <<< orchestrator kimi"),
];

/// A config of an agent under today's names, or nothing if it is that already.
pub(crate) fn integration_names(config: &str) -> Option<String> {
    let mut renamed = config.to_string();
    for (old, new) in INTEGRATION_NAMES {
        renamed = renamed.replace(old, new);
    }
    (renamed != config).then_some(renamed)
}

/// The same file or folder as it was called before.
pub(crate) fn old_integration_path(path: &Path) -> Option<PathBuf> {
    let rest = path.file_name()?.to_str()?.strip_prefix("orchestrator")?;
    Some(path.with_file_name(format!("build{rest}")))
}

/// The file of before that stands where `path` would, also in a renamed folder.
pub(crate) fn old_integration_file(path: &Path) -> Option<PathBuf> {
    let beside = old_integration_path(path);
    let inside = path
        .parent()
        .and_then(old_integration_path)
        .zip(path.file_name())
        .map(|(folder, name)| folder.join(name));
    beside.into_iter().chain(inside).find(|old| {
        std::fs::read_to_string(old).is_ok_and(|text| text.contains("_RT_INTEGRATION_ID="))
    })
}

/// Removes our own file or folder of before, and nothing that only has its name.
pub(crate) fn remove_old_integration(path: &Path) -> io::Result<bool> {
    let Some(old) = old_integration_path(path) else {
        return Ok(false);
    };
    let is_ours = |file: &Path| {
        std::fs::read_to_string(file).is_ok_and(|text| {
            text.contains("_RT_INTEGRATION_ID=") || text.contains("build-agent-state")
        })
    };
    if old.is_dir() {
        let mut entries = std::fs::read_dir(&old)?.flatten();
        if !entries.any(|entry| is_ours(&entry.path())) {
            return Ok(false);
        }
        std::fs::remove_dir_all(&old)?;
        return Ok(true);
    }
    if !is_ours(&old) {
        return Ok(false);
    }
    std::fs::remove_file(&old)?;
    Ok(true)
}

/// The manifest in a plugin's folder. One from before the rename is read under its
/// own name, as long as there is none of today's.
pub(crate) fn plugin_manifest(folder: &Path) -> PathBuf {
    let new = folder.join("orchestrator-plugin.toml");
    let old = folder.join("build-plugin.toml");
    if !new.exists() && old.is_file() {
        return old;
    }
    new
}

/// Gives the program of a pane the variables under both names, so hooks and
/// agents from before the rename still find their runtime.
pub(crate) fn mirror_pane_env(command: &mut CommandBuilder) {
    let both: Vec<_> = command
        .iter_extra_env_as_str()
        .filter_map(|(name, value)| Some((old_env_name(name)?, value.to_owned())))
        .collect();
    for (name, value) in both {
        command.env(name, value);
    }
}

/// The same for the variables of a plugin or a custom command.
pub(crate) fn mirror_env_pairs(pairs: &mut Vec<(String, String)>) {
    let both: Vec<_> = pairs
        .iter()
        .filter_map(|(name, value)| Some((old_env_name(name)?, value.clone())))
        .collect();
    pairs.extend(both);
}

/// The old directory name beside `new`, a directory of today.
fn old_dir_name() -> &'static str {
    if cfg!(debug_assertions) {
        "build-dev"
    } else {
        "build"
    }
}

/// Set once at the start of `main`, when everything still lives under the old
/// name: a runtime from before is up there, or nothing was moved yet.
static OLD_PLACE_IN_USE: AtomicBool = AtomicBool::new(false);

pub(crate) fn old_place_in_use() -> bool {
    OLD_PLACE_IN_USE.load(Ordering::Relaxed)
}

/// The directory and socket names in use.
pub(crate) fn dir_name(new: &'static str) -> &'static str {
    if old_place_in_use() {
        old_dir_name()
    } else {
        new
    }
}

/// What the socket names in use begin with.
pub(crate) fn socket_stem() -> &'static str {
    if old_place_in_use() {
        OLD_SOCKET_STEM
    } else {
        "orchestrator"
    }
}

/// Where a runtime of the old name may be beside the place in use, and what
/// its sockets begin with.
pub(crate) fn other_place(config_dir: &Path) -> Option<(PathBuf, &'static str)> {
    let old = config_dir.with_file_name(old_dir_name());
    let is_dir = old.symlink_metadata().is_ok_and(|meta| meta.is_dir());
    (!old_place_in_use() && is_dir).then_some((old, OLD_SOCKET_STEM))
}

const OLD_SOCKET_STEM: &str = "build";

pub(crate) fn api_socket_name() -> &'static str {
    if old_place_in_use() {
        OLD_API_SOCKET
    } else {
        "orchestrator.sock"
    }
}

pub(crate) fn client_socket_name() -> &'static str {
    if old_place_in_use() {
        OLD_CLIENT_SOCKET
    } else {
        "orchestrator-client.sock"
    }
}

const OLD_API_SOCKET: &str = "build.sock";
const OLD_CLIENT_SOCKET: &str = "build-client.sock";
/// What an old place is called after its content moved.
const MOVED_SUFFIX: &str = ".before-orchestrator";

/// Decides where this process finds its runtime. Must run in `main` before
/// anything reads a path. `starts_server` is whether this process becomes a
/// runtime, which alone may move the old place.
pub(crate) fn settle(starts_server: bool, handoff_socket: Option<&Path>) {
    let new = crate::config::config_dir();
    let old = new.with_file_name(old_dir_name());
    // A runtime that hands its panes over keeps its place until it ends.
    let takes_over = handoff_socket.is_some_and(|socket| socket.starts_with(&old));
    if takes_over || old_runtime_is_up(&old) {
        OLD_PLACE_IN_USE.store(true, Ordering::Relaxed);
        return;
    }
    let state = crate::config::state_dir();
    let old_state = state.with_file_name(old_dir_name());
    if !is_unmoved(&old, &new) {
        return;
    }
    if !starts_server {
        // Only looks. The first runtime of the new name moves it.
        OLD_PLACE_IN_USE.store(true, Ordering::Relaxed);
        return;
    }
    for (from, to) in [(&old, &new), (&old_state, &state)] {
        if !is_unmoved(from, to) {
            continue;
        }
        if let Err(err) = move_place(from, to) {
            eprintln!(
                "warning: could not move {} to {}, staying there: {err}",
                from.display(),
                to.display()
            );
            OLD_PLACE_IN_USE.store(true, Ordering::Relaxed);
            return;
        }
    }
}

fn is_unmoved(old: &Path, new: &Path) -> bool {
    let is_own_dir = |path: &Path| path.symlink_metadata().is_ok_and(|meta| meta.is_dir());
    is_own_dir(old) && !new.exists()
}

/// Whether anything answers on a socket of the old place, the named sessions'
/// ones included.
fn old_runtime_is_up(old: &Path) -> bool {
    if !old.symlink_metadata().is_ok_and(|meta| meta.is_dir()) {
        return false;
    }
    let mut sockets = vec![old.join(OLD_API_SOCKET)];
    if let Ok(sessions) = std::fs::read_dir(old.join("sessions")) {
        sockets.extend(
            sessions
                .flatten()
                .map(|session| session.path().join(OLD_API_SOCKET)),
        );
    }
    sockets
        .iter()
        .any(|socket| socket.exists() && crate::ipc::connect_local_stream(socket).is_ok())
}

/// Copies, compares, and only then puts the copy in place. The original stays
/// under another name, and the old path leads to the new one.
fn move_place(old: &Path, new: &Path) -> io::Result<()> {
    let copy = new.with_file_name(format!(
        "{}.moving",
        new.file_name().unwrap_or_default().to_string_lossy()
    ));
    let _ = std::fs::remove_dir_all(&copy);
    let copied = copy_tree(old, &copy).and_then(|()| compare_trees(old, &copy));
    if let Err(err) = copied {
        let _ = std::fs::remove_dir_all(&copy);
        return Err(err);
    }
    let kept = moved_original(old);
    if kept.exists() {
        let _ = std::fs::remove_dir_all(&copy);
        return Err(io::Error::new(
            io::ErrorKind::AlreadyExists,
            format!("{} is already there", kept.display()),
        ));
    }
    std::fs::rename(old, &kept)?;
    if let Err(err) = std::fs::rename(&copy, new) {
        std::fs::rename(&kept, old)?;
        return Err(err);
    }
    #[cfg(unix)]
    std::os::unix::fs::symlink(new, old)?;
    Ok(())
}

fn moved_original(old: &Path) -> PathBuf {
    old.with_file_name(format!(
        "{}{MOVED_SUFFIX}",
        old.file_name().unwrap_or_default().to_string_lossy()
    ))
}

fn copy_tree(from: &Path, to: &Path) -> io::Result<()> {
    std::fs::create_dir_all(to)?;
    std::fs::set_permissions(to, from.metadata()?.permissions())?;
    for entry in std::fs::read_dir(from)? {
        let entry = entry?;
        let (source, target) = (entry.path(), to.join(entry.file_name()));
        let kind = entry.file_type()?;
        if kind.is_dir() {
            copy_tree(&source, &target)?;
        } else if kind.is_symlink() {
            #[cfg(unix)]
            std::os::unix::fs::symlink(std::fs::read_link(&source)?, &target)?;
        } else if kind.is_file() {
            std::fs::copy(&source, &target)?;
        }
        // A socket has no content, and no one listens on it.
    }
    Ok(())
}

fn compare_trees(from: &Path, to: &Path) -> io::Result<()> {
    for entry in std::fs::read_dir(from)? {
        let entry = entry?;
        let (source, target) = (entry.path(), to.join(entry.file_name()));
        let kind = entry.file_type()?;
        let same = if kind.is_dir() {
            compare_trees(&source, &target)?;
            true
        } else if kind.is_file() {
            std::fs::read(&source)? == std::fs::read(&target)?
        } else {
            true
        };
        if !same {
            return Err(io::Error::other(format!("{} differs", source.display())));
        }
    }
    Ok(())
}

/// Lets a command from before the rename find a runtime of today, beside the
/// socket it really listens on.
#[cfg(unix)]
pub(crate) fn link_old_sockets(api: &Path, client: &Path) {
    if old_place_in_use() {
        return;
    }
    for (socket, name) in [(api, OLD_API_SOCKET), (client, OLD_CLIENT_SOCKET)] {
        // Only beside the name of today, so a path a user chose stays alone.
        let ours = socket
            .file_name()
            .is_some_and(|file| file == "orchestrator.sock" || file == "orchestrator-client.sock");
        let link = socket.with_file_name(name);
        if !ours || link.symlink_metadata().is_ok_and(|meta| !meta.is_symlink()) {
            continue;
        }
        let _ = std::fs::remove_file(&link);
        if let Err(err) = std::os::unix::fs::symlink(socket.file_name().unwrap_or_default(), &link)
        {
            tracing::warn!(%err, link = %link.display(), "old socket name not linked");
        }
    }
}

/// A log filter that names the old crate, for the one of today.
pub(crate) fn log_filter(filter: &str) -> String {
    filter.replace("build_cli", "orchestrator")
}

/// Whether a line of an installed hook is the marker `name`, under either name.
pub(crate) fn marker_value<'a>(line: &'a str, name: &str) -> Option<&'a str> {
    [ENV_PREFIX, OLD_ENV_PREFIX]
        .iter()
        .find_map(|prefix| line.strip_prefix(&format!("{prefix}_{name}=")))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_plugin_of_before_is_found_and_todays_manifest_wins() {
        let folder = std::env::temp_dir().join(format!("old-plugin-{}", std::process::id()));
        std::fs::create_dir_all(&folder).unwrap();
        let (new, old) = (
            folder.join("orchestrator-plugin.toml"),
            folder.join("build-plugin.toml"),
        );
        assert_eq!(
            plugin_manifest(&folder),
            new,
            "what is missing has today's name"
        );
        std::fs::write(&old, "").unwrap();
        assert_eq!(plugin_manifest(&folder), old);
        std::fs::write(&new, "").unwrap();
        assert_eq!(plugin_manifest(&folder), new);
        std::fs::remove_dir_all(&folder).unwrap();
    }

    /// A hook of before, a session file of before, and one of today.
    #[test]
    fn tags_of_before_are_read_as_those_of_today() {
        for (tag, now) in [
            ("build:claude", "orchestrator:claude"),
            ("orchestrator:claude", "orchestrator:claude"),
            ("custom:pi-metadata", "custom:pi-metadata"),
            ("builder:x", "builder:x"),
        ] {
            let report: crate::api::schema::PaneReportAgentSessionParams =
                serde_json::from_value(serde_json::json!({
                    "pane_id": "w1:p1", "source": tag, "agent": "claude",
                }))
                .unwrap();
            assert_eq!(report.source, now);
            let metadata: crate::api::schema::PaneReportMetadataParams =
                serde_json::from_value(serde_json::json!({
                    "pane_id": "w1:p1", "source": "x", "applies_to_source": tag,
                }))
                .unwrap();
            assert_eq!(metadata.applies_to_source.as_deref(), Some(now));
        }
        // What is left out stays left out.
        let none: crate::api::schema::PaneClearAgentAuthorityParams =
            serde_json::from_str(r#"{"pane_id":"w1:p1"}"#).unwrap();
        assert_eq!(none.source, None);
    }

    #[test]
    fn names_pair_up_and_other_names_do_not() {
        assert_eq!(
            old_env_name("ORCHESTRATOR_RT_PANE_ID").as_deref(),
            Some("BUILD_RT_PANE_ID")
        );
        assert_eq!(
            new_env_name("BUILD_RT_ENV").as_deref(),
            Some("ORCHESTRATOR_RT_ENV")
        );
        // Names that build tools own.
        for other in ["BUILD_ID", "BUILD_RTX", "BUILD", "PATH", "CARGO_BUILD_RT"] {
            assert_eq!(new_env_name(other), None, "{other}");
        }
    }

    #[test]
    fn a_pane_gets_both_names() {
        let mut command = CommandBuilder::new("sh");
        command.env("ORCHESTRATOR_RT_PANE_ID", "w1:p2");
        command.env("OTHER", "x");
        mirror_pane_env(&mut command);
        assert_eq!(command.get_env("BUILD_RT_PANE_ID").unwrap(), "w1:p2");
        assert_eq!(command.get_env("ORCHESTRATOR_RT_PANE_ID").unwrap(), "w1:p2");
    }

    #[test]
    fn plugin_pairs_get_both_names() {
        let mut pairs = vec![("ORCHESTRATOR_RT_TAB_ID".to_owned(), "t".to_owned())];
        mirror_env_pairs(&mut pairs);
        assert_eq!(pairs[1], ("BUILD_RT_TAB_ID".to_owned(), "t".to_owned()));
    }

    #[cfg(unix)]
    fn place(name: &str) -> PathBuf {
        let root = std::env::temp_dir().join(format!("old-name-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(root.join("build/sessions/work")).unwrap();
        std::fs::write(root.join("build/config.toml"), "theme = 1").unwrap();
        std::fs::write(root.join("build/sessions/work/session.json"), "{}").unwrap();
        root
    }

    #[cfg(unix)]
    #[test]
    fn moving_copies_everything_and_the_old_path_leads_there() {
        let root = place("move");
        let (old, new) = (root.join("build"), root.join("orchestrator"));
        assert!(is_unmoved(&old, &new));
        move_place(&old, &new).unwrap();
        assert!(!is_unmoved(&old, &new));
        for dir in [&old, &new, &root.join("build.before-orchestrator")] {
            assert_eq!(
                std::fs::read_to_string(dir.join("config.toml")).unwrap(),
                "theme = 1"
            );
            assert!(dir.join("sessions/work/session.json").exists());
        }
        assert_eq!(std::fs::read_link(&old).unwrap(), new);
        std::fs::remove_dir_all(root).unwrap();
    }

    #[cfg(unix)]
    #[test]
    fn a_move_that_can_not_finish_changes_nothing() {
        let root = place("stay");
        let (old, new) = (root.join("build"), root.join("orchestrator"));
        std::fs::create_dir(root.join("build.before-orchestrator")).unwrap();
        assert!(move_place(&old, &new).is_err());
        assert!(old.join("config.toml").exists());
        assert!(!new.exists() && !root.join("orchestrator.moving").exists());
        std::fs::remove_dir_all(root).unwrap();
    }

    #[cfg(unix)]
    #[test]
    fn a_runtime_of_the_old_name_is_found_by_its_socket() {
        let root = place("up");
        let old = root.join("build");
        assert!(!old_runtime_is_up(&old));
        let listener =
            std::os::unix::net::UnixListener::bind(old.join("sessions/work/build.sock")).unwrap();
        assert!(old_runtime_is_up(&old));
        drop(listener);
        assert!(!old_runtime_is_up(&old), "a socket no one listens on");
        std::fs::remove_dir_all(root).unwrap();
    }

    #[cfg(unix)]
    #[test]
    fn old_socket_names_lead_to_the_new_ones() {
        let root = place("link");
        let dir = root.join("build");
        let (api, client) = (
            dir.join("orchestrator.sock"),
            dir.join("orchestrator-client.sock"),
        );
        link_old_sockets(&api, &client);
        link_old_sockets(&api, &client);
        assert_eq!(
            std::fs::read_link(dir.join("build.sock")).unwrap(),
            Path::new("orchestrator.sock")
        );
        link_old_sockets(&dir.join("mine.sock"), &dir.join("mine-client.sock"));
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn a_log_filter_of_the_old_crate_still_works() {
        assert_eq!(
            log_filter("build_cli=debug,info"),
            "orchestrator=debug,info"
        );
    }

    #[test]
    fn help_is_in_the_name_it_was_called_by() {
        let help = "Usage: orchestrator agent list\nConfig: ~/.config/orchestrator/config.toml";
        for (program, shown) in [
            (Some("/opt/bin/build"), "Usage: build agent list"),
            (Some("orchestrator"), "Usage: orchestrator agent list"),
            (None, "Usage: orchestrator agent list"),
        ] {
            let text = as_called_by(help, program.map(Path::new));
            assert!(text.starts_with(shown), "{text}");
            assert!(text.contains("config/orchestrator/config.toml"), "{text}");
        }
    }

    #[test]
    fn handoffs_of_before_are_found_until_there_are_some_of_today() {
        let root = std::env::temp_dir().join(format!("old-handoffs-{}", std::process::id()));
        let new = root.join("orchestrator/handoffs");
        let old = root.join("build/handoffs");
        assert_eq!(unmoved_handoffs(&new), None);
        std::fs::create_dir_all(&old).unwrap();
        assert_eq!(unmoved_handoffs(&new), Some(old));
        std::fs::create_dir_all(&new).unwrap();
        assert_eq!(unmoved_handoffs(&new), None);
        // A folder the user chose stays alone.
        assert_eq!(unmoved_handoffs(&root.join("mine/handoffs")), None);
        std::fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn a_marker_is_read_under_either_name() {
        for line in [
            "ORCHESTRATOR_RT_INTEGRATION_VERSION=4",
            "BUILD_RT_INTEGRATION_VERSION=4",
        ] {
            assert_eq!(marker_value(line, "INTEGRATION_VERSION"), Some("4"));
        }
        assert_eq!(
            marker_value("INTEGRATION_VERSION=4", "INTEGRATION_VERSION"),
            None
        );
    }
}
