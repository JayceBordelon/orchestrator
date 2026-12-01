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
    if is_own_dir(&old) {
        let mut removed = false;
        for entry in std::fs::read_dir(&old)?.flatten() {
            let file = entry.path();
            if !entry.file_type()?.is_file() || !is_ours(&file) {
                continue;
            }
            std::fs::remove_file(&file)?;
            remove_compiled(&file);
            removed = true;
        }
        if removed {
            // What else a person put there stays, and the folder with it.
            let _ = std::fs::remove_dir(old.join("__pycache__"));
            let _ = std::fs::remove_dir(&old);
        }
        return Ok(removed);
    }
    if !is_ours(&old) {
        return Ok(false);
    }
    std::fs::remove_file(&old)?;
    Ok(true)
}

/// What Python made of a file that is gone.
fn remove_compiled(file: &Path) {
    let (Some(stem), Some(folder)) = (file.file_stem(), file.parent()) else {
        return;
    };
    let Ok(entries) = std::fs::read_dir(folder.join("__pycache__")) else {
        return;
    };
    let of_it = format!("{}.", stem.to_string_lossy());
    for entry in entries.flatten() {
        let name = entry.file_name().to_string_lossy().into_owned();
        if name.starts_with(&of_it) && name.ends_with(".pyc") {
            let _ = std::fs::remove_file(entry.path());
        }
    }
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
    if takes_over || may_be_up(&old, starts_server) {
        OLD_PLACE_IN_USE.store(true, Ordering::Relaxed);
        return;
    }
    let state = crate::config::state_dir();
    let old_state = state.with_file_name(old_dir_name());
    match settle_places((&old, &new), (&old_state, &state), starts_server) {
        Settled::New => {}
        Settled::Old => OLD_PLACE_IN_USE.store(true, Ordering::Relaxed),
        Settled::Stop(why) => {
            eprintln!("error: {why}");
            std::process::exit(1);
        }
    }
}

#[derive(Debug, PartialEq, Eq)]
enum Settled {
    New,
    /// The old place is in use.
    Old,
    /// Something is bound in a folder that was moved and could not be moved back.
    Stop(String),
}

/// Moves what is not moved yet, each folder for itself, and finishes a move that a
/// process began and did not live to end.
fn settle_places(config: (&Path, &Path), state: (&Path, &Path), starts_server: bool) -> Settled {
    for (old, new) in [config, state] {
        if let Err(err) = finish_move(old, new) {
            eprintln!(
                "warning: could not finish moving {} to {}: {err}",
                old.display(),
                new.display()
            );
        }
    }
    let unmoved = is_unmoved(config.0, config.1);
    if !starts_server {
        // Only looks. The first runtime of the new name moves it.
        return if unmoved { Settled::Old } else { Settled::New };
    }
    let config_moved = config.1.is_dir();
    for (old, new) in [config, state] {
        let moved = if is_unmoved(old, new) {
            let was = identity(old);
            let moved = move_place(old, new);
            if moved.is_ok() && may_be_bound(old) {
                // It came between the question and the move.
                return take_back(old, new, was);
            }
            moved
        } else if new == state.1 && config_moved && is_own_dir(old) {
            // Something made a new one before the old one could be moved.
            add_place(old, new)
        } else {
            Ok(())
        };
        if let Err(err) = moved {
            eprintln!(
                "warning: could not move {} to {}, staying there: {err}",
                old.display(),
                new.display()
            );
            // The next start tries again. Until then the state is where it was.
            return Settled::Old;
        }
    }
    Settled::New
}

/// Which folder it is, whatever it is called.
fn identity(path: &Path) -> Option<(u64, u64)> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        let meta = path.symlink_metadata().ok()?;
        meta.is_dir().then(|| (meta.dev(), meta.ino()))
    }
    #[cfg(not(unix))]
    {
        let _ = path;
        None
    }
}

