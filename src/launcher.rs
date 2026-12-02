//! Plain `orchestrator`: ends the old runtimes of this user, starts a fresh server
//! with master in pane one, and hands it the previous session's handoff.

use std::io;
use std::path::Path;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

use crate::fork_identity::{COMMAND_NAME, PRODUCT_NAME};
use crate::ipc::Holder;
use crate::runtime_teardown::{self, RuntimeSockets};

/// Private daemon-start hint: the argv of pane one, as a JSON array.
pub(crate) const STARTUP_COMMAND_ENV_VAR: &str = "ORCHESTRATOR_RT_STARTUP_COMMAND";

const FALLBACK_MASTER_COMMAND: &str = "claude";
/// An interactive shell reads the user's startup files, which can be slow.
const SHELL_PROBE_TIMEOUT: Duration = Duration::from_secs(15);
/// The user may need to answer a trust or login dialog before master is ready.
const PICKUP_TIMEOUT: Duration = Duration::from_secs(30 * 60);
const PICKUP_POLL: Duration = Duration::from_millis(500);
const PROMPT_TIMEOUT: Duration = Duration::from_secs(60);
const TEARDOWN_LOG: &str = "orchestrator-teardown.log";
const PICKUP_LOG: &str = "orchestrator-pickup.log";

/// Whether this process runs in a pane of a current or legacy runtime. The
/// legacy marker is gone by now, so `main` recorded it before dropping it.
fn inside_pane() -> bool {
    inside_pane_for(
        std::env::var(crate::ORCHESTRATOR_RT_ENV_VAR)
            .ok()
            .as_deref(),
        crate::fork_identity::started_inside_legacy_runtime(),
    )
}

fn inside_pane_for(marker: Option<&str>, legacy: bool) -> bool {
    legacy || marker == Some(crate::ORCHESTRATOR_RT_ENV_VALUE)
}

fn refusal() -> io::Error {
    io::Error::new(
        io::ErrorKind::PermissionDenied,
        format!(
            "this shell runs inside a runtime of {PRODUCT_NAME}, and plain `{COMMAND_NAME}` would kill it.\n\
             Use /teardown in master to hand off and close this runtime, or run `{COMMAND_NAME}` from a terminal outside it."
        ),
    )
}

/// Whether this is a plain `orchestrator`, which ends every runtime of the user.
/// Naming one, through a session or a socket, keeps the attach or create
/// behavior and never kills. Inside a pane a plain `orchestrator` is refused.
pub(crate) fn plain_launch(args: &[String]) -> io::Result<bool> {
    if args.len() != 1 || crate::session::explicit_session_requested() {
        return Ok(false);
    }
    if inside_pane() {
        return Err(refusal());
    }
    Ok(!selects_one_runtime())
}

fn selects_one_runtime() -> bool {
    crate::session::active_name().is_some()
        || [
            crate::api::SOCKET_PATH_ENV_VAR,
            crate::server::socket_paths::CLIENT_SOCKET_PATH_ENV_VAR,
        ]
        .iter()
        .any(|name| std::env::var_os(name).is_some())
}

/// Every place a runtime of this user may listen.
fn all_runtimes() -> Vec<RuntimeSockets> {
    let config = crate::config::config_dir();
    let mut runtimes = runtime_teardown::runtimes_under(&config, crate::old_name::socket_stem());
    if let Some((dir, stem)) = crate::old_name::other_place(&config) {
        runtimes.extend(runtime_teardown::runtimes_under(&dir, stem));
    }
    if let Some(legacy) = crate::fork_identity::legacy_config_dir(&config) {
        runtimes.extend(runtime_teardown::runtimes_under(
            &legacy,
            crate::fork_identity::LEGACY_APP_DIR_NAME,
        ));
    }
    runtimes
}

fn active_runtime() -> RuntimeSockets {
    RuntimeSockets {
        api: crate::session::active_api_socket_path(),
        client: crate::server::socket_paths::client_socket_path(),
    }
}

