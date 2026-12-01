use std::fs;
use std::io::{self, Read};
#[cfg(unix)]
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::path::Path;

#[cfg(unix)]
use interprocess::local_socket::traits::Stream as _;

pub(crate) type LocalListener = interprocess::local_socket::Listener;
pub(crate) type LocalStream = interprocess::local_socket::Stream;
#[cfg(unix)]
type PrivateLocalListener = LocalListener;
#[cfg(windows)]
type PrivateLocalListener = crate::platform::PrivateLocalListener;

pub(crate) enum LocalStreamRead {
    Data,
    Pending,
    Closed,
}

pub(crate) enum LocalStreamReadCount {
    Data(usize),
    Pending,
    Closed,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub(crate) struct SocketFileIdentity {
    #[cfg(unix)]
    dev: u64,
    #[cfg(unix)]
    ino: u64,
    #[cfg(windows)]
    marker: Vec<u8>,
}

pub(crate) fn connect_local_stream(path: &Path) -> io::Result<LocalStream> {
    #[cfg(unix)]
    {
        use interprocess::local_socket::{prelude::*, GenericFilePath};

        let name = path.to_fs_name::<GenericFilePath>()?;
        LocalStream::connect(name)
    }

    #[cfg(windows)]
    {
        use interprocess::local_socket::{prelude::*, GenericNamespaced};

        let name = path.to_string_lossy().to_string();
        let name = name.to_ns_name::<GenericNamespaced>()?;
        LocalStream::connect(name).map_err(crate::platform::local_server_connection_error)
    }
}

pub(crate) fn connect_local_stream_cancellable(
    path: &Path,
    stopped: &std::sync::atomic::AtomicBool,
    deadline: std::time::Instant,
) -> io::Result<LocalStream> {
    use std::sync::atomic::Ordering;
    use std::time::{Duration, Instant};
    loop {
        if stopped.load(Ordering::Acquire) {
            return Err(io::Error::new(
                io::ErrorKind::ConnectionAborted,
                "connection attempt cancelled",
            ));
        }
        let remaining = deadline
            .checked_duration_since(Instant::now())
            .ok_or_else(|| {
                io::Error::new(io::ErrorKind::TimedOut, "endpoint connection timed out")
            })?;
        let timeout = remaining.min(Duration::from_millis(100));
        #[cfg(unix)]
        let result = {
            use interprocess::local_socket::{ConnectOptions, GenericFilePath, ToFsName as _};
            ConnectOptions::new()
                .name(path.to_fs_name::<GenericFilePath>()?)
                .wait_mode(interprocess::ConnectWaitMode::Timeout(timeout))
                .connect_sync()
        };
        #[cfg(windows)]
        let result = crate::platform::connect_local_stream_with_timeout(path, timeout);
        match result {
            Err(error)
                if matches!(
                    error.kind(),
                    io::ErrorKind::TimedOut | io::ErrorKind::WouldBlock
                ) => {}
            result => return result,
        }
    }
}

pub(crate) fn bind_local_listener(path: &Path) -> io::Result<LocalListener> {
    #[cfg(unix)]
    {
        use interprocess::local_socket::{prelude::*, GenericFilePath, ListenerOptions};

        let name = path.to_fs_name::<GenericFilePath>()?;
        ListenerOptions::new()
            .name(name)
            .reclaim_name(false)
            .create_sync()
    }

    #[cfg(windows)]
    {
        use interprocess::local_socket::{prelude::*, GenericNamespaced, ListenerOptions};
        use interprocess::os::windows::local_socket::ListenerOptionsExt as _;

        let name = path.to_string_lossy().to_string();
        let name = name.to_ns_name::<GenericNamespaced>()?;
        let listener = ListenerOptions::new()
            .name(name)
            .reclaim_name(false)
            .security_descriptor(crate::platform::local_server_security_descriptor()?)
            .create_sync()?;
        fs::write(path, windows_socket_marker())?;
        Ok(listener)
    }
}

/// A socket's place, held until its listener is bound. Of two servers that start at once
/// the second would otherwise take the first one's new socket for a dead one and remove it.
#[must_use = "the place is held until the listener is bound"]
#[derive(Debug)]
pub(crate) struct SocketPlace(#[allow(dead_code)] Option<fs::File>);

/// Any program of this user can hold the place and never give it back. Nobody waits longer.
#[cfg(unix)]
const PLACE_WAIT: std::time::Duration = std::time::Duration::from_secs(5);

/// Why this process went on without its place. Said once, and not waited for twice.
static WITHOUT_PLACE: std::sync::Mutex<Option<String>> = std::sync::Mutex::new(None);

/// What to tell of a place that was not had, once.
pub(crate) fn take_without_place() -> Option<String> {
    WITHOUT_PLACE.lock().ok()?.take()
}

/// How a line of the log says it.
pub(crate) const WITHOUT_PLACE_MARK: &str = "the place of the sockets is held by another program";

impl SocketPlace {
    /// Ends early when `served` says that somebody serves there.
    #[cfg(unix)]
    fn held(dir: &Path, served: impl Fn() -> bool) -> Self {
        static WAITED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
        use std::sync::atomic::Ordering;

        // A system that can not lock a folder starts as before.
        let Some((file, dir)) = lock_dir(dir) else {
            return Self(None);
        };
        let wait = if WAITED.load(Ordering::Relaxed) {
            std::time::Duration::ZERO
        } else {
            PLACE_WAIT
        };
        let began = std::time::Instant::now();
        loop {
            match file.try_lock() {
                Ok(()) => return Self(Some(file)),
                Err(fs::TryLockError::Error(_)) => return Self(None),
                Err(fs::TryLockError::WouldBlock) => {}
            }
            if served() {
                return Self(None);
            }
            if began.elapsed() >= wait {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(20));
        }
        if !WAITED.swap(true, Ordering::Relaxed) {
            let who = holders(&dir);
            let said = format!(
                "{WITHOUT_PLACE_MARK} ({who}), the start went on without it: {}",
                dir.display()
            );
            tracing::warn!("{said}");
            eprintln!("{}: {said}", crate::fork_identity::PRODUCT_NAME);
            if let Ok(mut place) = WITHOUT_PLACE.lock() {
                *place = Some(said);
            }
        }
        Self(None)
    }

    #[cfg(not(unix))]
    fn held(_dir: &Path, _served: impl Fn() -> bool) -> Self {
        Self(None)
    }
}

/// The folder to lock. Not one that others can open, as /tmp: they could hold it.
#[cfg(unix)]
fn lock_dir(dir: &Path) -> Option<(fs::File, std::path::PathBuf)> {
    use std::os::unix::fs::{DirBuilderExt, MetadataExt, PermissionsExt};

    // A link is not followed, and what was looked at is what is locked.
    let mine = |dir: &Path| {
        let file = open_no_link(dir, libc::O_DIRECTORY).ok()?;
        let meta = file.metadata().ok()?;
        // SAFETY: geteuid has no preconditions.
        (meta.uid() == unsafe { libc::geteuid() }).then_some((file, meta.mode() & 0o077 == 0))
    };
    if let Some((file, true)) = mine(dir) {
        return Some((file, dir.to_owned()));
    }
    let own = crate::config::config_dir().join("places");
    fs::create_dir_all(own.parent()?).ok()?;
    let _ = fs::DirBuilder::new().mode(0o700).create(&own);
    let (file, is_private) = mine(&own)?;
    if !is_private {
        file.set_permissions(fs::Permissions::from_mode(0o700))
            .ok()?;
    }
    Some((file, own))
}

/// Opens what is there and nothing it links to, and never waits for a reader of a pipe.
#[cfg(unix)]
fn open_no_link(path: &Path, flags: i32) -> io::Result<fs::File> {
    use std::os::unix::fs::OpenOptionsExt;

    fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK | flags)
        .open(path)
}

/// A lock that is tried for at most `PLACE_WAIT`. Nothing when it was not had, which is
/// said in words, with who holds it.
#[cfg(unix)]
pub(crate) fn locked_for_a_start(path: &Path, done: impl Fn() -> bool) -> Option<fs::File> {
    use std::os::unix::fs::OpenOptionsExt;

    let opened = fs::OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .mode(0o600)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(path);
    let why = match opened {
        Ok(file) => {
            let began = std::time::Instant::now();
            loop {
                match file.try_lock() {
                    Ok(()) => return Some(file),
                    Err(fs::TryLockError::Error(err)) => break err.to_string(),
                    Err(fs::TryLockError::WouldBlock) if done() => return None,
                    Err(fs::TryLockError::WouldBlock) if began.elapsed() >= PLACE_WAIT => {
                        break format!("held by {}", holders(path));
                    }
                    Err(fs::TryLockError::WouldBlock) => {
                        std::thread::sleep(std::time::Duration::from_millis(20));
                    }
                }
            }
        }
        Err(err) => err.to_string(),
    };
    eprintln!(
        "{}: the lock of the start is not to be had ({why}), the start goes on without it: {}",
        crate::fork_identity::PRODUCT_NAME,
        path.display()
    );
    None
}

#[cfg(unix)]
fn holders(path: &Path) -> String {
    match crate::platform::holders_of_folder(path).as_slice() {
        [] => "a program that is not known".to_owned(),
        [pid] => format!("process {pid}"),
        several => format!("one of the processes {several:?}"),
    }
}

/// Who has a socket. Nobody is only said when every process was looked at that could.
#[cfg(unix)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Holder {
    Process(u32),
    Nobody,
    /// The system does not say. Then nothing is moved and nothing is taken.
    Unknown,
}

