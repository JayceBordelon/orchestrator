//! Auto-detect launch behavior for the `orchestrator` command.
//!
//! When the user runs `orchestrator` with no subcommand:
//! 1. Check if a server is already listening on the client socket
//! 2. If no server → spawn one as a background daemon → wait for socket readiness (up to 30s)
//! 3. Attach as a client to the server

use std::io;
use std::path::Path;
use std::path::PathBuf;
use std::process::Command;
use std::time::Duration;

use tracing::info;

use super::socket_paths::client_socket_path;

/// Maximum time to wait for the server's client socket to become ready
/// after spawning the server process. macOS looks through a new binary before its first
/// start (XProtect), one after the other: 0.4 s for one of 24 MB alone, 8 s were measured
/// while others were new too. As long as a handoff waits.
pub(crate) const SERVER_READY_TIMEOUT: Duration = Duration::from_secs(30);

pub(crate) fn ready_timeout() -> Duration {
    // A test of one that never answers need not take all of it.
    #[cfg(debug_assertions)]
    if let Some(ms) = std::env::var("ORCHESTRATOR_RT_TEST_READY_MS")
        .ok()
        .and_then(|text| text.parse().ok())
    {
        return Duration::from_millis(ms);
    }
    SERVER_READY_TIMEOUT
}

/// After this the person is told that it goes on.
const SERVER_SLOW_AFTER: Duration = Duration::from_secs(3);

/// Poll interval when waiting for the server socket to appear.
const SOCKET_POLL_INTERVAL: Duration = Duration::from_millis(50);

/// Timeout for checking the stable JSON API before attaching to the binary protocol socket.
const STATUS_REQUEST_TIMEOUT: Duration = Duration::from_secs(2);

/// Private daemon-start hint used to seed a fresh headless server from the
/// directory where the user ran `orchestrator`.
pub(crate) const STARTUP_CWD_ENV_VAR: &str = "ORCHESTRATOR_RT_STARTUP_CWD";

// ---------------------------------------------------------------------------
// Server detection
// ---------------------------------------------------------------------------

/// Checks whether an Orchestrator server is currently listening on the client socket.
///
/// This works by attempting to connect to the client socket. If the connection
/// succeeds, a server is running. If the socket file doesn't exist or the
/// connection is refused, no server is running. Stale sockets (from a crashed
/// server) are detected because connect returns `ConnectionRefused`
/// when nobody is listening.
#[allow(dead_code)] // Public API for external use and testing
pub fn is_server_listening() -> io::Result<bool> {
    is_server_listening_at(&client_socket_path())
}

/// Checks whether an Orchestrator server is listening at a specific socket path.
fn is_server_listening_at(socket_path: &Path) -> io::Result<bool> {
    #[cfg(windows)]
    {
        match crate::platform::probe_local_server(socket_path) {
            Ok(()) => Ok(true),
            Err(err)
                if matches!(
                    err.kind(),
                    io::ErrorKind::NotFound | io::ErrorKind::ConnectionRefused
                ) =>
            {
                Ok(false)
            }
            Err(err) => Err(err),
        }
    }

    #[cfg(not(windows))]
    {
        if !socket_path.exists() {
            return Ok(false);
        }

        Ok(match crate::ipc::connect_local_stream(socket_path) {
            Ok(_) => {
                // Server is listening. Close the test connection immediately.
                // The server's handshake handler will time out on this connection
                // since we don't send a handshake, which is fine.
                true
            }
            Err(err)
                if matches!(
                    err.kind(),
                    io::ErrorKind::ConnectionRefused | io::ErrorKind::TimedOut
                ) =>
            {
                // Socket file exists but nobody is listening — stale socket.
                false
            }
            Err(err) if err.kind() == io::ErrorKind::NotFound => {
                // Socket file disappeared between exists() and connect().
                false
            }
            Err(err) => {
                // Other errors (permission denied, etc.) — assume not listening.
                tracing::warn!(err = %err, "unexpected error checking server socket");
                false
            }
        })
    }
}