pub(crate) fn fresh_start(config: &crate::config::Config) -> io::Result<()> {
    // A terminal that cannot show the new runtime must not end the old one.
    crate::platform::terminal_grid_size().map_err(|err| {
        io::Error::new(
            err.kind(),
            format!("cannot start without a usable terminal: {err}; run inside a terminal"),
        )
    })?;
    let data_dir = crate::session::data_dir();
    std::fs::create_dir_all(&data_dir)?;
    // Two launches at once would otherwise end each other's fresh server.
    let lock = crate::ipc::locked_for_a_start(&data_dir.join("orchestrator-launch.lock"), || false);

    let mut old = runtime_teardown::collect(&all_runtimes(), |note| eprintln!("{note}"))?;
    // The environment can be cleared, the process tree cannot.
    if old.owner_of(std::process::id())?.is_some() {
        return Err(refusal());
    }
    // One that lives and takes no connection can not be ended like the others, and a new
    // one beside it would take its sockets.
    for runtime in all_runtimes() {
        if let Some(holder) = Holder::that_may_live(&runtime.api) {
            let refuses = |socket| runtime_teardown::server_identity(socket).is_err();
            if refuses(&runtime.api) && refuses(&runtime.client) {
                return Err(crate::server::autodetect::silent_server(holder));
            }
        }
    }
    old.protect(std::process::id());
    let startup = master_argv(&config.master_command, config.agents.bypasses());

    if !old.is_empty() {
        eprintln!(
            "{PRODUCT_NAME}: stopping the old runtime ({} processes)",
            old.len()
        );
        let outcome = runtime_teardown::terminate(&mut old, runtime_teardown::DEFAULT_GRACE)?;
        if !outcome.survivors.is_empty() {
            eprintln!("{PRODUCT_NAME}: {outcome}");
        }
    }
    set_old_session_aside(&data_dir)?;
    let skill = crate::handoff::ensure_teardown_skill();
    if let Err(err) = skill {
        eprintln!("{PRODUCT_NAME}: could not install the teardown skill: {err}");
    }

    start_server(startup, &data_dir)?;
    drop(lock);
    crate::client::run_client()
}

/// Starts the server for the desktop app, which has no terminal. Unlike a
/// plain launch it ends nothing: a running runtime is left as it is, and a
/// saved session is restored instead of set aside.
fn start() -> io::Result<i32> {
    let data_dir = crate::session::data_dir();
    std::fs::create_dir_all(&data_dir)?;
    let runtime = active_runtime();
    let _lock = crate::ipc::locked_for_a_start(&data_dir.join("orchestrator-launch.lock"), || {
        runtime_teardown::request(&runtime.api, "ping", serde_json::json!({}))
            .is_ok_and(|result| result["type"] == "pong")
    });
    match found(&runtime)? {
        Found::Serves => {
            println!("running");
            return Ok(0);
        }
        // It lives, so nothing failed and nothing is started beside it.
        Found::Silent(holder) => {
            println!("not answering yet");
            let why = crate::server::autodetect::silent_server(holder);
            eprintln!("{PRODUCT_NAME}: {why}.");
            return Ok(0);
        }
        Found::Nothing => {}
    }
    let startup = if data_dir.join("session.json").exists() {
        None
    } else {
        let config = crate::config::Config::load().config;
        master_argv(&config.master_command, config.agents.bypasses())
    };
    start_server(startup, &data_dir)?;
    println!("started");
    Ok(0)
}

fn start_server(startup: Option<Vec<String>>, data_dir: &Path) -> io::Result<()> {
    match &startup {
        Some(argv) => std::env::set_var(STARTUP_COMMAND_ENV_VAR, serde_json::to_string(argv)?),
        None => std::env::remove_var(STARTUP_COMMAND_ENV_VAR),
    }
    let started = crate::server::autodetect::start_server_and_wait();
    std::env::remove_var(STARTUP_COMMAND_ENV_VAR);
    started?;

    if startup.is_some() {
        match crate::handoff::latest() {
            Ok(Some(_)) => {
                if let Err(err) = spawn_worker(&["pickup"], &data_dir.join(PICKUP_LOG)) {
                    eprintln!("{PRODUCT_NAME}: could not deliver the handoff: {err}");
                }
            }
            Ok(None) => {}
            Err(err) => eprintln!("{PRODUCT_NAME}: could not read the handoff: {err}"),
        }
    }
    Ok(())
}

/// A saved session would bring the old panes and agents back. It stays next
/// to the new one, so the last layout is not lost.
fn set_old_session_aside(data_dir: &Path) -> io::Result<()> {
    for name in ["session", "session-history"] {
        let saved = data_dir.join(format!("{name}.json"));
        let aside = data_dir.join(format!("{name}.previous.json"));
        match std::fs::rename(&saved, &aside) {
            Err(err) if err.kind() != io::ErrorKind::NotFound => return Err(err),
            _ => {}
        }
    }
    Ok(())
}