/// Whoever has one of these sockets bound, also one that takes no connection.
#[cfg(unix)]
pub(crate) fn socket_holder(paths: &[std::path::PathBuf]) -> Holder {
    #[cfg(debug_assertions)]
    if std::env::var_os("ORCHESTRATOR_RT_TEST_HOLDER_UNKNOWN").is_some() {
        return Holder::Unknown;
    }
    let seen = crate::platform::socket_holder(paths);
    if seen == Holder::Nobody && !paths.iter().all(|path| can_be_told(path)) {
        return Holder::Unknown;
    }
    seen
}

/// Not of another user's file, a link, which leads to a place that was not looked at, or
/// what is behind a closed folder.
#[cfg(unix)]
fn can_be_told(path: &Path) -> bool {
    use std::os::unix::fs::{FileTypeExt, MetadataExt};

    match fs::symlink_metadata(path) {
        // SAFETY: geteuid has no preconditions.
        Ok(meta) => meta.uid() == unsafe { libc::geteuid() } && meta.file_type().is_socket(),
        Err(err) => matches!(
            err.kind(),
            io::ErrorKind::NotFound | io::ErrorKind::NotADirectory
        ),
    }
}

#[cfg(unix)]
impl Holder {
    /// For a start: whoever has the socket, or may have it as far as can be told. Without
    /// the file there is nothing to take, so only a process counts then.
    pub(crate) fn that_may_live(socket: &Path) -> Option<Self> {
        match holder_of(socket) {
            Self::Nobody => None,
            Self::Unknown if fs::symlink_metadata(socket).is_err() => None,
            holder => Some(holder),
        }
    }
}

