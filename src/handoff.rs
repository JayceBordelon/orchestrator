//! Session handoffs: the one document a master session leaves for the next.
//!
//! Every handoff of a user on a machine lives in one directory. The newest
//! unused one is picked up by the next fresh launch exactly once, then kept
//! as `*.used.md`. The next master acts on what it reads here, so the
//! directory and its files must belong to this user and be writable by nobody
//! else.

use std::ffi::{OsStr, OsString};
use std::fs;
use std::io::{self, Write as _};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};

use crate::fork_identity::APP_DIR_NAME;

pub(crate) const DIR_ENV_VAR: &str = "ORCHESTRATOR_HANDOFF_DIR";
pub(crate) const MAX_BYTES: usize = 1024 * 1024;

const FILE_PREFIX: &str = "handoff-";
const UNUSED_SUFFIX: &str = ".md";
const USED_SUFFIX: &str = ".used.md";

pub(crate) const TEMPLATE: &str = "\
# Handoff

## Goal

## Done

## Agents and their results

## Repositories and worktrees
(path, branch, uncommitted changes, unpushed commits)

## Decisions made and why

## Open questions for the user

## Next step
";

const TEARDOWN_SKILL: &str = include_str!("../skills/teardown/SKILL.md");
/// A file that contains this exact line was installed by us and may be
/// refreshed. Deleting the line makes the file the user's own.
const SKILL_MARKER: &str =
    "<!-- managed by the orchestrator binary: refreshed on launch, delete this line to keep your own edits -->";

#[derive(Debug, PartialEq, Eq)]
pub(crate) enum Consumed {
    Used(PathBuf),
    AlreadyUsed,
}

#[derive(Debug, PartialEq, Eq)]
pub(crate) enum SkillInstall {
    Installed(PathBuf),
    Refreshed(PathBuf),
    Unchanged(PathBuf),
    /// A file we did not write is there. It was left alone.
    UserOwned(PathBuf),
}

#[derive(Debug, PartialEq, Eq)]
pub(crate) struct Entry {
    pub(crate) path: PathBuf,
    pub(crate) used: bool,
}

/// The handoff directory. Only resolves it, see [`write`] for creation.
pub(crate) fn dir() -> io::Result<PathBuf> {
    let dir = resolve_dir(&|name| std::env::var_os(name))?;
    Ok(crate::old_name::unmoved_handoffs(&dir).unwrap_or(dir))
}

pub(crate) fn write(markdown: &str) -> io::Result<PathBuf> {
    write_in(&dir()?, markdown)
}

pub(crate) fn latest() -> io::Result<Option<PathBuf>> {
    latest_in(&dir()?)
}

pub(crate) fn list() -> io::Result<Vec<Entry>> {
    list_in(&dir()?)
}

pub(crate) fn consume(path: &Path) -> io::Result<Consumed> {
    consume_in(&dir()?, path)
}

/// Gives an unused handoff its used name too, and returns that name. The next
/// master is told this path, because the unused one is gone once the delivery
/// is confirmed with [`consume`], which is before the agent opens the file.
pub(crate) fn readable(path: &Path) -> io::Result<PathBuf> {
    readable_in(&dir()?, path)
}

pub(crate) fn teardown_skill() -> &'static str {
    TEARDOWN_SKILL
}

/// Installs the compiled `/teardown` skill, or refreshes our own older copy.
pub(crate) fn ensure_teardown_skill() -> io::Result<SkillInstall> {
    let claude_dir = resolve_claude_dir(&|name| std::env::var_os(name))?;
    install_skill_in(&claude_dir)
}

type EnvLookup<'a> = &'a dyn Fn(&str) -> Option<OsString>;

fn non_empty(env: EnvLookup, name: &str) -> Option<PathBuf> {
    env(name).filter(|value| !value.is_empty()).map(Into::into)
}

fn home(env: EnvLookup) -> io::Result<PathBuf> {
    let profile = if cfg!(windows) {
        non_empty(env, "USERPROFILE")
    } else {
        None
    };
    non_empty(env, "HOME")
        .or(profile)
        .ok_or_else(|| io::Error::other("HOME is not set, cannot locate the home directory"))
}