fn read_server_status() -> io::Result<Option<crate::api::RuntimeStatus>> {
    crate::api::read_runtime_status_at(&crate::api::socket_path(), STATUS_REQUEST_TIMEOUT)
}

#[cfg(windows)]
fn client_protocol_accepts_hello(socket_path: &Path) -> io::Result<bool> {
    if !socket_path.exists() {
        return Ok(false);
    }

    let mut stream = match crate::ipc::connect_local_stream(socket_path) {
        Ok(stream) => stream,
        Err(err)
            if matches!(
                err.kind(),
                io::ErrorKind::ConnectionRefused
                    | io::ErrorKind::NotFound
                    | io::ErrorKind::TimedOut
                    | io::ErrorKind::WouldBlock
            ) =>
        {
            return Ok(false);
        }
        Err(err) => return Err(err),
    };

    let hello = crate::protocol::ClientMessage::TerminalHello {
        version: crate::protocol::PROTOCOL_VERSION,
        cols: 80,
        rows: 24,
        cell_width_px: 0,
        cell_height_px: 0,
        pixel_mouse: false,
    };

    match crate::protocol::write_message(&mut stream, &hello) {
        Ok(()) => Ok(true),
        Err(crate::protocol::FramingError::Io(err))
            if matches!(
                err.kind(),
                io::ErrorKind::ConnectionRefused
                    | io::ErrorKind::NotFound
                    | io::ErrorKind::TimedOut
                    | io::ErrorKind::WouldBlock
                    | io::ErrorKind::BrokenPipe
                    | io::ErrorKind::ConnectionReset
            ) =>
        {
            Ok(false)
        }
        Err(err) => Err(io::Error::other(err.to_string())),
    }
}

fn validate_running_server_compatibility(saved_federation: bool) -> io::Result<()> {
    let Some(status) = read_server_status()? else {
        return Err(io::Error::other(format!(
            "an Orchestrator server is listening, but its status API is unavailable.\n\n{}\nIf that fails, stop the old server process manually.",
            crate::session::active_restart_after_update_guidance()
        )));
    };

    let capabilities = status.capabilities.as_ref();
    let endpoint_generation =
        capabilities.and_then(|capabilities| capabilities.endpoint_protocol_generation);
    let surface_interest = capabilities.is_some_and(|capabilities| capabilities.surface_interest);
    if endpoint_generation == Some(crate::protocol::endpoint::ENDPOINT_PROTOCOL_GENERATION)
        && (!saved_federation || surface_interest)
    {
        return Ok(());
    }

    let requirement = if saved_federation && !surface_interest {
        "saved SSH machines require surface lifecycle support"
    } else {
        "the stable endpoint generation is incompatible"
    };
    Err(io::Error::other(format!(
        "This session needs one final server update before Orchestrator can attach ({requirement}).\n\nserver: v{} endpoint generation {}\nclient: v{} endpoint generation {}\n\n{}",
        status.version.as_deref().unwrap_or("unknown"),
        endpoint_generation
            .map(|value| value.to_string())
            .unwrap_or_else(|| "unavailable".to_string()),
        crate::build_info::version(),
        crate::protocol::endpoint::ENDPOINT_PROTOCOL_GENERATION,
        crate::session::active_restart_after_update_guidance()
    )))
}

// ---------------------------------------------------------------------------
// Server spawning
// ---------------------------------------------------------------------------