#[cfg(unix)]
pub(crate) fn holder_of(socket: &Path) -> Holder {
    socket_holder(&[socket.to_owned()])
}

/// What a file names, when that process lives and started when it says.
#[cfg(unix)]
pub(crate) fn recorded_process(path: &Path) -> Option<u32> {
    use std::io::Read;

    let mut text = String::new();
    open_no_link(path, 0)
        .ok()?
        .take(64)
        .read_to_string(&mut text)
        .ok()?;
    let (pid, start) = text.trim().split_once(' ')?;
    let (pid, start) = (pid.parse().ok()?, start.parse::<u64>().ok()?);
    (crate::platform::process_start_token(pid) == Some(start)).then_some(pid)
}

pub(crate) fn prepare_socket_path(
    path: &Path,
    busy_message: impl FnOnce(&Path) -> String,
) -> io::Result<SocketPlace> {
    let parent = path.parent().unwrap_or_else(|| Path::new(""));
    fs::create_dir_all(parent)?;
    let place = SocketPlace::held(parent, || connect_local_stream(path).is_ok());

    if !path.exists() {
        return Ok(place);
    }

    match connect_local_stream(path) {
        Ok(_) => {
            return Err(io::Error::new(io::ErrorKind::AddrInUse, busy_message(path)));
        }
        Err(err) if stale_socket_connect_error(err.kind()) => {}
        Err(err) => return Err(err),
    }
    // Refused is no proof: one that stands with a full queue refuses too.
    #[cfg(unix)]
    match holder_of(path) {
        Holder::Process(pid) if pid != std::process::id() => {
            return Err(io::Error::new(
                io::ErrorKind::AddrInUse,
                format!(
                    "{}, process {pid} has it and does not answer",
                    busy_message(path)
                ),
            ));
        }
        Holder::Unknown => {
            return Err(io::Error::other(format!(
                "the system does not say who has the socket {}, so it was not taken",
                path.display()
            )));
        }
        Holder::Process(_) | Holder::Nobody => {}
    }

    if let Err(err) = fs::remove_file(path) {
        if err.kind() != io::ErrorKind::NotFound {
            return Err(err);
        }
    }

    Ok(place)
}