/// What pane one runs: the master command in the user's interactive shell, so
/// shell functions resolve, then a shell so the pane outlives master.
fn master_argv(command: &str, bypass: bool) -> Option<Vec<String>> {
    let shell = std::env::var("SHELL")
        .ok()
        .filter(|shell| !shell.trim().is_empty())
        .unwrap_or_else(|| "/bin/sh".to_string());
    let command = command.trim();
    if command.is_empty() {
        return None;
    }
    let command = match probe_word(command) {
        Some(word) if !shell_knows(&shell, word) => FALLBACK_MASTER_COMMAND,
        _ => command,
    };
    let command = crate::agent_bypass::command_line(command, bypass);
    Some(vec![
        shell.clone(),
        "-ic".to_string(),
        format!("{command}; exec {} -i", shell_word(&shell)),
    ])
}

/// The word to look up, or None for a command line that is not a plain call.
fn probe_word(command: &str) -> Option<&str> {
    let word = command.split_whitespace().next()?;
    word.chars()
        .all(|c| c.is_ascii_alphanumeric() || "._/~+-".contains(c))
        .then_some(word)
}

fn shell_word(value: &str) -> String {
    if value
        .chars()
        .all(|c| c.is_ascii_alphanumeric() || "._/+-".contains(c))
    {
        return value.to_string();
    }
    format!("'{}'", value.replace('\'', r"'\''"))
}

/// Whether the user's interactive shell finds `word` as a program, alias or
/// function. A shell that cannot answer in time counts as yes, so a slow
/// startup file does not replace the configured command.
fn shell_knows(shell: &str, word: &str) -> bool {
    let mut command = Command::new(shell);
    command
        .arg("-ic")
        .arg(format!("command -v {word}"))
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    // Its own session keeps an interactive shell off this terminal.
    crate::platform::detach_server_daemon_command(&mut command);
    let Ok(mut child) = command.spawn() else {
        return false;
    };
    let deadline = Instant::now() + SHELL_PROBE_TIMEOUT;
    while Instant::now() < deadline {
        match child.try_wait() {
            Ok(Some(status)) => return status.success(),
            Ok(None) => std::thread::sleep(Duration::from_millis(20)),
            Err(_) => return true,
        }
    }
    let _ = child.kill();
    let _ = child.wait();
    true
}

/// Runs `orchestrator runtime <args>` in its own session, outliving this process.
fn spawn_worker(args: &[&str], log: &Path) -> io::Result<u32> {
    let log = std::fs::File::create(log)?;
    let mut command = Command::new(std::env::current_exe()?);
    command
        .arg("runtime")
        .args(args)
        .stdin(Stdio::null())
        .stdout(log.try_clone()?)
        .stderr(log);
    // Session options reach the worker as the socket they resolved to.
    command
        .env(crate::api::SOCKET_PATH_ENV_VAR, active_runtime().api)
        .env_remove(crate::session::SESSION_ENV_VAR);
    crate::platform::detach_server_daemon_command(&mut command);
    command.spawn().map(|child| child.id())
}

const USAGE: &str = "usage: orchestrator runtime teardown [--grace SECONDS] [--foreground]";

/// The hidden `orchestrator runtime` commands.
pub(crate) fn run_runtime_command(args: &[String]) -> io::Result<i32> {
    match args.split_first() {
        Some((command, rest)) if command == "teardown" => match parse_teardown(rest) {
            Some(options) => teardown(options),
            None => {
                eprintln!("{USAGE}");
                Ok(2)
            }
        },
        Some((command, [])) if command == "pickup" => pickup(),
        Some((command, [])) if command == "start" => start().or_else(|err| {
            // The app shows this to the person.
            eprintln!("{PRODUCT_NAME}: {err}");
            Ok(1)
        }),
        _ => {
            eprintln!("{USAGE}");
            Ok(2)
        }
    }
}

#[derive(Debug, PartialEq, Eq)]
struct TeardownOptions {
    grace: Duration,
    foreground: bool,
    worker: bool,
}

fn parse_teardown(args: &[String]) -> Option<TeardownOptions> {
    let mut options = TeardownOptions {
        grace: runtime_teardown::DEFAULT_GRACE,
        foreground: false,
        worker: false,
    };
    let mut args = args.iter();
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--foreground" => options.foreground = true,
            "--worker" => options.worker = true,
            "--grace" => {
                let seconds: u64 = args.next()?.parse().ok().filter(|it| *it <= 3600)?;
                options.grace = Duration::from_secs(seconds);
            }
            _ => return None,
        }
    }
    Some(options)
}