/// The sockets a runtime of the old name has in a folder, by the names in `seen`.
fn sockets_in(place: &Path, seen: &Path) -> Vec<PathBuf> {
    let of = |place: PathBuf| [place.join(OLD_API_SOCKET), place.join(OLD_CLIENT_SOCKET)];
    let mut sockets = of(place.to_owned()).to_vec();
    if let Ok(sessions) = std::fs::read_dir(seen.join("sessions")) {
        sockets.extend(
            sessions
                .flatten()
                .flat_map(|session| of(place.join("sessions").join(session.file_name()))),
        );
    }
    sockets
}

/// Whether something has a socket bound in a folder that is called otherwise now, or it
/// can not be told.
fn may_be_bound(old: &Path) -> bool {
    #[cfg(unix)]
    {
        let kept = moved_original(old);
        // The kernel knows them by their first path.
        let mut sockets = sockets_in(old, &kept);
        sockets.extend(sockets_in(&kept, &kept));
        crate::ipc::socket_holder(&sockets) != crate::ipc::Holder::Nobody
    }
    #[cfg(not(unix))]
    {
        let _ = old;
        false
    }
}

/// Moves a folder back under a program that has a socket bound in it.
fn take_back(old: &Path, new: &Path, was: Option<(u64, u64)>) -> Settled {
    let kept = moved_original(old);
    let back = || -> io::Result<()> {
        if was.is_none() || identity(&kept) != was {
            return Err(io::Error::other("it is another folder by now"));
        }
        if std::fs::read_link(old)? != new {
            return Err(io::Error::other("the old name leads elsewhere by now"));
        }
        // What was bound by the name of after the move is in the new folder.
        if sockets_in(new, &kept)
            .iter()
            .any(|socket| socket.symlink_metadata().is_ok())
        {
            return Err(io::Error::other("a socket was made in the new one"));
        }
        std::fs::remove_file(old)?;
        point();
        // As a copy that was never put in place, which the next move makes anew.
        std::fs::rename(new, copy_of(new))?;
        point();
        std::fs::rename(&kept, old)
    };
    match back() {
        Ok(()) => {
            eprintln!(
                "warning: a program came to {} while it was moved, so it was moved back",
                old.display()
            );
            Settled::Old
        }
        Err(err) => Settled::Stop(format!(
            "a program may have a socket bound in {}, which was moved to {} meanwhile and can not be moved back ({err}). Nothing was started. Its content is whole in {}",
            old.display(),
            new.display(),
            kept.display()
        )),
    }
}

fn is_own_dir(path: &Path) -> bool {
    path.symlink_metadata().is_ok_and(|meta| meta.is_dir())
}

fn is_unmoved(old: &Path, new: &Path) -> bool {
    is_own_dir(old) && !new.exists()
}

/// Whether a runtime may use the old place. What can not be told is not moved.
fn may_be_up(old: &Path, starts_server: bool) -> bool {
    match old_runtime_is_up(old) {
        Some(is_up) => is_up,
        None => {
            if starts_server {
                eprintln!(
                    "warning: the system does not say whether a runtime uses {}. Nothing was moved",
                    old.display()
                );
            }
            true
        }
    }
}

/// Whether anything has a socket of the old place, the named sessions' ones included.
/// Nothing when it can not be told.
fn old_runtime_is_up(old: &Path) -> Option<bool> {
    if !old.symlink_metadata().is_ok_and(|meta| meta.is_dir()) {
        return Some(false);
    }
    let sockets = sockets_in(old, old);
    if sockets
        .iter()
        .any(|socket| socket.exists() && crate::ipc::connect_local_stream(socket).is_ok())
    {
        return Some(true);
    }
    // One that stands refuses connections once enough wait, and it has kept no record.
    #[cfg(unix)]
    return match crate::ipc::socket_holder(&sockets) {
        crate::ipc::Holder::Process(_) => Some(true),
        crate::ipc::Holder::Nobody => Some(false),
        crate::ipc::Holder::Unknown => None,
    };
    #[cfg(not(unix))]
    Some(false)
}

/// Where a test can have a move stop, as if the process had ended there.
#[cfg(test)]
fn point() {
    tests::STOP_AT.with(|stop| {
        let left = stop.get();
        stop.set(left - 1);
        if left == 1 {
            std::panic::resume_unwind(Box::new("stopped"));
        }
    });
}