fn stale_socket_connect_error(kind: io::ErrorKind) -> bool {
    matches!(
        kind,
        io::ErrorKind::ConnectionRefused | io::ErrorKind::NotFound
    ) || (cfg!(windows) && matches!(kind, io::ErrorKind::TimedOut | io::ErrorKind::WouldBlock))
}

pub(crate) fn local_stream_peer_closed(stream: &mut LocalStream) -> io::Result<bool> {
    probe_stream_closed(stream)
}

pub(crate) fn set_local_stream_polling(stream: &mut LocalStream, enabled: bool) -> io::Result<()> {
    #[cfg(unix)]
    {
        stream.set_nonblocking(enabled)
    }

    #[cfg(windows)]
    {
        let _ = (stream, enabled);
        Ok(())
    }
}

/// Binds a listener for private terminal traffic. Unix callers restrict the
/// socket file after binding; Windows must set the named-pipe DACL at creation.
pub(crate) fn bind_private_local_listener(path: &Path) -> io::Result<PrivateLocalListener> {
    #[cfg(unix)]
    {
        bind_local_listener(path)
    }

    #[cfg(windows)]
    {
        let listener = PrivateLocalListener::bind(path)?;
        fs::write(path, windows_socket_marker())?;
        Ok(listener)
    }
}

pub(crate) fn poll_local_stream_read(
    stream: &mut LocalStream,
    buf: &mut [u8],
) -> io::Result<LocalStreamRead> {
    match poll_local_stream_read_count(stream, buf)? {
        LocalStreamReadCount::Data(read) => {
            let _ = read;
            Ok(LocalStreamRead::Data)
        }
        LocalStreamReadCount::Pending => Ok(LocalStreamRead::Pending),
        LocalStreamReadCount::Closed => Ok(LocalStreamRead::Closed),
    }
}

pub(crate) fn poll_local_stream_read_count(
    stream: &mut LocalStream,
    buf: &mut [u8],
) -> io::Result<LocalStreamReadCount> {
    #[cfg(unix)]
    {
        match stream.read(buf) {
            Ok(0) => Ok(LocalStreamReadCount::Closed),
            Ok(read) => Ok(LocalStreamReadCount::Data(read)),
            Err(err) if err.kind() == io::ErrorKind::WouldBlock => {
                Ok(LocalStreamReadCount::Pending)
            }
            Err(err) => Err(err),
        }
    }

    #[cfg(windows)]
    {
        match windows_named_pipe_available(stream)? {
            None => Ok(LocalStreamReadCount::Closed),
            Some(0) => Ok(LocalStreamReadCount::Pending),
            Some(_) => match stream.read(buf) {
                Ok(0) => Ok(LocalStreamReadCount::Closed),
                Ok(read) => Ok(LocalStreamReadCount::Data(read)),
                Err(err) if is_connection_closed_error(&err) => Ok(LocalStreamReadCount::Closed),
                Err(err) => Err(err),
            },
        }
    }
}