fn teardown(options: TeardownOptions) -> io::Result<i32> {
    let runtime = active_runtime();
    if !is_runtime(&runtime)? {
        println!(
            "no {PRODUCT_NAME} runtime is running at {}",
            runtime.api.display()
        );
        return Ok(0);
    }
    let mut processes =
        runtime_teardown::collect(std::slice::from_ref(&runtime), |note| eprintln!("{note}"))?;

    if !options.foreground && !options.worker {
        let log = runtime.api.with_file_name(TEARDOWN_LOG);
        let grace = options.grace.as_secs().to_string();
        let pid = spawn_worker(&["teardown", "--worker", "--grace", &grace], &log)?;
        println!(
            "stopping the {PRODUCT_NAME} runtime ({} processes) from process {pid}, log: {}",
            processes.len(),
            log.display()
        );
        return Ok(0);
    }
    // A worker is meant to descend from the runtime it ends.
    if !options.worker && processes.owner_of(std::process::id())?.is_some() {
        eprintln!("this process is part of the runtime, run it without --foreground");
        return Ok(1);
    }
    processes.protect(std::process::id());
    let outcome = runtime_teardown::terminate(&mut processes, options.grace)?;
    println!("{outcome}");
    Ok(i32::from(!outcome.survivors.is_empty()))
}

enum Found {
    Serves,
    /// One that lives, or of which it can not be told, and that did not answer in all the
    /// time a start has.
    Silent(Holder),
    /// Nothing that lives, as far as it can be proven.
    Nothing,
}

/// What is at the place of a runtime. One that does not answer is asked again for as long
/// as a start may take.
fn found(runtime: &RuntimeSockets) -> io::Result<Found> {
    let began = Instant::now();
    let (mut told, mut gone) = (false, 0);
    loop {
        let mut unknown = false;
        let pid = match runtime_teardown::request(&runtime.api, "ping", serde_json::json!({})) {
            Ok(result) if result["type"] == "pong" => return Ok(Found::Serves),
            Err(err)
                if matches!(
                    err.kind(),
                    io::ErrorKind::NotFound | io::ErrorKind::ConnectionRefused
                ) =>
            {
                // Refused is also what one says that is stopped, once enough wait for it.
                let owner = match Holder::that_may_live(&runtime.api) {
                    Some(Holder::Process(pid)) => Some(pid),
                    Some(_) => {
                        unknown = true;
                        None
                    }
                    None => None,
                };
                let client = runtime_teardown::server_identity(&runtime.client).ok();
                match (owner, client) {
                    (None, None) if !unknown => return Ok(Found::Nothing),
                    (None, None) => None,
                    (Some(pid), _) | (None, Some((pid, _)))
                        if err.kind() == io::ErrorKind::NotFound =>
                    {
                        gone += 1;
                        // It may be between its two sockets, or at its end.
                        if gone >= 4 {
                            return Err(io::Error::other(format!(
                                "a runtime is there but its API socket {} is gone. It is process {pid}, its log is {}. Nothing was ended. `{COMMAND_NAME} attach` still shows it",
                                runtime.api.display(),
                                crate::server::autodetect::server_log().display()
                            )));
                        }
                        Some(pid)
                    }
                    (Some(pid), _) | (None, Some((pid, _))) => Some(pid),
                }
            }
            answer => {
                let late = answer.as_ref().is_err_and(|err| is_late(err));
                // What will not change by waiting: a path that can not be a socket, a
                // folder that is closed.
                let lasting = answer.as_ref().err().filter(|err| {
                    matches!(
                        err.kind(),
                        io::ErrorKind::InvalidInput
                            | io::ErrorKind::PermissionDenied
                            | io::ErrorKind::NotADirectory
                            | io::ErrorKind::InvalidFilename
                    )
                });
                let cannot = |why: &dyn std::fmt::Display| {
                    io::Error::other(format!(
                        "{} can not be asked ({why}). Nothing was ended and nothing was started",
                        runtime.api.display()
                    ))
                };
                if let Some(err) = lasting {
                    return Err(cannot(err));
                }
                match runtime_teardown::server_identity(&runtime.api) {
                    Ok((pid, _)) if all_runtimes().contains(runtime) || late => Some(pid),
                    Ok(_) => {
                        return Err(io::Error::other(format!(
                        "{} does not answer as a runtime of {PRODUCT_NAME} does, leaving it alone",
                        runtime.api.display()
                    )))
                    }
                    // It ended or stopped taking connections meanwhile.
                    Err(err) => {
                        if began.elapsed() >= crate::server::autodetect::ready_timeout() {
                            return Err(cannot(&err));
                        }
                        std::thread::sleep(Duration::from_millis(100));
                        continue;
                    }
                }
            }
        };
        if began.elapsed() >= crate::server::autodetect::ready_timeout() {
            return Ok(Found::Silent(pid.map_or(Holder::Unknown, Holder::Process)));
        }
        if !told && began.elapsed() >= Duration::from_secs(3) {
            told = true;
            match pid {
                Some(pid) => {
                    eprintln!(
                        "{PRODUCT_NAME}: waiting for the runtime that is there (process {pid})"
                    )
                }
                None => eprintln!("{PRODUCT_NAME}: waiting for what may be there"),
            }
        }
        std::thread::sleep(Duration::from_millis(500));
    }
}