/// Spawns the Orchestrator server as a background daemon process.
///
/// The server process is fully detached:
/// - Runs in its own session (setsid) so it survives the client exiting
/// - Stdin/stdout/stderr are redirected to /dev/null
/// - Inherits relevant environment variables (`XDG_CONFIG_HOME`, `ORCHESTRATOR_RT_SESSION`,
///   socket overrides, etc.), except inherited socket overrides are cleared when
///   this CLI invocation explicitly selected a session.
///
/// Returns what is needed to see whether it goes on.
pub fn spawn_server_daemon() -> io::Result<StartedServer> {
    let exe = std::env::current_exe().map_err(|err| {
        io::Error::new(
            err.kind(),
            format!("failed to determine Orchestrator executable path: {err}"),
        )
    })?;

    info!(exe = %exe.display(), "spawning server daemon");

    let mut command = build_server_daemon_command(exe);
    let mut started = StartedServer::new();
    command.env(STARTED_PID_ENV_VAR, &started.pid_file);

    let pid =
        crate::platform::launch_server_daemon_command(&mut command).map_err(|err: io::Error| {
            io::Error::new(
                err.kind(),
                format!("failed to spawn Orchestrator server: {err}"),
            )
        })?;
    info!(pid, "server daemon spawned");
    started.pid = Some(pid).filter(|pid| *pid != 0);

    Ok(started)
}

/// Where a started server writes its process id, as launchd does not say it.
pub(crate) const STARTED_PID_ENV_VAR: &str = "ORCHESTRATOR_RT_STARTED_PID";

/// A server that was started and is not known to serve yet.
pub struct StartedServer {
    pid: Option<u32>,
    pid_file: PathBuf,
    /// How long its log was before.
    log_from: u64,
}

impl StartedServer {
    fn new() -> Self {
        let dir = crate::session::data_dir();
        let _ = std::fs::create_dir_all(&dir);
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default();
        Self {
            pid: None,
            pid_file: dir.join(format!("started-{}-{}", std::process::id(), now.as_nanos())),
            log_from: std::fs::metadata(server_log()).map_or(0, |meta| meta.len()),
        }
    }

    /// Whether its process is known and there no more.
    fn ended(&mut self) -> bool {
        // Believed when that process was seen to live since the time it says.
        #[cfg(unix)]
        if self.pid.is_none() {
            self.pid = crate::ipc::recorded_process(&self.pid_file);
        }
        #[cfg(unix)]
        if let Some(pid) = self.pid.and_then(|pid| libc::pid_t::try_from(pid).ok()) {
            // SAFETY: the first takes the end of a child of this process, the other asks.
            return unsafe {
                libc::waitpid(pid, std::ptr::null_mut(), libc::WNOHANG) == pid
                    || libc::kill(pid, 0) != 0
                        && io::Error::last_os_error().raw_os_error() == Some(libc::ESRCH)
            };
        }
        false
    }

    /// The last lines that came to the log since.
    fn said(&self, most: usize) -> Vec<String> {
        let text = std::fs::read(server_log()).unwrap_or_default();
        // A log that was begun anew is shorter.
        let from = usize::try_from(self.log_from).unwrap_or(0);
        let text = String::from_utf8_lossy(text.get(from..).unwrap_or(&text)).into_owned();
        let lines: Vec<String> = crate::secrets::masked(&text)
            .lines()
            .map(|line| {
                line.chars()
                    .filter(|ch| !ch.is_control())
                    .take(300)
                    .collect()
            })
            .collect();
        lines[lines.len().saturating_sub(most)..].to_vec()
    }
}

impl Drop for StartedServer {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.pid_file);
    }
}

pub(crate) fn server_log() -> PathBuf {
    crate::session::data_dir().join("orchestrator-server.log")
}

/// Says who this server is to who started it. Panes do not inherit it.
pub(crate) fn tell_started_pid() {
    let Some(file) = std::env::var_os(STARTED_PID_ENV_VAR) else {
        return;
    };
    std::env::remove_var(STARTED_PID_ENV_VAR);
    let _ = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(file)
        .and_then(|mut file| {
            let pid = std::process::id();
            let start = crate::platform::process_start_token(pid).unwrap_or_default();
            io::Write::write_all(&mut file, format!("{pid} {start}").as_bytes())
        });
    TOLD.store(true, std::sync::atomic::Ordering::Relaxed);
}

static TOLD: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