fn expand_tilde(env: EnvLookup, path: PathBuf) -> io::Result<PathBuf> {
    match path.strip_prefix("~") {
        Ok(rest) if rest.as_os_str().is_empty() => home(env),
        Ok(rest) => Ok(home(env)?.join(rest)),
        Err(_) => Ok(path),
    }
}

fn resolve_dir(env: EnvLookup) -> io::Result<PathBuf> {
    if let Some(dir) =
        non_empty(env, DIR_ENV_VAR).or_else(|| non_empty(env, crate::old_name::HANDOFF_DIR_ENV_VAR))
    {
        let dir = expand_tilde(env, dir)?;
        // The launcher and master run in different directories, so a relative
        // path would name two different places.
        if !dir.is_absolute() {
            return Err(invalid(format!(
                "{DIR_ENV_VAR} must be an absolute path, got {}",
                dir.display()
            )));
        }
        return Ok(dir);
    }
    // The XDG spec says to ignore relative values.
    let state = match non_empty(env, "XDG_STATE_HOME").filter(|path| path.is_absolute()) {
        Some(state) => state,
        None => home(env)?.join(".local").join("state"),
    };
    Ok(state
        .join(crate::old_name::dir_name(APP_DIR_NAME))
        .join("handoffs"))
}

fn resolve_claude_dir(env: EnvLookup) -> io::Result<PathBuf> {
    match non_empty(env, "CLAUDE_CONFIG_DIR") {
        Some(dir) => expand_tilde(env, dir),
        None => Ok(home(env)?.join(".claude")),
    }
}

fn invalid(message: String) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidInput, message)
}

fn write_in(dir: &Path, markdown: &str) -> io::Result<PathBuf> {
    if markdown.trim().is_empty() {
        return Err(invalid("the handoff is empty, nothing was written".into()));
    }
    if markdown.len() > MAX_BYTES {
        return Err(invalid(format!(
            "the handoff is larger than {MAX_BYTES} bytes, nothing was written"
        )));
    }
    create_private_dir(dir)?;
    check_private_dir(dir)?;

    let name = new_file_name();
    let target = dir.join(&name);
    let temp = write_temp(dir, &name, markdown.as_bytes(), 0o600)?;
    if let Err(err) = fs::rename(&temp, &target) {
        let _ = fs::remove_file(&temp);
        return Err(err);
    }
    sync_dir(dir);
    Ok(target)
}

/// Sorts by time, and stays unique across concurrent writers.
fn new_file_name() -> String {
    static SEQUENCE: AtomicU32 = AtomicU32::new(0);
    let now = time::OffsetDateTime::now_utc();
    format!(
        "{FILE_PREFIX}{:04}{:02}{:02}T{:02}{:02}{:02}.{:09}Z-{}-{:04}{UNUSED_SUFFIX}",
        now.year(),
        u8::from(now.month()),
        now.day(),
        now.hour(),
        now.minute(),
        now.second(),
        now.nanosecond(),
        std::process::id(),
        SEQUENCE.fetch_add(1, Ordering::Relaxed),
    )
}

/// Writes a hidden sibling that is complete and synced before it is renamed
/// into place. Its name never matches a handoff.
fn write_temp(dir: &Path, name: &str, contents: &[u8], mode: u32) -> io::Result<PathBuf> {
    static SEQUENCE: AtomicU32 = AtomicU32::new(0);
    let temp = dir.join(format!(
        ".{name}.{}.{}.tmp",
        std::process::id(),
        SEQUENCE.fetch_add(1, Ordering::Relaxed)
    ));
    let mut options = fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt as _;
        options.mode(mode);
    }
    #[cfg(not(unix))]
    let _ = mode;
    let mut file = options.open(&temp)?;
    let written = file.write_all(contents).and_then(|()| file.sync_all());
    if let Err(err) = written {
        drop(file);
        let _ = fs::remove_file(&temp);
        return Err(err);
    }
    Ok(temp)
}

/// Best effort: the rename is already atomic, this only makes it durable.
fn sync_dir(dir: &Path) {
    #[cfg(unix)]
    if let Ok(dir) = fs::File::open(dir) {
        let _ = dir.sync_all();
    }
    #[cfg(not(unix))]
    let _ = dir;
}