fn is_late(err: &io::Error) -> bool {
    matches!(
        err.kind(),
        io::ErrorKind::TimedOut | io::ErrorKind::WouldBlock
    )
}

/// A socket override can point at any program's socket. Only one that answers
/// like a runtime is ended. The configured location needs no such proof, so a
/// hung server can still be replaced.
fn is_runtime(runtime: &RuntimeSockets) -> io::Result<bool> {
    match runtime_teardown::request(&runtime.api, "ping", serde_json::json!({})) {
        Ok(result) if result["type"] == "pong" => Ok(true),
        Err(err)
            if matches!(
                err.kind(),
                io::ErrorKind::NotFound | io::ErrorKind::ConnectionRefused
            ) =>
        {
            // Its API socket can be gone, as by a cleaner of old files, and the server
            // still be there behind the other one.
            Ok(all_runtimes().contains(runtime)
                && runtime_teardown::server_identity(&runtime.client).is_ok())
        }
        _ if all_runtimes().contains(runtime) => Ok(true),
        _ => Err(io::Error::other(format!(
            "{} does not answer as a runtime of {PRODUCT_NAME} does, leaving it alone",
            runtime.api.display()
        ))),
    }
}

/// Waits for master, hands it the newest handoff and marks that one used.
fn pickup() -> io::Result<i32> {
    let api = active_runtime().api;
    let server = runtime_teardown::server_identity(&api)?;
    let Some(path) = crate::handoff::latest()? else {
        println!("there is no handoff to deliver");
        return Ok(0);
    };
    let readable = crate::handoff::readable(&path)?;
    let deadline = Instant::now() + PICKUP_TIMEOUT;
    let mut ready_polls = 0;
    while Instant::now() < deadline {
        std::thread::sleep(PICKUP_POLL);
        if runtime_teardown::server_identity(&api).ok() != Some(server) {
            println!("the runtime is gone, the handoff stays for the next one");
            return Ok(1);
        }
        let Some((pane, ready)) = master_state(&api) else {
            ready_polls = 0;
            continue;
        };
        ready_polls = if ready { ready_polls + 1 } else { 0 };
        // A starting program can look idle for a moment.
        if ready_polls < 3 {
            continue;
        }
        let prompt = serde_json::json!({ "target": pane, "text": handoff_prompt(&readable) });
        match runtime_teardown::request_within(&api, "agent.prompt", prompt, PROMPT_TIMEOUT) {
            Ok(_) => {
                match crate::handoff::consume(&path)? {
                    crate::handoff::Consumed::Used(used) => {
                        println!("master accepted the handoff, now {}", used.display())
                    }
                    crate::handoff::Consumed::AlreadyUsed => {
                        println!("master accepted the handoff, which was already marked used")
                    }
                }
                return Ok(0);
            }
            // Only a refusal from the server starts with its error code. A
            // socket timeout has no such text and may have been typed.
            Err(err)
                if err.kind() == io::ErrorKind::WouldBlock
                    && err.to_string().starts_with("agent_") =>
            {
                println!("master is not ready: {err}");
                ready_polls = 0;
            }
            // It may or may not have been typed. Asking twice is worse.
            Err(err) => {
                println!("no answer to the handoff prompt ({err}), it stays unused");
                return Ok(1);
            }
        }
    }
    println!("master did not become ready, the handoff stays unused");
    Ok(1)
}

fn handoff_prompt(path: &Path) -> String {
    format!(
        "Read the handoff from the previous session at {}, summarize it for me in a few lines, then continue with its next step.",
        path.display()
    )
}