/// Before a server ends while it starts: who started it must have seen it live.
pub(crate) fn let_the_starter_see() {
    if TOLD.load(std::sync::atomic::Ordering::Relaxed) {
        std::thread::sleep(SOCKET_POLL_INTERVAL * 6);
    }
}

fn build_server_daemon_command(exe: PathBuf) -> Command {
    let mut command = Command::new(&exe);
    command
        .arg("server")
        // Redirect stdio to /dev/null
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null());
    crate::platform::detach_server_daemon_command(&mut command);

    match std::env::current_dir() {
        Ok(cwd) => {
            command.env(STARTUP_CWD_ENV_VAR, cwd);
        }
        Err(_) => {
            command.env_remove(STARTUP_CWD_ENV_VAR);
        }
    }

    if crate::session::explicit_session_requested() {
        command
            .env_remove(crate::api::SOCKET_PATH_ENV_VAR)
            .env_remove("ORCHESTRATOR_RT_CLIENT_SOCKET_PATH");
    }

    command
}

// ---------------------------------------------------------------------------
// Socket readiness
// ---------------------------------------------------------------------------

/// Waits for the server's client socket to become ready for connections.
///
/// Polls the socket path at regular intervals until a connection succeeds
/// or the timeout elapses. Returns an error if the server doesn't become
/// ready within the timeout.
#[cfg(test)]
pub fn wait_for_server_socket(socket_path: &Path, timeout: Duration) -> io::Result<()> {
    wait_for_started(None, socket_path, timeout)
}

/// Like it, and ends as soon as the started server has.
pub fn wait_for_started(
    mut started: Option<StartedServer>,
    socket_path: &Path,
    timeout: Duration,
) -> io::Result<()> {
    let began = std::time::Instant::now();
    let mut told = false;

    while began.elapsed() < timeout {
        if !told && began.elapsed() >= SERVER_SLOW_AFTER {
            told = true;
            eprintln!(
                "{}: the server is still starting. The first start of a new version takes longer.",
                crate::fork_identity::PRODUCT_NAME
            );
        }
        #[cfg(windows)]
        if client_protocol_accepts_hello(socket_path)? {
            info!(path = %socket_path.display(), "server client protocol ready");
            return Ok(());
        }

        #[cfg(not(windows))]
        if is_server_listening_at(socket_path)? {
            info!(path = %socket_path.display(), "server socket ready");
            if let Some(started) = &started {
                let without = started.said(200);
                let without = without
                    .iter()
                    .find_map(|line| Some(&line[line.find(crate::ipc::WITHOUT_PLACE_MARK)?..]));
                if let Some(said) = without {
                    eprintln!("{}: {said}", crate::fork_identity::PRODUCT_NAME);
                }
            }
            return Ok(());
        }
        // Another one may have come to serve, so it is asked for once more.
        #[cfg(not(windows))]
        if let Some(started) = started.as_mut() {
            if started.ended() && !is_server_listening_at(socket_path)? {
                let said = started.said(5);
                return Err(io::Error::other(format!(
                    "the server ended while it started. The end of its log:\n{}",
                    if said.is_empty() {
                        "(nothing)".to_owned()
                    } else {
                        said.join("\n")
                    }
                )));
            }
        }
        std::thread::sleep(SOCKET_POLL_INTERVAL);
    }

    Err(io::Error::new(
        io::ErrorKind::TimedOut,
        format!(
            "server did not become ready within {}s (socket: {}). The background server may still be starting. Try `orchestrator attach`, or check {}",
            timeout.as_secs(),
            socket_path.display(),
            crate::session::data_dir().join("orchestrator-server.log").display()
        ),
    ))
}

// ---------------------------------------------------------------------------
// Auto-detect launch
// ---------------------------------------------------------------------------