#[cfg(not(test))]
fn point() {}

/// Copies, compares, and only then puts the copy in place. The original stays
/// under another name, and the old path leads to the new one. A process that ends
/// within is finished by the next, see `finish_move`.
fn move_place(old: &Path, new: &Path) -> io::Result<()> {
    let copy = copy_of(new);
    let kept = moved_original(old);
    if kept.symlink_metadata().is_ok() {
        return Err(io::Error::new(
            io::ErrorKind::AlreadyExists,
            format!("{} is already there", kept.display()),
        ));
    }
    let _ = std::fs::remove_dir_all(&copy);
    point();
    let copied = copy_tree(old, &copy).and_then(|()| compare_trees(old, &copy));
    if let Err(err) = copied {
        let _ = std::fs::remove_dir_all(&copy);
        return Err(err);
    }
    point();
    // From here on the copy is whole and only has to be put in place.
    std::fs::rename(old, &kept)?;
    point();
    if let Err(err) = std::fs::rename(&copy, new) {
        std::fs::rename(&kept, old)?;
        return Err(err);
    }
    point();
    link_place(old, new)
}

fn link_place(old: &Path, new: &Path) -> io::Result<()> {
    #[cfg(unix)]
    std::os::unix::fs::symlink(new, old)?;
    #[cfg(not(unix))]
    let _ = (old, new);
    point();
    Ok(())
}

/// What a move had begun. The old name is gone only once the copy was compared.
fn finish_move(old: &Path, new: &Path) -> io::Result<()> {
    let (copy, kept) = (copy_of(new), moved_original(old));
    if old.symlink_metadata().is_ok() || !is_own_dir(&kept) {
        return Ok(());
    }
    if may_be_bound(old) {
        // Whoever is in it finds it where it was.
        return std::fs::rename(&kept, old);
    }
    if is_own_dir(&copy) {
        if new.symlink_metadata().is_ok() {
            // A program made it anew in between, and what it wrote stands.
            add_tree(&copy, new)?;
            point();
            std::fs::remove_dir_all(&copy)?;
        } else {
            std::fs::rename(&copy, new)?;
        }
        point();
    }
    if new.is_dir() {
        link_place(old, new)?;
    }
    Ok(())
}

/// Adds what a place of today lacks of the one of before, and nothing over what it
/// has. The original stays whole under another name.
fn add_place(old: &Path, new: &Path) -> io::Result<()> {
    let kept = moved_original(old);
    if kept.symlink_metadata().is_ok() {
        return Err(io::Error::new(
            io::ErrorKind::AlreadyExists,
            format!("{} is already there", kept.display()),
        ));
    }
    add_tree(old, new)?;
    point();
    std::fs::rename(old, &kept)?;
    point();
    link_place(old, new)
}

fn add_tree(from: &Path, to: &Path) -> io::Result<()> {
    for entry in std::fs::read_dir(from)? {
        let entry = entry?;
        let (source, target) = (entry.path(), to.join(entry.file_name()));
        let kind = entry.file_type()?;
        point();
        if kind.is_dir() && is_own_dir(&target) {
            add_tree(&source, &target)?;
        } else if target.symlink_metadata().is_ok() {
            continue;
        } else if kind.is_dir() {
            copy_tree(&source, &target)?;
        } else if kind.is_symlink() {
            #[cfg(unix)]
            std::os::unix::fs::symlink(std::fs::read_link(&source)?, &target)?;
        } else if kind.is_file() {
            // Whole or not at all, because the next time it would be left as it is.
            let part =
                target.with_file_name(format!("{}.moving", entry.file_name().to_string_lossy()));
            std::fs::copy(&source, &part)?;
            point();
            std::fs::rename(&part, &target)?;
        }
    }
    Ok(())
}