/// The first pane of the first tab, and whether its agent waits for input.
fn master_state(api: &Path) -> Option<(String, bool)> {
    let snapshot =
        runtime_teardown::request(api, "session.snapshot", serde_json::json!({})).ok()?;
    let pane = master_pane(&snapshot["snapshot"])?;
    let agent =
        runtime_teardown::request(api, "agent.get", serde_json::json!({ "target": pane })).ok()?;
    let agent = &agent["agent"];
    let ready = matches!(agent["agent_status"].as_str(), Some("idle" | "done"))
        && agent["launch_pending"].as_bool() != Some(true);
    Some((pane, ready))
}

fn master_pane(snapshot: &serde_json::Value) -> Option<String> {
    let workspace = snapshot["workspaces"].as_array()?.first()?["workspace_id"].as_str()?;
    let tab = snapshot["tabs"]
        .as_array()?
        .iter()
        .find(|tab| tab["workspace_id"] == workspace)?["tab_id"]
        .as_str()?;
    let pane = snapshot["panes"]
        .as_array()?
        .iter()
        .find(|pane| pane["tab_id"] == tab)?;
    pane["pane_id"].as_str().map(str::to_string)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn args(args: &[&str]) -> Vec<String> {
        args.iter().map(|arg| arg.to_string()).collect()
    }

    #[test]
    fn both_current_and_legacy_panes_are_recognized() {
        assert!(inside_pane_for(
            Some(crate::ORCHESTRATOR_RT_ENV_VALUE),
            false
        ));
        assert!(inside_pane_for(None, true));
        assert!(!inside_pane_for(None, false));
    }

    #[test]
    fn the_orchestrator_honors_the_setting() {
        // The shell finds no such word, so the fallback runs, with the setting.
        let on = master_argv("claude", true).unwrap().join(" ");
        let off = master_argv("claude", false).unwrap().join(" ");
        assert!(on.contains("claude --dangerously-skip-permissions; exec"));
        assert!(!off.contains("--dangerously"));
        assert!(master_argv("", true).is_none());
    }

    #[test]
    fn the_refusal_points_to_teardown() {
        assert!(refusal().to_string().contains("/teardown"));
    }

    #[test]
    fn only_plain_calls_are_looked_up() {
        assert_eq!(probe_word("ccd"), Some("ccd"));
        assert_eq!(probe_word("claude --resume"), Some("claude"));
        assert_eq!(probe_word("FOO=1 ccd"), None);
        assert_eq!(probe_word("$(x)"), None);
    }

    #[test]
    fn a_shell_path_with_spaces_is_quoted() {
        assert_eq!(shell_word("/bin/zsh"), "/bin/zsh");
        assert_eq!(shell_word("/a b/it's"), r"'/a b/it'\''s'");
    }

    #[test]
    fn unknown_commands_are_not_known_to_the_shell() {
        assert!(shell_knows("/bin/sh", "cd"));
        assert!(!shell_knows("/bin/sh", "no-such-command-anywhere"));
    }

    #[test]
    fn teardown_options_are_parsed() {
        let options = parse_teardown(&args(&["--grace", "7", "--foreground"])).unwrap();
        assert_eq!(options.grace, Duration::from_secs(7));
        assert!(options.foreground && !options.worker);
        for bad in [
            &["--grace"][..],
            &["--grace", "-1"],
            &["--grace", "x"],
            &["all"],
        ] {
            assert_eq!(parse_teardown(&args(bad)), None);
        }
    }

    #[test]
    fn the_saved_session_is_kept_aside() {
        let dir = std::env::temp_dir().join(format!("launcher-aside-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("session.json"), "old").unwrap();
        set_old_session_aside(&dir).unwrap();
        set_old_session_aside(&dir).unwrap();
        let aside = std::fs::read_to_string(dir.join("session.previous.json")).unwrap();
        let gone = !dir.join("session.json").exists();
        std::fs::remove_dir_all(&dir).unwrap();
        assert_eq!((aside.as_str(), gone), ("old", true));
    }

    #[test]
    fn master_is_the_first_pane_of_the_first_tab() {
        let snapshot = serde_json::json!({
            "workspaces": [{ "workspace_id": "w2" }, { "workspace_id": "w1" }],
            "tabs": [
                { "workspace_id": "w1", "tab_id": "w1:t1" },
                { "workspace_id": "w2", "tab_id": "w2:t1" },
            ],
            "panes": [
                { "tab_id": "w1:t1", "pane_id": "w1:p1" },
                { "tab_id": "w2:t1", "pane_id": "w2:p1" },
            ],
        });
        assert_eq!(master_pane(&snapshot).as_deref(), Some("w2:p1"));
    }
}