/// Performs auto-detect launch: check for server, spawn if needed, then
/// attach as a thin client.
///
/// This is the entry point called from `main.rs` when the user runs `orchestrator`
/// without a subcommand.
///
/// Flow:
/// 1. Check if a server is listening on the client socket
/// 2. If no server → spawn server daemon → wait for socket readiness
/// 3. Run the thin client (which connects to the server)
pub fn auto_detect_launch(saved_federation: bool) -> io::Result<()> {
    // The client requires terminal geometry before it can attach. Reject an
    // unusable terminal before socket lookup creates directories or starts a daemon.
    crate::platform::terminal_grid_size().map_err(|err| {
        io::Error::new(
            err.kind(),
            format!("cannot attach without a usable terminal: {err}; run inside a terminal"),
        )
    })?;
    let socket_path = client_socket_path();
    info!(path = %socket_path.display(), "auto-detect launch starting");

    let startup = is_server_listening().and_then(|listening| {
        if listening {
            info!("server already running, attaching as client");
            if saved_federation {
                Ok(())
            } else {
                validate_running_server_compatibility(false)
            }
        } else {
            #[cfg(unix)]
            if let Some(holder) = crate::ipc::Holder::that_may_live(&crate::api::socket_path()) {
                return Err(silent_server(holder));
            }
            info!("no server running, spawning server daemon");
            spawn_server_daemon().and_then(|started| {
                wait_for_started(Some(started), &socket_path, SERVER_READY_TIMEOUT)
            })
        }
    });
    if let Err(error) = startup {
        if !saved_federation {
            return Err(error);
        }
        tracing::warn!(%error, "Local startup failed; keeping saved machines available");
    }

    // Now attach as a thin client.
    crate::client::run_client()
}

/// Rejoins the running runtime. Never starts or ends one.
pub fn attach_running(saved_federation: bool) -> io::Result<()> {
    crate::platform::terminal_grid_size().map_err(|err| {
        io::Error::new(
            err.kind(),
            format!("cannot attach without a usable terminal: {err}; run inside a terminal"),
        )
    })?;
    if !is_server_listening()? {
        return Err(io::Error::new(
            io::ErrorKind::NotFound,
            format!(
                "no {} runtime is running, run `{}` to start one",
                crate::fork_identity::PRODUCT_NAME,
                crate::fork_identity::COMMAND_NAME
            ),
        ));
    }
    if !saved_federation {
        validate_running_server_compatibility(false)?;
    }
    crate::client::run_client()
}

/// One that lives and takes no connection is not started over.
#[cfg(unix)]
pub(crate) fn silent_server(holder: crate::ipc::Holder) -> io::Error {
    let who = match holder {
        crate::ipc::Holder::Process(pid) => {
            format!("a runtime is there and does not answer yet. It is process {pid}")
        }
        _ => "the system does not say whether a runtime is there, and nothing answers yet".into(),
    };
    io::Error::new(
        io::ErrorKind::TimedOut,
        format!(
            "{who}, its log is {}. Nothing was ended and nothing was started",
            server_log().display()
        ),
    )
}