fn create_private_dir(dir: &Path) -> io::Result<()> {
    let mut builder = fs::DirBuilder::new();
    builder.recursive(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::DirBuilderExt as _;
        builder.mode(0o700);
    }
    builder.create(dir)
}

fn check_private_dir(dir: &Path) -> io::Result<()> {
    let metadata = fs::metadata(dir)?;
    if !metadata.is_dir() {
        return Err(invalid(format!("{} is not a directory", dir.display())));
    }
    if !only_we_can_write(&metadata) {
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            format!(
                "{} must belong to you and be writable only by you (try chmod 700)",
                dir.display()
            ),
        ));
    }
    Ok(())
}

#[cfg(unix)]
fn only_we_can_write(metadata: &fs::Metadata) -> bool {
    use std::os::unix::fs::MetadataExt as _;
    metadata.uid() == unsafe { libc::geteuid() } && metadata.mode() & 0o022 == 0
}

#[cfg(not(unix))]
fn only_we_can_write(_metadata: &fs::Metadata) -> bool {
    true
}

/// `Some(used)` when the name is a handoff's.
fn handoff_state(name: &OsStr) -> Option<bool> {
    let name = name.to_str()?;
    if !name.starts_with(FILE_PREFIX) {
        None
    } else if name.ends_with(USED_SUFFIX) {
        Some(true)
    } else if name.ends_with(UNUSED_SUFFIX) {
        Some(false)
    } else {
        None
    }
}

/// Oldest first.
fn list_in(dir: &Path) -> io::Result<Vec<Entry>> {
    let files = match fs::read_dir(dir) {
        Ok(files) => files,
        Err(err) if err.kind() == io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(err) => return Err(err),
    };
    check_private_dir(dir)?;
    let mut entries = Vec::new();
    for file in files {
        let path = file?.path();
        let Some(used) = path.file_name().and_then(handoff_state) else {
            continue;
        };
        // Not following symlinks. A file that vanished was just consumed.
        let Ok(metadata) = fs::symlink_metadata(&path) else {
            continue;
        };
        if metadata.is_file() && only_we_can_write(&metadata) {
            entries.push(Entry { path, used });
        }
    }
    entries.sort_by(|a, b| a.path.file_name().cmp(&b.path.file_name()));
    Ok(entries)
}

fn latest_in(dir: &Path) -> io::Result<Option<PathBuf>> {
    Ok(list_in(dir)?
        .into_iter()
        .rfind(|entry| !entry.used)
        .map(|entry| entry.path))
}

fn readable_in(dir: &Path, path: &Path) -> io::Result<PathBuf> {
    let name = path.file_name().and_then(OsStr::to_str).unwrap_or_default();
    if handoff_state(OsStr::new(name)) != Some(false) {
        return Err(invalid(format!(
            "{} is not an unused handoff",
            path.display()
        )));
    }
    let source = dir.join(name);
    let used = dir.join(format!(
        "{}{USED_SUFFIX}",
        &name[..name.len() - UNUSED_SUFFIX.len()]
    ));
    match fs::hard_link(&source, &used) {
        Ok(()) => {
            sync_dir(dir);
            Ok(used)
        }
        // An earlier delivery that was never confirmed left both names.
        Err(err) if err.kind() == io::ErrorKind::AlreadyExists && same_contents(&source, &used) => {
            Ok(used)
        }
        Err(err) => Err(err),
    }
}

fn same_contents(a: &Path, b: &Path) -> bool {
    matches!((fs::read(a), fs::read(b)), (Ok(a), Ok(b)) if a == b)
}