#[cfg(unix)]
fn probe_stream_closed(stream: &mut LocalStream) -> io::Result<bool> {
    stream.set_nonblocking(true)?;
    let mut probe = [0u8; 1];
    let status = match stream.read(&mut probe) {
        Ok(0) => Ok(true),
        Ok(_) => Ok(true),
        Err(err)
            if matches!(
                err.kind(),
                io::ErrorKind::WouldBlock | io::ErrorKind::Interrupted
            ) =>
        {
            Ok(false)
        }
        Err(err) if is_connection_closed_error(&err) => Ok(true),
        Err(err) => Err(err),
    };
    stream.set_nonblocking(false)?;
    status
}

#[cfg(windows)]
fn probe_stream_closed(stream: &mut LocalStream) -> io::Result<bool> {
    Ok(windows_named_pipe_available(stream)?.is_none())
}

#[cfg(windows)]
fn windows_named_pipe_available(stream: &mut LocalStream) -> io::Result<Option<u32>> {
    use std::os::windows::io::{AsHandle, AsRawHandle};

    let LocalStream::NamedPipe(pipe) = stream;
    let mut available = 0;
    let ok = unsafe {
        windows_sys::Win32::System::Pipes::PeekNamedPipe(
            pipe.as_handle().as_raw_handle(),
            std::ptr::null_mut(),
            0,
            std::ptr::null_mut(),
            &mut available,
            std::ptr::null_mut(),
        )
    };
    if ok != 0 {
        return Ok(Some(available));
    }

    let err = io::Error::last_os_error();
    if is_connection_closed_error(&err) || windows_named_pipe_closed_error(&err) {
        return Ok(None);
    }
    Err(err)
}

pub(crate) fn is_connection_closed_error(err: &io::Error) -> bool {
    matches!(
        err.kind(),
        io::ErrorKind::BrokenPipe
            | io::ErrorKind::ConnectionAborted
            | io::ErrorKind::ConnectionReset
            | io::ErrorKind::NotConnected
            | io::ErrorKind::UnexpectedEof
            | io::ErrorKind::WriteZero
    )
}

#[cfg(windows)]
fn windows_named_pipe_closed_error(err: &io::Error) -> bool {
    matches!(err.raw_os_error(), Some(6 | 109 | 232 | 233))
}

pub(crate) fn socket_file_identity(path: &Path) -> io::Result<SocketFileIdentity> {
    #[cfg(windows)]
    {
        Ok(SocketFileIdentity {
            marker: fs::read(path)?,
        })
    }

    #[cfg(unix)]
    {
        let metadata = fs::metadata(path)?;
        Ok(SocketFileIdentity {
            dev: metadata.dev(),
            ino: metadata.ino(),
        })
    }
}

pub(crate) fn remove_socket_file_if_owned(
    path: &Path,
    identity: &SocketFileIdentity,
) -> io::Result<()> {
    let current = match socket_file_identity(path) {
        Ok(current) => current,
        Err(err) if err.kind() == io::ErrorKind::NotFound => return Ok(()),
        Err(err) => return Err(err),
    };

    if current != *identity {
        return Ok(());
    }

    match fs::remove_file(path) {
        Ok(()) => Ok(()),
        Err(err) if err.kind() == io::ErrorKind::NotFound => Ok(()),
        Err(err) => Err(err),
    }
}

#[cfg(windows)]
fn windows_socket_marker() -> String {
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|duration| duration.as_nanos())
        .unwrap_or(0);
    format!("{}:{now}", std::process::id())
}

#[cfg(unix)]
pub(crate) fn restrict_socket_permissions(path: &Path, mode: u32) -> io::Result<()> {
    let mut permissions = fs::metadata(path)?.permissions();
    permissions.set_mode(mode);
    fs::set_permissions(path, permissions)
}