/// Starts the server daemon and waits until clients can connect.
#[cfg(unix)]
pub(crate) fn start_server_and_wait() -> io::Result<()> {
    let started = spawn_server_daemon()?;
    wait_for_started(Some(started), &client_socket_path(), SERVER_READY_TIMEOUT)
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

#[cfg(all(test, windows))]
mod windows_tests {
    use super::*;
    use interprocess::local_socket::{prelude::*, GenericNamespaced, ListenerOptions};
    use interprocess::os::windows::local_socket::ListenerOptionsExt as _;
    use interprocess::os::windows::security_descriptor::SecurityDescriptor;

    #[test]
    fn reachability_distinguishes_denied_silent_busy_and_absent_pipes() {
        let path = std::env::temp_dir().join(format!(
            "orchestrator-startup-probe-{}.sock",
            std::process::id()
        ));
        let name = path.to_string_lossy();
        let denied = ListenerOptions::new()
            .name(name.to_ns_name::<GenericNamespaced>().unwrap())
            .security_descriptor(
                SecurityDescriptor::deserialize(
                    &widestring::U16CString::from_str("D:P(A;;GA;;;SY)").unwrap(),
                )
                .unwrap(),
            )
            .create_sync()
            .unwrap();
        assert_eq!(
            is_server_listening_at(&path).unwrap_err().kind(),
            io::ErrorKind::PermissionDenied
        );
        drop(denied);
        // A real listener that never answers the status API is still present:
        // automatic startup must not replace it just because it is unresponsive.
        let silent = crate::ipc::bind_local_listener(&path).unwrap();
        assert!(is_server_listening_at(&path).unwrap());
        drop(silent);
        let busy = crate::ipc::bind_local_listener(&path).unwrap();
        let occupied = crate::ipc::connect_local_stream(&path).unwrap();
        let start_probe = || {
            let probe_path = path.clone();
            let (result_tx, result_rx) = std::sync::mpsc::channel();
            std::thread::spawn(move || {
                let _ = result_tx.send(is_server_listening_at(&probe_path));
            });
            result_rx
        };
        assert_eq!(
            start_probe()
                .recv_timeout(Duration::from_secs(5))
                .expect("an occupied pipe must not block startup")
                .unwrap_err()
                .kind(),
            io::ErrorKind::TimedOut
        );
        let retry = start_probe();
        assert!(matches!(
            retry.recv_timeout(Duration::from_millis(50)),
            Err(std::sync::mpsc::RecvTimeoutError::Timeout)
        ));
        let accepted = busy.accept().unwrap();
        assert!(retry.recv_timeout(Duration::from_secs(5)).unwrap().unwrap());
        drop(accepted);
        drop(occupied);
        drop(busy);
        assert!(!is_server_listening_at(&path).unwrap());
        std::fs::remove_file(path).unwrap();
    }
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use std::ffi::OsStr;
    use std::io::{BufRead, BufReader, Write};
    use std::os::unix::net::UnixListener;
    use std::sync::{Mutex, OnceLock};

    fn env_lock() -> &'static Mutex<()> {
        static LOCK: OnceLock<Mutex<()>> = OnceLock::new();
        LOCK.get_or_init(|| Mutex::new(()))
    }

    fn unique_test_dir(name: &str) -> std::path::PathBuf {
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        std::path::PathBuf::from(format!("/tmp/ha-{name}-{}-{nanos}", std::process::id()))
    }

    #[test]
    fn is_server_listening_returns_false_for_nonexistent_path() {
        let dir = unique_test_dir("nonexistent");
        let path = dir.join("s.sock");
        assert!(!is_server_listening_at(&path).unwrap());
    }

    #[test]
    fn server_daemon_command_clears_socket_overrides_for_explicit_session() {
        let _guard = env_lock().lock().unwrap();
        std::env::set_var(crate::api::SOCKET_PATH_ENV_VAR, "/tmp/inherited.sock");
        std::env::set_var(
            "ORCHESTRATOR_RT_CLIENT_SOCKET_PATH",
            "/tmp/inherited-client.sock",
        );
        std::env::remove_var(crate::session::SESSION_ENV_VAR);
        crate::session::clear_explicit_session_for_test();
        let args = vec![
            "orchestrator".to_string(),
            "--session".to_string(),
            "work".to_string(),
        ];
        crate::session::configure_from_args(&args).unwrap();

        let command = build_server_daemon_command(PathBuf::from("/tmp/build-test"));
        let envs: Vec<_> = command.get_envs().collect();

        assert!(envs.iter().any(|(key, value)| {
            *key == OsStr::new(crate::api::SOCKET_PATH_ENV_VAR) && value.is_none()
        }));
        assert!(envs.iter().any(|(key, value)| {
            *key == OsStr::new("ORCHESTRATOR_RT_CLIENT_SOCKET_PATH") && value.is_none()
        }));
        std::env::remove_var(crate::api::SOCKET_PATH_ENV_VAR);
        std::env::remove_var("ORCHESTRATOR_RT_CLIENT_SOCKET_PATH");
        std::env::remove_var(crate::session::SESSION_ENV_VAR);
        crate::session::clear_explicit_session_for_test();
    }

    #[test]
    fn server_daemon_command_passes_current_dir_as_startup_cwd() {
        let expected = std::env::current_dir().unwrap();
        let command = build_server_daemon_command(PathBuf::from("/tmp/build-test"));
        let envs: Vec<_> = command.get_envs().collect();

        assert!(envs.iter().any(|(key, value)| {
            *key == OsStr::new(STARTUP_CWD_ENV_VAR) && value == &Some(expected.as_os_str())
        }));
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn server_daemon_detach_creates_new_session() {
        let mut command = Command::new("sh");
        command.arg("-c").arg(
            r#"sid=$(ps -o sid= -p $$ | tr -d ' ')
test "$sid" = "$$"
"#,
        );
        crate::platform::detach_server_daemon_command(&mut command);

        let status = command.status().unwrap();
        assert!(
            status.success(),
            "detached server child should be its own session leader"
        );
    }

    #[test]
    fn is_server_listening_returns_true_for_live_socket() {
        let dir = unique_test_dir("live");
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("s.sock");

        let _listener = UnixListener::bind(&path).unwrap();
        assert!(is_server_listening_at(&path).unwrap());
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn is_server_listening_returns_false_for_stale_socket() {
        let dir = unique_test_dir("stale");
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("s.sock");

        // Create a socket and immediately drop the listener.
        // This leaves a stale socket file with nobody listening.
        {
            let _listener = UnixListener::bind(&path).unwrap();
        }

        // The socket file exists but nobody is listening.
        assert!(!is_server_listening_at(&path).unwrap());
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn is_server_listening_returns_false_when_listener_dropped() {
        let dir = unique_test_dir("dropped");
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("s.sock");

        // Bind and immediately drop the listener.
        drop(UnixListener::bind(&path).unwrap());

        // Socket is stale — should return false.
        assert!(!is_server_listening_at(&path).unwrap());

        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn a_process_of_a_file_is_believed_when_it_was_seen_to_live() {
        let mut started = StartedServer {
            pid: None,
            pid_file: std::env::temp_dir().join(format!("op-started-{}", std::process::id())),
            log_from: 0,
        };
        let mut child = Command::new("sleep").arg("30").spawn().unwrap();
        let token = crate::platform::process_start_token(child.id()).unwrap();
        let mut dead = Command::new("true").spawn().unwrap();
        let dead_pid = dead.id();
        dead.wait().unwrap();
        // Written by whoever was first.
        for text in [
            dead_pid.to_string(),
            format!("{dead_pid} 1"),
            format!("{} {}", child.id(), token + 1),
            String::new(),
        ] {
            std::fs::write(&started.pid_file, &text).unwrap();
            assert!(!started.ended() && started.pid.is_none(), "{text}");
        }
        std::fs::write(&started.pid_file, format!("{} {token}", child.id())).unwrap();
        assert!(!started.ended() && started.pid == Some(child.id()));
        child.kill().unwrap();
        child.wait().unwrap();
        assert!(started.ended());
    }

    #[test]
    fn wait_for_server_socket_succeeds_immediately() {
        let dir = unique_test_dir("wait-ok");
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("s.sock");

        let _listener = UnixListener::bind(&path).unwrap();

        // Should succeed immediately (socket is already ready).
        let result = wait_for_server_socket(&path, Duration::from_millis(100));
        assert!(result.is_ok());
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn wait_for_server_socket_times_out() {
        let dir = unique_test_dir("wait-timeout");
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("s.sock");

        // No listener — should time out.
        let result = wait_for_server_socket(&path, Duration::from_millis(50));
        assert!(result.is_err());
        assert_eq!(result.unwrap_err().kind(), io::ErrorKind::TimedOut);
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn wait_for_server_socket_succeeds_after_delay() {
        let dir = unique_test_dir("wait-delay");
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("s.sock");

        // Spawn a thread that will create the listener after a short delay.
        let path_clone = path.clone();
        std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(50));
            let _listener = UnixListener::bind(&path_clone).unwrap();
            // Keep the listener alive for a bit.
            std::thread::sleep(Duration::from_secs(1));
        });

        // Wait with a generous timeout — should succeed.
        let result = wait_for_server_socket(&path, Duration::from_secs(2));
        assert!(result.is_ok());
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn read_server_status_at_reads_ping_response() {
        let dir = unique_test_dir("status");
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("api.sock");
        let listener = UnixListener::bind(&path).unwrap();
        let handle = std::thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            let mut request = String::new();
            BufReader::new(stream.try_clone().unwrap())
                .read_line(&mut request)
                .unwrap();
            assert!(request.contains("ping"));
            stream
                .write_all(
                    b"{\"id\":\"autodetect:server:status\",\"result\":{\"type\":\"pong\",\"version\":\"0.5.5\",\"protocol\":2}}\n",
                )
                .unwrap();
            stream.flush().unwrap();
        });

        let status = crate::api::read_runtime_status_at(&path, Duration::from_millis(200))
            .unwrap()
            .unwrap();
        let _ = handle.join();
        assert_eq!(status.version.as_deref(), Some("0.5.5"));
        assert_eq!(status.protocol, Some(2));
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn validate_running_server_compatibility_fails_when_status_api_missing() {
        let _guard = env_lock().lock().unwrap();
        let dir = unique_test_dir("missing-api");
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("api.sock");
        std::env::set_var(crate::api::SOCKET_PATH_ENV_VAR, &path);

        let err = validate_running_server_compatibility(false).unwrap_err();

        assert!(
            err.to_string().contains("status API is unavailable"),
            "unexpected error: {err}"
        );
        std::env::remove_var(crate::api::SOCKET_PATH_ENV_VAR);
        let _ = std::fs::remove_dir_all(dir);
    }

    #[test]
    fn validate_running_server_compatibility_names_session_commands_for_protocol_mismatch() {
        let _guard = env_lock().lock().unwrap();
        let dir = unique_test_dir("named-protocol");
        std::env::set_var("XDG_CONFIG_HOME", &dir);
        std::env::set_var(crate::session::SESSION_ENV_VAR, "work");
        std::env::remove_var(crate::api::SOCKET_PATH_ENV_VAR);
        crate::session::clear_explicit_session_for_test();
        let path = crate::session::api_socket_path_for(Some("work"));
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        let listener = UnixListener::bind(&path).unwrap();
        let handle = std::thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            let mut request = String::new();
            BufReader::new(stream.try_clone().unwrap())
                .read_line(&mut request)
                .unwrap();
            assert!(request.contains("ping"));
            let body = format!(
                "{{\"id\":\"autodetect:server:status\",\"result\":{{\"type\":\"pong\",\"version\":\"0.5.5\",\"protocol\":{}}}}}\n",
                crate::protocol::PROTOCOL_VERSION + 1
            );
            stream.write_all(body.as_bytes()).unwrap();
            stream.flush().unwrap();
        });

        let err = validate_running_server_compatibility(false).unwrap_err();
        let message = err.to_string();

        let _ = handle.join();
        assert!(
            message.contains("Stop the old server to use the new version"),
            "unexpected error: {message}"
        );
        assert!(
            message.contains("Run `orchestrator session stop work`"),
            "unexpected error: {message}"
        );
        assert!(
            message.contains("then run `orchestrator session attach work` again"),
            "unexpected error: {message}"
        );
        std::env::remove_var("XDG_CONFIG_HOME");
        std::env::remove_var(crate::session::SESSION_ENV_VAR);
        std::env::remove_var(crate::api::SOCKET_PATH_ENV_VAR);
        crate::session::clear_explicit_session_for_test();
        let _ = std::fs::remove_dir_all(dir);
    }
}