/// Accepts a path inside `dir` or a bare file name.
fn consume_in(dir: &Path, path: &Path) -> io::Result<Consumed> {
    check_private_dir(dir)?;
    let name = path
        .file_name()
        .ok_or_else(|| invalid(format!("{} is not a handoff", path.display())))?;
    let inside = match path
        .parent()
        .filter(|parent| !parent.as_os_str().is_empty())
    {
        Some(parent) => parent
            .canonicalize()
            .is_ok_and(|parent| dir.canonicalize().is_ok_and(|dir| dir == parent)),
        None => true,
    };
    if !inside {
        return Err(invalid(format!(
            "{} is not in the handoff directory {}",
            path.display(),
            dir.display()
        )));
    }
    let stem = match (handoff_state(name), name.to_str()) {
        (Some(false), Some(name)) => &name[..name.len() - UNUSED_SUFFIX.len()],
        (Some(true), _) => return Ok(Consumed::AlreadyUsed),
        _ => return Err(invalid(format!("{} is not a handoff", path.display()))),
    };

    let source = dir.join(name);
    let used = dir.join(format!("{stem}{USED_SUFFIX}"));
    if used.symlink_metadata().is_ok() {
        // Both names are there after `readable`. Removing one is the claim.
        if same_contents(&source, &used) && fs::remove_file(&source).is_ok() {
            sync_dir(dir);
            return Ok(Consumed::Used(used));
        }
        return Ok(Consumed::AlreadyUsed);
    }
    match fs::symlink_metadata(&source) {
        Ok(metadata) if metadata.is_file() && only_we_can_write(&metadata) => {}
        Ok(_) => return Err(invalid(format!("{} is not a handoff", path.display()))),
        // It existed when the caller listed it, so someone else took it. A
        // name that never existed reads the same and is just as unusable.
        Err(err) if err.kind() == io::ErrorKind::NotFound && used.exists() => {
            return Ok(Consumed::AlreadyUsed)
        }
        Err(err) => return Err(err),
    }
    // Rename is the claim: the source exists for exactly one caller.
    match fs::rename(&source, &used) {
        Ok(()) => {
            sync_dir(dir);
            Ok(Consumed::Used(used))
        }
        Err(err) if err.kind() == io::ErrorKind::NotFound => Ok(Consumed::AlreadyUsed),
        Err(err) => Err(err),
    }
}

fn is_ours(contents: &[u8]) -> bool {
    std::str::from_utf8(contents).is_ok_and(|text| {
        text.lines()
            .map(str::trim_end)
            .any(|line| line == SKILL_MARKER || line == crate::old_name::SKILL_MARKER)
    })
}

fn install_skill_in(claude_dir: &Path) -> io::Result<SkillInstall> {
    let dir = claude_dir.join("skills").join("teardown");
    let target = dir.join("SKILL.md");
    match fs::symlink_metadata(&target) {
        // A symlink or anything odd was put there by the user.
        Ok(metadata) if !metadata.is_file() => Ok(SkillInstall::UserOwned(target)),
        Ok(_) => {
            let current = fs::read(&target)?;
            if current == TEARDOWN_SKILL.as_bytes() {
                return Ok(SkillInstall::Unchanged(target));
            }
            if !is_ours(&current) {
                return Ok(SkillInstall::UserOwned(target));
            }
            let temp = write_temp(&dir, "SKILL.md", TEARDOWN_SKILL.as_bytes(), 0o644)?;
            if let Err(err) = fs::rename(&temp, &target) {
                let _ = fs::remove_file(&temp);
                return Err(err);
            }
            Ok(SkillInstall::Refreshed(target))
        }
        Err(err) if err.kind() == io::ErrorKind::NotFound => {
            fs::create_dir_all(&dir)?;
            let temp = write_temp(&dir, "SKILL.md", TEARDOWN_SKILL.as_bytes(), 0o644)?;
            // Unlike rename, a hard link never replaces a file that appeared
            // since the check.
            let linked = fs::hard_link(&temp, &target);
            let _ = fs::remove_file(&temp);
            match linked {
                Ok(()) => Ok(SkillInstall::Installed(target)),
                Err(err) if err.kind() == io::ErrorKind::AlreadyExists => {
                    Ok(SkillInstall::UserOwned(target))
                }
                // No hard links on this filesystem.
                Err(_) => {
                    let mut file = fs::OpenOptions::new()
                        .write(true)
                        .create_new(true)
                        .open(&target)?;
                    if let Err(err) = file.write_all(TEARDOWN_SKILL.as_bytes()) {
                        drop(file);
                        let _ = fs::remove_file(&target);
                        return Err(err);
                    }
                    Ok(SkillInstall::Installed(target))
                }
            }
        }
        Err(err) => Err(err),
    }
}

#[cfg(test)]
mod tests;