#[cfg(windows)]
pub(crate) fn restrict_socket_permissions(_path: &Path, _mode: u32) -> io::Result<()> {
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    /// The cases of the app's UnixSocket.holder.
    #[cfg(target_os = "macos")]
    #[test]
    fn who_has_a_socket_is_the_kernels_word() {
        let dir = std::path::PathBuf::from(format!("/tmp/oh-{}", std::process::id()));
        fs::create_dir(&dir).unwrap();
        let socket = dir.join("s");
        // It is bound and takes nobody.
        let mut other = std::process::Command::new("perl")
            .args(["-e", "use Socket; socket(S, PF_UNIX, SOCK_STREAM, 0); bind(S, sockaddr_un($ARGV[0])); $| = 1; print 'up'; sleep 60"])
            .arg(&socket)
            .stdout(std::process::Stdio::piped())
            .spawn()
            .unwrap();
        let mut up = [0; 2];
        io::Read::read_exact(other.stdout.as_mut().unwrap(), &mut up).unwrap();
        assert!(connect_local_stream(&socket).is_err());
        let it = Holder::Process(other.id());
        assert_eq!(holder_of(&socket), it);
        assert_eq!(
            holder_of(Path::new(&format!("/private{}", socket.display()))),
            it
        );
        assert_eq!(socket_holder(&[dir.join("x"), socket.clone()]), it);
        // One that is not there, another user's, a link, and what is in a closed folder.
        assert_eq!(holder_of(&dir.join("sx")), Holder::Nobody);
        assert_eq!(holder_of(Path::new("/var/run/syslog")), Holder::Unknown);
        assert_eq!(holder_of(Path::new("/var/root/x")), Holder::Unknown);
        std::os::unix::fs::symlink(dir.join("nowhere"), dir.join("link")).unwrap();
        assert_eq!(holder_of(&dir.join("link")), Holder::Unknown);
        std::os::unix::fs::symlink(&socket, dir.join("to")).unwrap();
        assert_eq!(holder_of(&dir.join("to")), it, "a link to it is it");
        // By a folder that is a link.
        std::os::unix::fs::symlink(&dir, dir.join("by")).unwrap();
        assert_eq!(holder_of(&dir.join("by/s")), it);
        // What is unknown of one is unknown of all, and never taken.
        assert_eq!(
            socket_holder(&[dir.join("sx"), dir.join("link")]),
            Holder::Unknown
        );
        other.kill().unwrap();
        other.wait().unwrap();
        assert_eq!(holder_of(&socket), Holder::Nobody);
        drop(prepare_socket_path(&socket, |_| "busy".into()).unwrap());
        assert!(!socket.exists(), "what a dead one left is taken");
        fs::remove_dir_all(&dir).unwrap();
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn the_list_of_processes_is_complete_however_long() {
        let all = crate::platform::pids_from(1).unwrap();
        assert!(all.len() > 16 && all.contains(&std::process::id()));
        let again = crate::platform::pids_from(1 << 16).unwrap();
        assert!(
            all.len().abs_diff(again.len()) < 100,
            "{} {}",
            all.len(),
            again.len()
        );
    }

    #[cfg(unix)]
    #[test]
    fn the_place_is_never_in_a_folder_of_everyone() {
        use std::os::unix::fs::PermissionsExt;

        // A bridge's socket may be there.
        let (_file, place) = lock_dir(Path::new("/tmp")).unwrap();
        assert_ne!(place, Path::new("/tmp"));
        let mode = fs::metadata(&place).unwrap().permissions().mode();
        assert_eq!(mode & 0o777, 0o700, "{}", place.display());
    }

    #[cfg(unix)]
    #[test]
    fn of_those_that_take_a_dead_socket_at_once_one_gets_it() {
        static NEXT: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
        for _ in 0..200 {
            let dir = std::env::temp_dir().join(format!(
                "op-{}-{}",
                std::process::id(),
                NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed)
            ));
            fs::create_dir_all(&dir).unwrap();
            let path = dir.join("s");
            drop(bind_local_listener(&path).unwrap());
            let start = std::sync::Barrier::new(8);
            let taken: Vec<_> = std::thread::scope(|scope| {
                let all: Vec<_> = (0..8)
                    .map(|_| {
                        scope.spawn(|| {
                            start.wait();
                            let _place = prepare_socket_path(&path, |_| "busy".into()).ok()?;
                            bind_local_listener(&path).ok()
                        })
                    })
                    .collect();
                all.into_iter()
                    .filter_map(|one| one.join().unwrap())
                    .collect()
            });
            let served = connect_local_stream(&path).is_ok();
            let count = taken.len();
            fs::remove_file(&path).unwrap();
            fs::remove_dir(&dir).unwrap();
            assert!(served && count == 1, "{count} have it, served {served}");
        }
    }

    #[cfg(windows)]
    use interprocess::local_socket::traits::Listener as _;
    #[cfg(windows)]
    use std::path::PathBuf;

    #[test]
    fn stale_socket_connect_errors_keep_unix_would_block_strict() {
        assert!(stale_socket_connect_error(io::ErrorKind::ConnectionRefused));
        assert!(stale_socket_connect_error(io::ErrorKind::NotFound));
        assert_eq!(
            stale_socket_connect_error(io::ErrorKind::TimedOut),
            cfg!(windows)
        );
        assert_eq!(
            stale_socket_connect_error(io::ErrorKind::WouldBlock),
            cfg!(windows)
        );
    }

    #[cfg(windows)]
    #[test]
    fn private_named_pipe_transfers_surface_bursts_without_waiting_for_peer() {
        use interprocess::local_socket::traits::Stream as _;
        use std::io::Write as _;

        let path = temp_socket_marker_path("private-pipe");
        let _ = fs::remove_file(&path);
        let listener = bind_private_local_listener(&path).unwrap();
        listener
            .set_nonblocking(interprocess::local_socket::ListenerNonblockingMode::Accept)
            .unwrap();
        assert_eq!(
            listener.accept().unwrap_err().kind(),
            io::ErrorKind::WouldBlock
        );
        let mut client = connect_local_stream(&path).unwrap();
        let mut server = listener.accept().unwrap();
        server.set_nonblocking(true).unwrap();
        client.set_nonblocking(true).unwrap();

        // A screen update must fit before the peer's next poll in either direction.
        let payload = vec![b'x'; 48 * 1024];
        let mut received = vec![0; payload.len()];
        assert_eq!(server.write(&payload).unwrap(), payload.len());
        client.read_exact(&mut received).unwrap();
        assert_eq!(received, payload);
        assert_eq!(client.write(&payload).unwrap(), payload.len());
        server.read_exact(&mut received).unwrap();
        assert_eq!(received, payload);

        drop(client);
        drop(server);
        drop(listener);
        let _ = fs::remove_file(path);
    }

    #[cfg(windows)]
    #[test]
    fn remove_socket_file_if_owned_compares_windows_marker_contents() {
        let path = temp_socket_marker_path("same-len-marker");
        let _ = fs::remove_file(&path);

        fs::write(&path, b"marker-aa").expect("write first marker");
        let identity = socket_file_identity(&path).expect("read first identity");
        fs::write(&path, b"marker-bb").expect("replace with same-length marker");

        remove_socket_file_if_owned(&path, &identity).expect("remove owned marker");

        assert!(path.exists(), "same-length replacement marker must survive");

        let _ = fs::remove_file(&path);
    }

    #[cfg(windows)]
    #[test]
    fn idle_named_pipe_peer_is_not_treated_as_closed() {
        let path = temp_socket_marker_path("idle-pipe");
        let listener = bind_local_listener(&path).unwrap();
        let _client = connect_local_stream(&path).unwrap();
        let mut server = listener.accept().unwrap();

        assert!(!local_stream_peer_closed(&mut server).unwrap());

        let _ = fs::remove_file(path);
    }

    #[cfg(windows)]
    #[test]
    fn disconnected_named_pipe_peer_is_treated_as_closed() {
        let path = temp_socket_marker_path("disconnected-pipe");
        let listener = bind_local_listener(&path).unwrap();
        let client = connect_local_stream(&path).unwrap();
        let mut server = listener.accept().unwrap();

        drop(client);

        assert!(local_stream_peer_closed(&mut server).unwrap());

        let _ = fs::remove_file(path);
    }

    #[cfg(windows)]
    fn temp_socket_marker_path(name: &str) -> PathBuf {
        std::env::temp_dir().join(format!("orch-{name}-{}.sock", std::process::id()))
    }
}