fn copy_of(new: &Path) -> PathBuf {
    new.with_file_name(format!(
        "{}.moving",
        new.file_name().unwrap_or_default().to_string_lossy()
    ))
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
        point();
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

    std::thread_local! {
        /// Steps left until a move stops. 0 and below is never.
        pub(super) static STOP_AT: std::cell::Cell<i64> = const { std::cell::Cell::new(0) };
    }

    /// Runs until it ends or stops at a step. False when it stopped.
    #[cfg(unix)]
    fn stopped_at(step: i64, run: impl FnOnce()) -> bool {
        STOP_AT.with(|stop| stop.set(step));
        let stopped = std::panic::catch_unwind(std::panic::AssertUnwindSafe(run)).is_err();
        STOP_AT.with(|stop| stop.set(0));
        stopped
    }

    #[cfg(unix)]
    struct Places {
        root: PathBuf,
        config: (PathBuf, PathBuf),
        state: (PathBuf, PathBuf),
    }

    #[cfg(unix)]
    impl Places {
        fn new(name: &str) -> Self {
            let root = place(name);
            std::fs::create_dir_all(root.join("state/build/handoffs/deep")).unwrap();
            std::fs::write(root.join("state/build/handoffs/a.md"), "next").unwrap();
            std::fs::write(root.join("state/build/handoffs/deep/b.md"), "more").unwrap();
            Self {
                config: (root.join("build"), root.join("orchestrator")),
                state: (root.join("state/build"), root.join("state/orchestrator")),
                root,
            }
        }

        fn settle(&self, starts_server: bool) -> bool {
            self.settled(starts_server) == Settled::New
        }

        fn settled(&self, starts_server: bool) -> Settled {
            settle_places(
                (&self.config.0, &self.config.1),
                (&self.state.0, &self.state.1),
                starts_server,
            )
        }

        fn assert_whole(&self, what: &str) {
            let read = |path: PathBuf| std::fs::read_to_string(path).unwrap_or_default();
            for (pair, files) in [
                (
                    &self.config,
                    &[
                        ("config.toml", "theme = 1"),
                        ("sessions/work/session.json", "{}"),
                    ],
                ),
                (
                    &self.state,
                    &[("handoffs/a.md", "next"), ("handoffs/deep/b.md", "more")],
                ),
            ] {
                assert_eq!(
                    std::fs::read_link(&pair.0).ok().as_ref(),
                    Some(&pair.1),
                    "{what}: the old path leads there"
                );
                for (file, text) in files {
                    for place in [&pair.0, &pair.1, &moved_original(&pair.0)] {
                        assert_eq!(read(place.join(file)), *text, "{what}: {file} in {place:?}");
                    }
                }
                assert!(!copy_of(&pair.1).exists(), "{what}: a copy is left");
            }
        }
    }

    /// `settle` asks before it moves. Here the socket is bound as if it came right after.
    #[cfg(target_os = "macos")]
    #[test]
    fn what_came_between_the_question_and_the_move_is_moved_back() {
        use std::os::unix::net::{UnixListener, UnixStream};

        for (name, at) in [
            ("r1", "build-client.sock"),
            ("r2", "sessions/work/build.sock"),
        ] {
            let places = Places::new(name);
            let (old, new) = &places.config;
            let was = identity(old);
            let listener = UnixListener::bind(old.join(at)).unwrap();
            let socket = std::fs::metadata(old.join(at)).unwrap();
            assert_eq!(places.settled(true), Settled::Old);
            assert_eq!(identity(old), was, "the same folder under its name");
            assert!(!new.exists() && !moved_original(old).exists());
            let now = std::fs::metadata(old.join(at)).unwrap();
            assert_eq!(
                std::os::unix::fs::MetadataExt::ino(&now),
                std::os::unix::fs::MetadataExt::ino(&socket)
            );
            UnixStream::connect(old.join(at)).unwrap();
            assert!(is_own_dir(&places.state.0), "nor is the other one moved");
            let text = std::fs::read_to_string(old.join("config.toml")).unwrap();
            assert_eq!(text, "theme = 1");

            // And once it is gone, all of it is moved.
            drop(listener);
            std::fs::remove_file(old.join(at)).unwrap();
            assert!(places.settle(true));
            places.assert_whole(name);
            std::fs::remove_dir_all(&places.root).unwrap();
        }
    }

    /// Each step of the way back, and what the next start makes of it.
    #[cfg(target_os = "macos")]
    #[test]
    fn a_way_back_that_stopped_at_any_step_is_gone_to_its_end() {
        use std::os::unix::net::{UnixListener, UnixStream};

        let mut step = 0;
        loop {
            step += 1;
            let places = Places::new("back");
            let (old, _) = &places.config;
            let was = identity(old);
            let listener = UnixListener::bind(old.join("build.sock")).unwrap();
            let stopped = stopped_at(step, || {
                places.settled(true);
            });
            if is_own_dir(&moved_original(old)) && old.symlink_metadata().is_err() {
                // It stopped with nothing under the old name. A process that only looks is
                // enough, and it asks before it finishes anything.
                places.settled(false);
                assert_eq!(identity(old), was, "step {step}");
                UnixStream::connect(old.join("build.sock")).unwrap();
            }
            drop(listener);
            let _ = std::fs::remove_dir_all(&places.root);
            if !stopped {
                break;
            }
        }
        assert!(step > 10, "{step}");
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn a_folder_that_can_not_be_moved_back_stops_the_start() {
        let places = Places::new("stuck");
        let (old, new) = &places.config;
        let was = identity(old);
        assert!(places.settle(true));
        let kept = moved_original(old);
        // Bound by the name of after the move, so it is in the new folder.
        let listener = std::os::unix::net::UnixListener::bind(old.join("build.sock")).unwrap();
        assert!(may_be_bound(old));
        let Settled::Stop(why) = take_back(old, new, was) else {
            panic!("it was moved");
        };
        assert!(
            why.contains("Nothing was started") && why.contains("in the new one"),
            "{why}"
        );
        assert_eq!(std::fs::read_link(old).unwrap(), *new);
        drop(listener);
        std::fs::remove_file(new.join("build.sock")).unwrap();
        // Another folder under that name.
        std::fs::rename(&kept, places.root.join("aside")).unwrap();
        std::fs::create_dir(&kept).unwrap();
        assert!(matches!(take_back(old, new, was), Settled::Stop(_)));
        assert!(new.join("config.toml").exists());
        std::fs::remove_dir_all(&places.root).unwrap();
    }

    /// Each step of both moves, then a process that only looks, then a start.
    #[cfg(unix)]
    #[test]
    fn a_move_that_stopped_at_any_step_is_finished_and_loses_nothing() {
        let mut step = 0;
        loop {
            step += 1;
            for looks_first in [false, true] {
                let places = Places::new(&format!("stop-{looks_first}"));
                let whole = !stopped_at(step, || {
                    places.settle(true);
                });
                if looks_first {
                    places.settle(false);
                }
                // And a start that stops again, each time one step further.
                for again in 1..4 {
                    stopped_at(again, || {
                        places.settle(true);
                    });
                }
                assert!(places.settle(true), "{step}");
                places.assert_whole(&format!("step {step}"));
                std::fs::remove_dir_all(&places.root).unwrap();
                if whole {
                    assert!(step > 12, "{step}");
                    return;
                }
            }
        }
    }

    #[cfg(unix)]
    #[test]
    fn each_folder_is_moved_for_itself() {
        // The second can not be moved at first. It stays where it is, and is tried again.
        let places = Places::new("second");
        let blocks = moved_original(&places.state.0);
        std::fs::create_dir(&blocks).unwrap();
        assert!(!places.settle(true), "the old place is in use");
        assert!(places.state.0.join("handoffs/a.md").exists());
        std::fs::remove_dir(&blocks).unwrap();
        assert!(places.settle(true));
        places.assert_whole("tried again");
        std::fs::remove_dir_all(&places.root).unwrap();

        // Something made a new one meanwhile. What it wrote stands, the rest is added.
        let mut step = 0;
        loop {
            step += 1;
            let places = Places::new("meanwhile");
            let blocks = moved_original(&places.state.0);
            std::fs::create_dir(&blocks).unwrap();
            places.settle(true);
            std::fs::remove_dir(&blocks).unwrap();
            std::fs::create_dir_all(places.state.1.join("handoffs")).unwrap();
            std::fs::write(places.state.1.join("handoffs/a.md"), "newer").unwrap();
            std::fs::write(places.state.1.join("handoffs/c.md"), "new").unwrap();
            let whole = !stopped_at(step, || {
                places.settle(true);
            });
            assert!(places.settle(true), "{step}");
            let read = |file: &str| {
                std::fs::read_to_string(places.state.1.join("handoffs").join(file)).unwrap()
            };
            assert_eq!(read("a.md"), "newer", "{step}");
            assert_eq!(read("c.md"), "new", "{step}");
            assert_eq!(read("deep/b.md"), "more", "{step}");
            let kept = moved_original(&places.state.0).join("handoffs/a.md");
            assert_eq!(std::fs::read_to_string(kept).unwrap(), "next", "{step}");
            std::fs::remove_dir_all(&places.root).unwrap();
            if whole {
                break;
            }
        }
    }

    #[cfg(unix)]
    #[test]
    fn a_process_that_only_looks_moves_nothing() {
        let places = Places::new("looks");
        assert!(!places.settle(false), "the old place is in use");
        assert!(is_own_dir(&places.config.0) && is_own_dir(&places.state.0));
        assert!(!places.config.1.exists() && !places.state.1.exists());
        std::fs::remove_dir_all(&places.root).unwrap();
    }

    #[test]
    fn of_an_old_integration_only_our_files_go() {
        let root = std::env::temp_dir().join(format!("old-folder-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let old = root.join("build-agent-state");
        let new = root.join("orchestrator-agent-state");
        let fill = || {
            std::fs::create_dir_all(old.join("__pycache__")).unwrap();
            std::fs::write(old.join("__init__.py"), "# BUILD_RT_INTEGRATION_ID=hermes").unwrap();
            std::fs::write(old.join("plugin.yaml"), "name: build-agent-state").unwrap();
            std::fs::write(old.join("__pycache__/__init__.cpython-315.pyc"), "x").unwrap();
        };
        fill();
        assert!(remove_old_integration(&new).unwrap());
        assert!(!old.exists(), "nothing else was in it");
        assert!(!remove_old_integration(&new).unwrap());

        fill();
        std::fs::write(old.join("mine.py"), "print(1)").unwrap();
        std::fs::write(old.join("__pycache__/mine.cpython-315.pyc"), "x").unwrap();
        std::fs::create_dir(old.join("notes")).unwrap();
        std::fs::write(old.join("notes/a.md"), "build-agent-state").unwrap();
        assert!(remove_old_integration(&new).unwrap());
        for mine in ["mine.py", "__pycache__/mine.cpython-315.pyc", "notes/a.md"] {
            assert!(old.join(mine).exists(), "{mine}");
        }
        assert!(!old.join("__init__.py").exists() && !old.join("plugin.yaml").exists());
        std::fs::remove_dir_all(&root).unwrap();
    }

    #[cfg(unix)]
    #[test]
    fn a_runtime_of_the_old_name_is_found_by_its_socket() {
        let root = place("up");
        let old = root.join("build");
        assert_eq!(old_runtime_is_up(&old), Some(false));
        let listener =
            std::os::unix::net::UnixListener::bind(old.join("sessions/work/build.sock")).unwrap();
        assert_eq!(old_runtime_is_up(&old), Some(true));
        let refused = (0..1000).any(|_| {
            std::os::unix::net::UnixStream::connect(old.join("sessions/work/build.sock")).is_err()
        });
        #[cfg(target_os = "macos")]
        assert!(refused, "its queue is full");
        let _ = refused;
        assert_eq!(
            old_runtime_is_up(&old),
            Some(true),
            "it takes no connection and lives"
        );
        drop(listener);
        assert_eq!(
            old_runtime_is_up(&old),
            Some(false),
            "a socket no one listens on"
        );
        // A link leads to a place that was not looked at.
        std::os::unix::fs::symlink("nowhere", old.join("build-client.sock")).unwrap();
        assert_eq!(old_runtime_is_up(&old), None);
        assert!(may_be_up(&old, true), "what can not be told is not moved");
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
