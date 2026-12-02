//! Plain launch, attach and runtime teardown on isolated temporary homes.
//!
//! Nothing here inherits the environment, so no test can reach a runtime of
//! the user who runs it.

#![cfg(any(target_os = "macos", target_os = "linux"))]

#[path = "support/place.rs"]
mod place;

use std::collections::BTreeSet;
use std::fs;
use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Output, Stdio};
use std::sync::atomic::{AtomicU32, Ordering};
use std::time::{Duration, Instant};

use portable_pty::{native_pty_system, CommandBuilder, PtySize};
use serde_json::{json, Value};

#[path = "support/relay.rs"]
mod relay;

const BIN: &str = env!("CARGO_BIN_EXE_orchestrator");
const NAME: &str = "orchestrator";
const WAIT: Duration = Duration::from_secs(30);

fn wait_until(what: &str, mut done: impl FnMut() -> bool) {
    let deadline = Instant::now() + WAIT;
    while Instant::now() < deadline {
        if done() {
            return;
        }
        std::thread::sleep(Duration::from_millis(50));
    }
    panic!("timed out waiting for {what}");
}

fn alive(pid: u32) -> bool {
    // A zombie is dead. Only `ps` tells them apart portably.
    let output = Command::new("ps")
        .args(["-o", "stat=", "-p", &pid.to_string()])
        .output()
        .unwrap();
    let state = String::from_utf8_lossy(&output.stdout);
    !state.trim().is_empty() && !state.trim().starts_with('Z')
}

/// One isolated user, with whatever runtimes it starts.
struct Home {
    dir: PathBuf,
    server_pids: BTreeSet<u32>,
    /// For servers that this test starts.
    server_env: Vec<(&'static str, &'static str)>,
    /// When each of them started, so a pid that was given anew is left alone.
    started: std::collections::BTreeMap<u32, String>,
}

fn started(pid: u32) -> Option<String> {
    let output = Command::new("ps")
        .args(["-o", "lstart=", "-p", &pid.to_string()])
        .output()
        .ok()?;
    let start = String::from_utf8_lossy(&output.stdout).trim().to_owned();
    (!start.is_empty()).then_some(start)
}

impl Home {
    fn new() -> Self {
        let dir = place::new("rl");
        fs::create_dir_all(dir.join("bin")).unwrap();
        fs::create_dir_all(dir.join("tmp")).unwrap();
        let home = Self {
            dir,
            server_pids: BTreeSet::new(),
            server_env: Vec::new(),
            started: Default::default(),
        };
        fs::create_dir_all(home.config_dir()).unwrap();
        fs::write(
            home.config_dir().join("config.toml"),
            "onboarding = false\n",
        )
        .unwrap();
        fs::write(home.file("relay.pl"), relay::RELAY).unwrap();
        home
    }

    fn config_dir(&self) -> PathBuf {
        let suffix = if cfg!(debug_assertions) { "-dev" } else { "" };
        self.dir.join(format!(".config/{NAME}{suffix}"))
    }

    fn data_dir(&self, session: Option<&str>) -> PathBuf {
        match session {
            Some(name) => self.config_dir().join("sessions").join(name),
            None => self.config_dir(),
        }
    }

    fn socket(&self, session: Option<&str>) -> PathBuf {
        self.data_dir(session).join(format!("{NAME}.sock"))
    }

    fn env(&self) -> Vec<(&'static str, String)> {
        let dir = self.dir.display();
        vec![
            ("HOME", dir.to_string()),
            ("PATH", format!("{dir}/bin:/usr/bin:/bin:/usr/sbin:/sbin")),
            ("TERM", "xterm-256color".into()),
            ("TMPDIR", format!("{dir}/tmp")),
            ("SHELL", "/bin/bash".into()),
            // Keeps the server out of the user's launchd domain.
            ("SSH_CONNECTION", "isolated-test".into()),
        ]
    }

    fn command(&self, args: &[&str]) -> Command {
        let mut command = Command::new(BIN);
        command
            .args(args)
            .env_clear()
            .envs(self.env())
            // A server that a command of this test starts ends with the test.
            .env("ORCHESTRATOR_RT_TEST_OWNER", std::process::id().to_string())
            .current_dir(&self.dir)
            .stdin(Stdio::null());
        command
    }

    fn run(&self, args: &[&str]) -> Output {
        self.command(args).output().unwrap()
    }

    fn start_server(&mut self, session: Option<&str>) -> u32 {
        self.start_server_with(session, &[])
    }

    fn start_server_with(&mut self, session: Option<&str>, extra: &[(&str, &str)]) -> u32 {
        let mut args = Vec::new();
        if let Some(name) = session {
            args.extend(["--session", name]);
        }
        args.push("server");
        let mut child = self
            .command(&args)
            // An agent that stands is woken at once, so a test can see it.
            .env("ORCHESTRATOR_RT_TASK_GRACE_MS", "1000")
            // What the test does itself counts as done by the person.
            .env(
                "ORCHESTRATOR_RT_TEST_PERSON",
                std::process::id().to_string(),
            )
            .env("ORCHESTRATOR_RT_TEST_OWNER", std::process::id().to_string())
            // No notification of a test is on anyone's screen.
            .env("ORCHESTRATOR_RT_TEST_NOTIFIED", self.file("notified"))
            .envs(extra.iter().copied())
            // On mains wherever the Mac is, so that nothing is left untested.
            .env("ORCHESTRATOR_RT_TEST_SOURCE", self.file("source"))
            .envs(self.server_env.iter().copied())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .unwrap();
        let pid = child.id();
        self.owns(pid);
        // Reap it whenever it ends.
        std::thread::spawn(move || child.wait());
        let socket = self.socket(session);
        wait_until("the server", || UnixStream::connect(&socket).is_ok());
        let client = socket.with_file_name(format!("{NAME}-client.sock"));
        wait_until("its other socket", || client.exists());
        pid
    }

    fn api(&self, session: Option<&str>, method: &str, params: Value) -> Value {
        let response = self.api_response(session, method, params);
        assert!(response.get("error").is_none(), "{method}: {response}");
        response["result"].clone()
    }

    /// What a process in the pane asks, see `relay`.
    fn api_in(&self, pane: &str, method: &str, params: Value) {
        let request = json!({ "id": "t", "method": method, "params": params });
        let response = relay::as_pane(&self.socket(None), pane, &request.to_string());
        assert!(response.get("error").is_none(), "{method}: {response}");
    }

    fn api_response(&self, session: Option<&str>, method: &str, params: Value) -> Value {
        let mut stream = UnixStream::connect(self.socket(session)).unwrap();
        let request = json!({ "id": "t", "method": method, "params": params });
        writeln!(stream, "{request}").unwrap();
        let mut line = String::new();
        BufReader::new(stream).read_line(&mut line).unwrap();
        serde_json::from_str(&line).unwrap()
    }

    /// Opens a workspace and returns its pane.
    fn open_pane(&self, session: Option<&str>) -> String {
        let created = self.api(
            session,
            "workspace.create",
            json!({ "cwd": self.dir, "focus": true }),
        );
        let workspace = created["workspace"]["workspace_id"].as_str().unwrap();
        let panes = self.api(session, "pane.list", json!({ "workspace_id": workspace }));
        panes["panes"][0]["pane_id"].as_str().unwrap().to_string()
    }

    fn pane_pid(&self, session: Option<&str>, pane: &str) -> u32 {
        let info = self.api(session, "pane.process_info", json!({ "pane_id": pane }));
        info["process_info"]["shell_pid"].as_u64().unwrap() as u32
    }

    fn type_line(&self, session: Option<&str>, pane: &str, line: &str) {
        self.api(
            session,
            "pane.send_input",
            json!({ "pane_id": pane, "text": line, "keys": ["Enter"] }),
        );
    }

    fn file(&self, name: &str) -> PathBuf {
        self.dir.join(name)
    }

    fn wait_for_pid_file(&self, name: &str) -> u32 {
        let path = self.file(name);
        let mut pid = 0;
        wait_until(name, || {
            pid = fs::read_to_string(&path)
                .ok()
                .and_then(|text| text.trim().parse().ok())
                .unwrap_or(0);
            pid != 0
        });
        pid
    }

    /// Fills a pane with processes that are hard to end and returns their pids.
    fn start_stubborn(&self, session: Option<&str>, pane: &str, tag: &str) -> Vec<u32> {
        let ignore = "$SIG{TERM}=$SIG{HUP}=$SIG{INT}='IGNORE';";
        let scripts = [
            // Ignores every polite signal.
            ("stubborn", format!("{ignore} &note; sleep 600;")),
            // Forked twice, so its parent is init, in its own process group.
            (
                "orphan",
                format!("exit if fork; setpgrp(0,0); exit if fork; {ignore} &note; sleep 600;"),
            ),
            // In its own session, below a live parent.
            (
                "session",
                format!(
                    "use POSIX; if (!fork) {{ POSIX::setsid(); {ignore} &note; sleep 600; }} wait;"
                ),
            ),
            // Stopped, so it acts on nothing until it is continued.
            ("stopped", "&note; kill 'STOP', $$; sleep 600;".to_string()),
        ];
        let mut names = Vec::new();
        for (kind, body) in scripts {
            let name = format!("{tag}-{kind}");
            let script = self.file(&format!("{name}.pl"));
            let pid_file = self.file(&name);
            fs::write(
                &script,
                format!(
                    "sub note {{ open F, '>', '{}'; print F $$; close F; }}\n{body}\n",
                    pid_file.display()
                ),
            )
            .unwrap();
            self.type_line(session, pane, &format!("perl {} &", script.display()));
            names.push(name);
        }
        names
            .iter()
            .map(|name| self.wait_for_pid_file(name))
            .collect()
    }

    fn terminal(&self, args: &[&str]) -> Terminal {
        self.terminal_with(args, &[])
    }

    fn terminal_with(&self, args: &[&str], extra: &[(&str, &str)]) -> Terminal {
        let pair = native_pty_system()
            .openpty(PtySize {
                rows: 30,
                cols: 100,
                pixel_width: 0,
                pixel_height: 0,
            })
            .unwrap();
        let mut command = CommandBuilder::new(BIN);
        command.env_clear();
        for (key, value) in self.env() {
            command.env(key, value);
        }
        command.env("ORCHESTRATOR_RT_TEST_OWNER", std::process::id().to_string());
        for (key, value) in extra {
            command.env(key, value);
        }
        for arg in args {
            command.arg(arg);
        }
        command.cwd(&self.dir);
        let child = pair.slave.spawn_command(command).unwrap();
        drop(pair.slave);
        let output = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let mut reader = pair.master.try_clone_reader().unwrap();
        let sink = output.clone();
        std::thread::spawn(move || {
            let mut buffer = [0; 4096];
            while let Ok(read @ 1..) = reader.read(&mut buffer) {
                sink.lock().unwrap().extend_from_slice(&buffer[..read]);
            }
        });
        Terminal {
            _master: pair.master,
            child,
            output,
        }
    }

    fn owns(&mut self, pid: u32) {
        self.server_pids.insert(pid);
        if let Some(start) = started(pid) {
            self.started.entry(pid).or_insert(start);
        }
    }

    /// Ends the servers of this home that the product's own teardown left, by their
    /// pids, and says which.
    fn left_servers(&self) -> Vec<u32> {
        let still = |pid: &u32| alive(*pid) && started(*pid) == self.started.get(pid).cloned();
        let deadline = Instant::now() + Duration::from_secs(5);
        while self.server_pids.iter().any(still) && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(50));
        }
        let left: Vec<u32> = self
            .server_pids
            .iter()
            .copied()
            .filter(|pid| still(pid))
            .collect();
        for pid in &left {
            // SAFETY: a server this home started, which has the start time of then.
            unsafe { libc::kill(*pid as libc::pid_t, libc::SIGKILL) };
        }
        left
    }

    fn server_log(&self) -> String {
        let log = fs::read_to_string(self.config_dir().join("orchestrator-server.log"));
        let log = log.unwrap_or_default();
        let lines: Vec<&str> = log.lines().collect();
        lines[lines.len().saturating_sub(20)..].join("\n")
    }

    fn server_pid(&self, session: Option<&str>) -> Option<u32> {
        let stream = UnixStream::connect(self.socket(session)).ok()?;
        peer_pid(&stream)
    }
}

impl Drop for Home {
    fn drop(&mut self) {
        // Only servers on this home's own sockets.
        for session in [None, Some("work")] {
            if let Some(pid) = self.server_pid(session) {
                self.owns(pid);
            }
            let args: &[&str] = match session {
                Some(_) => &[
                    "--session",
                    "work",
                    "runtime",
                    "teardown",
                    "--foreground",
                    "--grace",
                    "0",
                ],
                None => &["runtime", "teardown", "--foreground", "--grace", "0"],
            };
            let _ = self
                .command(args)
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .status();
        }
        let left = self.left_servers();
        if !left.is_empty() {
            let said = format!(
                "the teardown left {left:?} in {}:\n{}",
                self.dir.display(),
                self.server_log()
            );
            if !std::thread::panicking() {
                panic!("{said}");
            }
            eprintln!("{said}");
        }
        if std::thread::panicking() {
            eprintln!("kept {}", self.dir.display());
            // The folder may be gone before anyone looks.
            let found = Command::new("/usr/bin/find")
                .arg(&self.dir)
                .args(["-name", "orchestrator-server.log"])
                .output();
            for path in found
                .map(|found| String::from_utf8_lossy(&found.stdout).into_owned())
                .unwrap_or_default()
                .lines()
            {
                let log = fs::read_to_string(path).unwrap_or_default();
                let lines: Vec<_> = log.lines().collect();
                eprintln!("the end of {path}:");
                for line in &lines[lines.len().saturating_sub(40)..] {
                    eprintln!("{line}");
                }
            }
        } else {
            let _ = fs::remove_dir_all(&self.dir);
        }
    }
}

#[cfg(target_os = "macos")]
fn peer_pid(stream: &UnixStream) -> Option<u32> {
    use std::os::fd::AsRawFd;
    let mut pid: libc::pid_t = 0;
    let mut len = std::mem::size_of::<libc::pid_t>() as libc::socklen_t;
    let result = unsafe {
        libc::getsockopt(
            stream.as_raw_fd(),
            libc::SOL_LOCAL,
            libc::LOCAL_PEERPID,
            (&mut pid as *mut libc::pid_t).cast(),
            &mut len,
        )
    };
    (result == 0 && pid > 0).then_some(pid as u32)
}

#[cfg(target_os = "linux")]
fn peer_pid(stream: &UnixStream) -> Option<u32> {
    use std::os::fd::AsRawFd;
    let mut cred: libc::ucred = unsafe { std::mem::zeroed() };
    let mut len = std::mem::size_of::<libc::ucred>() as libc::socklen_t;
    let result = unsafe {
        libc::getsockopt(
            stream.as_raw_fd(),
            libc::SOL_SOCKET,
            libc::SO_PEERCRED,
            (&mut cred as *mut libc::ucred).cast(),
            &mut len,
        )
    };
    (result == 0 && cred.pid > 0).then_some(cred.pid as u32)
}

struct Terminal {
    _master: Box<dyn portable_pty::MasterPty + Send>,
    child: Box<dyn portable_pty::Child + Send + Sync>,
    output: std::sync::Arc<std::sync::Mutex<Vec<u8>>>,
}

impl Terminal {
    fn type_keys(&mut self, keys: &str) {
        let mut writer = self._master.take_writer().unwrap();
        writer.write_all(keys.as_bytes()).unwrap();
    }

    fn text(&self) -> String {
        String::from_utf8_lossy(&self.output.lock().unwrap()).into_owned()
    }

    fn wait_exit(&mut self) -> bool {
        let mut success = false;
        wait_until("the command to exit", || {
            match self.child.try_wait().unwrap() {
                Some(status) => {
                    success = status.success();
                    true
                }
                None => false,
            }
        });
        success
    }
}

impl Drop for Terminal {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

/// A process of this test that looks like part of the runtime by its
/// environment and working directory, but was never started by it.
struct Bystander(Child);

impl Bystander {
    fn new(home: &Home) -> Self {
        Self(
            Command::new("sleep")
                .arg("600")
                .env("ORCHESTRATOR_RT_SOCKET_PATH", home.socket(None))
                .env("ORCHESTRATOR_RT_ENV", "1")
                .current_dir(&home.dir)
                .spawn()
                .unwrap(),
        )
    }

    fn assert_alive(&mut self) {
        assert!(
            self.0.try_wait().unwrap().is_none(),
            "a bystander was ended"
        );
    }
}

impl Drop for Bystander {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

fn assert_all_dead(pids: &[u32]) {
    let left: Vec<_> = pids.iter().filter(|pid| alive(**pid)).collect();
    assert!(left.is_empty(), "still alive: {left:?}");
}

/// A folder that an earlier test left is not taken, however its name is found.
#[test]
fn a_left_folder_is_never_taken() {
    let parent = place::new("rl");
    let left = parent.join("a");
    fs::create_dir(&left).unwrap();
    fs::write(left.join("session.json"), "left").unwrap();
    // Neither one that is a file or a link to nowhere.
    fs::write(parent.join("b"), "").unwrap();
    std::os::unix::fs::symlink("nowhere", parent.join("c")).unwrap();

    let mut names = ["a", "b", "c", "a", "d"].into_iter().map(String::from);
    let dir = place::make(&parent, || names.next().unwrap());
    assert_eq!(dir, parent.join("d"));
    assert_eq!(fs::read_dir(&dir).unwrap().count(), 0);
    let mode = std::os::unix::fs::PermissionsExt::mode(&fs::metadata(&dir).unwrap().permissions());
    assert_eq!(mode & 0o777, 0o700);
    assert_eq!(
        fs::read_to_string(left.join("session.json")).unwrap(),
        "left"
    );

    // No part of it is the number of the process, which comes again.
    let homes: BTreeSet<_> = (0..50).map(|_| place::new_in(&parent, "x")).collect();
    assert_eq!(homes.len(), 50);
    let pid = format!("-{}-", std::process::id());
    assert!(homes
        .iter()
        .all(|dir| !dir.to_string_lossy().contains(&pid)));
    fs::remove_dir_all(&parent).unwrap();
}

/// Each test has its folder from `place`, which takes none that is there.
#[test]
fn every_test_has_its_folder_from_one_place() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests");
    let mut wrong = Vec::new();
    for dir in [root.clone(), root.join("cli"), root.join("support")] {
        for entry in fs::read_dir(dir).unwrap() {
            let path = entry.unwrap().path();
            if path.extension().is_none_or(|end| end != "rs") || path.ends_with("place.rs") {
                continue;
            }
            let text = fs::read_to_string(&path).unwrap();
            // The only other reason for this number in a path is a folder that must not be.
            let allowed = usize::from(path.ends_with("support/mod.rs"));
            let made = text.split("process::id()").collect::<Vec<_>>();
            let used = made[..made.len() - 1]
                .iter()
                .filter(|before| {
                    let near = &before[before.len() - before.len().min(160)..];
                    near.contains(concat!("PathBuf::from(", "format!("))
                        || near.contains(concat!(".join(", "format!("))
                })
                .count();
            if used > allowed {
                wrong.push(format!("{}: {used}", path.display()));
            }
        }
    }
    assert!(wrong.is_empty(), "{wrong:#?}");
}

#[test]
fn teardown_ends_one_runtime_completely_and_nothing_else() {
    let mut home = Home::new();
    let mut other = Home::new();
    let server = home.start_server(None);
    let sibling = home.start_server(Some("work"));
    let unrelated = other.start_server(None);
    let pane = home.open_pane(None);
    let mut doomed = home.start_stubborn(None, &pane, "a");
    doomed.extend([server, home.pane_pid(None, &pane)]);
    let sibling_pane = home.open_pane(Some("work"));
    let other_pane = other.open_pane(None);
    let mut safe = home.start_stubborn(Some("work"), &sibling_pane, "b");
    safe.extend(other.start_stubborn(None, &other_pane, "c"));
    safe.extend([
        sibling,
        unrelated,
        home.pane_pid(Some("work"), &sibling_pane),
        other.pane_pid(None, &other_pane),
    ]);
    let mut bystander = Bystander::new(&home);
    for pid in doomed.iter().chain(&safe) {
        assert!(alive(*pid));
    }

    let output = home.run(&["runtime", "teardown", "--foreground", "--grace", "1"]);
    assert!(output.status.success(), "{output:?}");
    assert_all_dead(&doomed);
    for pid in &safe {
        assert!(alive(*pid), "{pid} belongs to another runtime");
    }
    bystander.assert_alive();
    other.api(None, "ping", json!({}));
    home.api(Some("work"), "ping", json!({}));
}

#[test]
fn teardown_from_inside_a_pane_outlives_its_caller() {
    let mut home = Home::new();
    let server = home.start_server(None);
    let pane = home.open_pane(None);
    let mut doomed = home.start_stubborn(None, &pane, "a");
    doomed.extend([server, home.pane_pid(None, &pane)]);
    home.type_line(None, &pane, &format!("{BIN} runtime teardown --grace 1"));
    wait_until("the runtime to end", || {
        !doomed.iter().any(|pid| alive(*pid))
    });
    let log = home.config_dir().join("orchestrator-teardown.log");
    wait_until("the teardown report", || {
        fs::read_to_string(&log).is_ok_and(|text| text.contains("stopped"))
    });
    let report = fs::read_to_string(&log).unwrap();
    assert!(!report.contains("still running"), "{report}");
}

#[test]
fn foreground_teardown_is_refused_inside_the_runtime() {
    let mut home = Home::new();
    let server = home.start_server(None);
    let pane = home.open_pane(None);
    home.type_line(
        None,
        &pane,
        &format!("{BIN} runtime teardown --foreground 2>refused; echo $? >code"),
    );
    home.wait_for_pid_file("code");
    assert!(fs::read_to_string(home.file("refused"))
        .unwrap()
        .contains("part of the runtime"));
    assert!(alive(server));
}

#[test]
fn teardown_without_a_runtime_is_quiet() {
    let home = Home::new();
    let output = home.run(&["runtime", "teardown"]);
    assert!(output.status.success());
    assert!(String::from_utf8_lossy(&output.stdout).contains("no "));
}

#[test]
fn teardown_leaves_a_foreign_socket_alone() {
    let home = Home::new();
    let socket = home.file("foreign.sock");
    let listener = std::os::unix::net::UnixListener::bind(&socket).unwrap();
    std::thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            drop(stream);
        }
    });
    let output = home
        .command(&["runtime", "teardown", "--foreground"])
        .env("ORCHESTRATOR_RT_SOCKET_PATH", &socket)
        .output()
        .unwrap();
    // This test process owns the socket and would have been killed.
    assert!(!output.status.success());
    assert!(String::from_utf8_lossy(&output.stderr).contains("leaving it alone"));
}

#[test]
fn plain_launch_replaces_every_runtime_and_runs_master_as_a_shell_function() {
    let mut home = Home::new();
    let mut other = Home::new();
    fs::write(
        home.file(".bashrc"),
        "ccd() { echo $# >master-args; echo $$ >master; sleep 600; }\n",
    )
    .unwrap();
    let old = home.start_server(None);
    let named = home.start_server(Some("work"));
    let unrelated = other.start_server(None);
    let pane = home.open_pane(None);
    let mut doomed = home.start_stubborn(None, &pane, "a");
    doomed.extend([old, named, home.pane_pid(None, &pane)]);
    let mut bystander = Bystander::new(&home);

    let _terminal = home.terminal(&[]);
    let master = home.wait_for_pid_file("master");
    assert_all_dead(&doomed);
    assert!(alive(master));
    assert_eq!(
        fs::read_to_string(home.file("master-args")).unwrap().trim(),
        "0"
    );
    assert_ne!(home.server_pid(None), Some(old));
    let panes = home.api(None, "pane.list", json!({}));
    assert_eq!(panes["panes"].as_array().unwrap().len(), 1, "{panes}");
    assert!(home.config_dir().join("session.previous.json").exists());
    assert!(alive(unrelated));
    bystander.assert_alive();
}

#[test]
fn plain_launch_falls_back_to_claude() {
    let home = Home::new();
    let claude = home.file("bin/claude");
    fs::write(&claude, "#!/bin/sh\necho $$ >fallback\nexec sleep 600\n").unwrap();
    use std::os::unix::fs::PermissionsExt;
    fs::set_permissions(&claude, fs::Permissions::from_mode(0o755)).unwrap();
    let _terminal = home.terminal(&[]);
    assert!(alive(home.wait_for_pid_file("fallback")));
}

#[test]
fn master_command_is_configurable_and_its_pane_survives_it() {
    let home = Home::new();
    fs::write(
        home.config_dir().join("config.toml"),
        "onboarding = false\nmaster_command = \"echo hi >ran\"\n",
    )
    .unwrap();
    let _terminal = home.terminal(&[]);
    wait_until("the command", || home.file("ran").exists());
    home.api(None, "ping", json!({}));
    let panes = home.api(None, "pane.list", json!({}));
    let pane = panes["panes"][0]["pane_id"].as_str().unwrap();
    home.type_line(None, pane, "echo $$ >shell");
    home.wait_for_pid_file("shell");
}

#[test]
fn plain_launch_inside_a_pane_is_refused_even_with_a_cleared_environment() {
    let mut home = Home::new();
    let server = home.start_server(None);
    let pane = home.open_pane(None);
    home.type_line(None, &pane, &format!("{BIN} >out1 2>&1; echo 1 >done1"));
    home.wait_for_pid_file("done1");
    assert!(fs::read_to_string(home.file("out1"))
        .unwrap()
        .contains("/teardown"));
    home.type_line(
        None,
        &pane,
        &format!("env -i HOME=\"$HOME\" PATH=/usr/bin:/bin TERM=xterm SSH_CONNECTION=x {BIN} 2>out2; echo 1 >done2"),
    );
    home.wait_for_pid_file("done2");
    assert!(fs::read_to_string(home.file("out2"))
        .unwrap()
        .contains("/teardown"));
    assert_eq!(home.server_pid(None), Some(server));
}

/// `main` drops inherited legacy variables, which must not hide the host.
#[test]
fn plain_launch_inside_a_legacy_pane_is_refused() {
    let mut home = Home::new();
    let server = home.start_server(None);
    let mut terminal = home.terminal_with(
        &[],
        &[
            ("HERDR_ENV", "1"),
            ("HERDR_SOCKET_PATH", "/nonexistent/vcer.sock"),
        ],
    );
    assert!(!terminal.wait_exit());
    assert!(terminal.text().contains("/teardown"), "{}", terminal.text());
    assert_eq!(home.server_pid(None), Some(server));
}

#[test]
fn attach_rejoins_without_ending_anything() {
    let mut home = Home::new();
    let server = home.start_server(None);
    let pane = home.open_pane(None);
    let pane_pid = home.pane_pid(None, &pane);
    let mut terminal = home.terminal(&["attach"]);
    wait_until("the client to draw", || terminal.text().len() > 500);
    assert!(
        terminal.child.try_wait().unwrap().is_none(),
        "{}",
        terminal.text()
    );
    assert_eq!(home.server_pid(None), Some(server));
    assert!(alive(pane_pid));
    // An attached client leaves with its runtime.
    home.run(&["runtime", "teardown", "--foreground", "--grace", "1"]);
    terminal.wait_exit();
}

#[test]
fn attach_without_a_runtime_starts_nothing() {
    let home = Home::new();
    let mut terminal = home.terminal(&["attach"]);
    assert!(!terminal.wait_exit());
    assert!(terminal.text().contains("no "), "{}", terminal.text());
    assert_eq!(home.server_pid(None), None);
}

#[test]
fn other_commands_never_end_the_runtime() {
    let mut home = Home::new();
    let server = home.start_server(None);
    for args in [
        &["status"][..],
        &["pane", "list"],
        &["agent", "list"],
        &["session", "list"],
        &["--version"],
        &["--help"],
        &["attach", "extra"],
        &["no-such-command"],
    ] {
        home.run(args);
        assert_eq!(home.server_pid(None), Some(server), "{args:?}");
    }
    // A plain launch without a terminal must not end it either.
    assert!(!home.run(&[]).status.success());
    assert_eq!(home.server_pid(None), Some(server));
}

#[test]
fn naming_a_socket_or_session_never_ends_a_runtime() {
    let mut home = Home::new();
    let server = home.start_server(None);
    let socket = home.socket(None).display().to_string();
    let terminal = home.terminal_with(&[], &[("ORCHESTRATOR_RT_SOCKET_PATH", &socket)]);
    wait_until("the client to draw", || terminal.text().len() > 500);
    assert_eq!(home.server_pid(None), Some(server));
    let named = home.terminal(&["session", "attach", "work"]);
    wait_until("the named session", || {
        home.server_pid(Some("work")).is_some()
    });
    assert_eq!(home.server_pid(None), Some(server));
    drop(named);
}

#[test]
fn plain_launch_replaces_a_legacy_runtime_too() {
    let mut home = Home::new();
    let suffix = if cfg!(debug_assertions) { "-dev" } else { "" };
    let legacy = home.dir.join(format!(".config/vcer{suffix}"));
    fs::create_dir_all(&legacy).unwrap();
    let socket = legacy.join("vcer.sock");
    let mut child = home
        .command(&["server"])
        .env("ORCHESTRATOR_RT_SOCKET_PATH", &socket)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .unwrap();
    let old = child.id();
    home.server_pids.insert(old);
    std::thread::spawn(move || child.wait());
    wait_until("the legacy server", || UnixStream::connect(&socket).is_ok());
    fs::write(
        home.file(".bashrc"),
        "ccd() { echo $$ >master; sleep 600; }\n",
    )
    .unwrap();

    let _terminal = home.terminal(&[]);
    home.wait_for_pid_file("master");
    assert_all_dead(&[old]);
}

/// Binds and answers like a runtime of the old name, and has no other record of itself.
const OLD_RUNTIME: &str = r#"
use IO::Socket::UNIX; use IO::Select;
my (%api, $all); $all = IO::Select->new;
for my $path (@ARGV) {
    unlink $path;
    my $l = IO::Socket::UNIX->new(Local => $path, Listen => 128) or die "$path $!";
    $api{$l} = $path =~ /build\.sock$/ ? 1 : 0; $all->add($l);
}
my (%listener, @held); $listener{$_} = 1 for $all->handles;
open my $up, '>', "$ENV{HOME}/old-up"; close $up;
while (1) {
    for my $one ($all->can_read) {
        if ($listener{$one}) {
            my $c = $one->accept or next;
            if ($api{$one}) { $all->add($c) } else { push @held, $c }
            next;
        }
        my $line = <$one>;
        if (!defined $line) { $all->remove($one); close $one; next }
        my ($id) = $line =~ /"id":"([^"]*)"/;
        print $one qq({"id":"$id","result":{"type":"pong","version":"0.9.5","protocol":16}}\n);
        $one->flush;
    }
}
"#;

/// All names, and what the links and sockets among them are.
fn tree(dir: &Path) -> Vec<String> {
    use std::os::unix::fs::{FileTypeExt, MetadataExt};
    let mut found = Vec::new();
    let mut open = vec![dir.to_owned()];
    while let Some(dir) = open.pop() {
        for entry in fs::read_dir(dir).unwrap() {
            let path = entry.unwrap().path();
            let meta = fs::symlink_metadata(&path).unwrap();
            let kind = meta.file_type();
            let inode = if kind.is_socket() || kind.is_dir() {
                meta.ino()
            } else {
                0
            };
            found.push(format!(
                "{} {:?} {inode}",
                path.display(),
                kind.is_symlink()
            ));
            if kind.is_dir() {
                open.push(path);
            }
        }
    }
    found.sort();
    found
}

/// A runtime of before the rename, however it stands: nothing of it is moved or taken, and
/// nothing is started beside it.
#[test]
fn a_runtime_of_the_old_name_keeps_its_place_however_it_stands() {
    for state in ["answers", "stopped", "stopped and full"] {
        let mut home = Home::new();
        let suffix = if cfg!(debug_assertions) { "-dev" } else { "" };
        let old = home.dir.join(format!(".config/build{suffix}"));
        fs::rename(home.config_dir(), &old).unwrap();
        let session = old.join("sessions/work");
        fs::create_dir_all(&session).unwrap();
        fs::write(old.join("session.json"), "{}").unwrap();
        let sockets: Vec<PathBuf> = [&old, &session]
            .iter()
            .flat_map(|dir| [dir.join("build.sock"), dir.join("build-client.sock")])
            .collect();
        let script = home.file("old.pl");
        fs::write(&script, OLD_RUNTIME).unwrap();
        let child = Command::new("perl")
            .arg(&script)
            .args(&sockets)
            .env_clear()
            .env("HOME", &home.dir)
            .env("PATH", "/usr/bin:/bin")
            .spawn()
            .unwrap();
        let pid = child.id();
        home.owns(pid);
        std::thread::spawn(move || child.wait_with_output());
        wait_until("the old runtime", || home.file("old-up").exists());
        if state != "answers" {
            signal(pid, libc::SIGSTOP);
        }
        if state == "stopped and full" {
            for socket in &sockets {
                assert!((0..1000).any(|_| UnixStream::connect(socket).is_err()));
            }
        }
        let before = tree(&old);
        let mut said = Vec::new();

        // The app's way, for the default one and a named one.
        for session in [None, Some("work")] {
            let mut args = session.map_or(Vec::new(), |name| vec!["--session", name]);
            args.extend(["runtime", "start"]);
            let mut command = home.command(&args);
            command.env("ORCHESTRATOR_RT_TEST_READY_MS", "2500");
            let output = run_within(command, Duration::from_secs(40));
            let text = String::from_utf8_lossy(&output.stdout).trim().to_owned();
            let want = if state == "answers" {
                "running"
            } else {
                "not answering yet"
            };
            assert_eq!(
                text,
                want,
                "{state}: {}",
                String::from_utf8_lossy(&output.stderr)
            );
        }
        // A bridge, and a server by itself.
        for args in [&["remote-client-bridge"][..], &["server"]] {
            let output = run_within(home.command(args), Duration::from_secs(40));
            assert!(!output.status.success(), "{state} {args:?}");
            said.push(String::from_utf8_lossy(&output.stderr).into_owned());
        }
        // A named one with a terminal, and a plain one, which ends what it can reach.
        let mut terminals = vec![vec!["--session", "work"]];
        if state == "stopped and full" {
            terminals.push(vec![]);
        }
        for args in terminals {
            let mut terminal = home.terminal(&args);
            let ended = Instant::now() + Duration::from_secs(12);
            while terminal.child.try_wait().unwrap().is_none() && Instant::now() < ended {
                std::thread::sleep(Duration::from_millis(50));
            }
            said.push(terminal.text());
        }

        assert!(alive(pid), "{state}");
        assert_eq!(
            tree(&old)
                .into_iter()
                .filter(|line| ![".log", ".lock", "/places "]
                    .iter()
                    .any(|own| line.contains(own)))
                .collect::<Vec<_>>(),
            before,
            "{state}: {said:?}"
        );
        assert!(!home.config_dir().join("session.json").exists(), "{state}");
        assert!(
            !home.config_dir().join("orchestrator.sock").exists(),
            "{state}"
        );
        if state == "stopped and full" {
            let words = format!("process {pid}");
            assert!(said.iter().all(|text| text.contains(&words)), "{said:?}");
        }
        signal(pid, libc::SIGKILL);
        wait_until("the old one to end", || !alive(pid));
    }
}

/// The kernel knows a socket by its first path, so one in a folder that was renamed under
/// its server is found by what the server has open there.
#[cfg(target_os = "macos")]
#[test]
fn a_runtime_whose_folder_was_renamed_is_found() {
    let mut home = Home::new();
    let server = home.start_server(None);
    let suffix = if cfg!(debug_assertions) { "-dev" } else { "" };
    let old = home.dir.join(format!(".config/build{suffix}"));
    fs::rename(home.config_dir(), &old).unwrap();
    for name in ["", "-client"] {
        let link = old.join(format!("build{name}.sock"));
        let _ = fs::remove_file(&link);
        std::os::unix::fs::symlink(format!("orchestrator{name}.sock"), link).unwrap();
    }
    signal(server, libc::SIGSTOP);
    for name in ["orchestrator.sock", "orchestrator-client.sock"] {
        assert!((0..1000).any(|_| UnixStream::connect(old.join(name)).is_err()));
    }
    let before = tree(&old);
    for args in [&["runtime", "start"][..], &["server"]] {
        let mut command = home.command(args);
        command.env("ORCHESTRATOR_RT_TEST_READY_MS", "2500");
        run_within(command, Duration::from_secs(30));
    }
    let own = [".log", ".lock", "/places "];
    let after: Vec<_> = tree(&old)
        .into_iter()
        .filter(|line| !own.iter().any(|own| line.contains(own)))
        .collect();
    let before: Vec<_> = before
        .into_iter()
        .filter(|line| !own.iter().any(|own| line.contains(own)))
        .collect();
    assert_eq!(after, before);
    assert!(alive(server) && !home.socket(None).exists());
    signal(server, libc::SIGKILL);
}

/// When the system does not say who has a socket, nothing is moved, taken or started.
#[test]
fn what_can_not_be_told_is_left_as_it_is() {
    let mut home = Home::new();
    let server = home.start_server(None);
    signal(server, libc::SIGKILL);
    wait_until("it to die", || !alive(server));
    let before = tree(&home.config_dir());
    let own = |line: &String| {
        ![".log", ".lock", "/places "]
            .iter()
            .any(|own| line.contains(own))
    };
    let unknown = |home: &Home, args: &[&str]| {
        let mut command = home.command(args);
        command
            .env("ORCHESTRATOR_RT_TEST_HOLDER_UNKNOWN", "1")
            .env("ORCHESTRATOR_RT_TEST_READY_MS", "1500");
        run_within(command, Duration::from_secs(30))
    };
    let output = unknown(&home, &["runtime", "start"]);
    let said = String::from_utf8_lossy(&output.stderr);
    assert_eq!(
        String::from_utf8_lossy(&output.stdout).trim(),
        "not answering yet",
        "{said}"
    );
    assert!(
        said.contains("does not say") && said.contains("nothing was started"),
        "{said}"
    );
    for args in [&["server"][..], &["remote-client-bridge"]] {
        let output = unknown(&home, args);
        let said = String::from_utf8_lossy(&output.stderr);
        assert!(
            !output.status.success() && said.contains("does not say"),
            "{args:?} {said}"
        );
    }
    let now = tree(&home.config_dir());
    assert_eq!(
        now.iter().filter(|line| own(line)).collect::<Vec<_>>(),
        before.iter().filter(|line| own(line)).collect::<Vec<_>>()
    );
    // A folder of the old name is not moved either, and is when it can be told.
    let suffix = if cfg!(debug_assertions) { "-dev" } else { "" };
    let old = home.dir.join(format!(".config/build{suffix}"));
    fs::rename(home.config_dir(), &old).unwrap();
    for name in ["", "-client"] {
        let _ = fs::remove_file(old.join(format!("build{name}.sock")));
        fs::rename(
            old.join(format!("orchestrator{name}.sock")),
            old.join(format!("build{name}.sock")),
        )
        .unwrap();
    }
    let output = unknown(&home, &["server"]);
    let said = String::from_utf8_lossy(&output.stderr);
    assert!(said.contains("Nothing was moved"), "{said}");
    assert!(!home.config_dir().exists() && fs::symlink_metadata(&old).unwrap().is_dir());
    let output = home.run(&["runtime", "start"]);
    let said = String::from_utf8_lossy(&output.stderr);
    assert_eq!(
        String::from_utf8_lossy(&output.stdout).trim(),
        "started",
        "{said}"
    );
    assert!(fs::symlink_metadata(&old).unwrap().is_symlink());
    home.owns(home.server_pid(None).unwrap());
    home.run(&["runtime", "teardown", "--foreground", "--grace", "0"]);
}

/// A kernel that refuses to say, in each way it can: the list of processes, all of the
/// others, what they have open, what their sockets are. `control` is one that says it.
#[cfg(target_os = "macos")]
#[test]
fn a_kernel_that_does_not_say_lets_nothing_be_moved_or_taken() {
    let holder = Home::new();
    let library = holder.file("hides.dylib");
    let made = Command::new("cc")
        .args(["-dynamiclib", "-o"])
        .arg(&library)
        .arg(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/tests/support/kernel_hides.c"
        ))
        .output()
        .unwrap();
    assert!(made.status.success(), "{made:?}");
    let own = |line: &String| {
        ![".log", ".lock", "/places ", "started-"]
            .iter()
            .any(|own| line.contains(own))
    };
    for hidden in ["list", "others", "descriptors", "sockets", "control"] {
        // One that lives and refuses connections, in the place of before.
        let mut home = Home::new();
        let suffix = if cfg!(debug_assertions) { "-dev" } else { "" };
        let old = home.dir.join(format!(".config/build{suffix}"));
        fs::rename(home.config_dir(), &old).unwrap();
        let sockets = [old.join("build.sock"), old.join("build-client.sock")];
        let script = home.file("old.pl");
        fs::write(&script, OLD_RUNTIME).unwrap();
        let child = Command::new("perl")
            .arg(&script)
            .args(&sockets)
            .env_clear()
            .env("HOME", &home.dir)
            .env("PATH", "/usr/bin:/bin")
            .spawn()
            .unwrap();
        let pid = child.id();
        home.owns(pid);
        std::thread::spawn(move || child.wait_with_output());
        wait_until("the old runtime", || home.file("old-up").exists());
        signal(pid, libc::SIGSTOP);
        for socket in &sockets {
            assert!((0..1000).any(|_| UnixStream::connect(socket).is_err()));
        }
        let start = |args: &[&str]| {
            let mut command = home.command(args);
            command
                .env("DYLD_INSERT_LIBRARIES", &library)
                .env("KERNEL_HIDES", hidden)
                .env("ORCHESTRATOR_RT_TEST_READY_MS", "1200");
            run_within(command, Duration::from_secs(40))
        };
        let before: Vec<_> = tree(&old).into_iter().filter(own).collect();
        for args in [
            &["runtime", "start"][..],
            &["server"],
            &["remote-client-bridge"],
        ] {
            let output = start(args);
            let said = String::from_utf8_lossy(&output.stderr);
            let want = if hidden == "control" {
                format!("process {pid}")
            } else {
                "does not say".into()
            };
            assert!(said.contains(&want), "{hidden} {args:?}: {said}");
        }
        let after: Vec<_> = tree(&old).into_iter().filter(own).collect();
        assert_eq!(after, before, "{hidden}");
        assert!(alive(pid) && !home.config_dir().exists(), "{hidden}");

        // Nobody has it any more, and where that can be told a start moves it.
        signal(pid, libc::SIGKILL);
        wait_until("the old one to end", || !alive(pid));
        let output = start(&["runtime", "start"]);
        let said = String::from_utf8_lossy(&output.stderr);
        let moved = fs::symlink_metadata(&old).unwrap().is_symlink();
        assert_eq!(moved, hidden == "control", "{hidden}: {said}");
        if let Some(server) = home.server_pid(None) {
            assert!(moved, "{hidden}");
            home.owns(server);
            home.run(&["runtime", "teardown", "--foreground", "--grace", "0"]);
        }
    }
}

/// Another program that has the API socket bound, not listening, or listening with its
/// queue full and taking nobody. It lives, so no start takes its place, and what fails is
/// said in words.
#[test]
fn a_socket_that_is_bound_and_takes_nobody_is_never_taken() {
    const BOUND: &str = "use Socket; socket(S, PF_UNIX, SOCK_STREAM, 0); bind(S, sockaddr_un($ARGV[0])) or die; $| = 1; print 'up'; sleep 120";
    const FULL: &str = "use Socket; socket(S, PF_UNIX, SOCK_STREAM, 0); bind(S, sockaddr_un($ARGV[0])) or die; listen(S, 1); my @held; while (1) { socket(my $c, PF_UNIX, SOCK_STREAM, 0); use Fcntl; fcntl($c, F_SETFL, O_NONBLOCK); connect($c, sockaddr_un($ARGV[0])) or last; push @held, $c } $| = 1; print 'up'; sleep 120";
    for (how, script) in [("bound", BOUND), ("full", FULL)] {
        let mut home = Home::new();
        let socket = home.socket(None);
        let mut other = Command::new("perl")
            .args(["-e", script])
            .arg(&socket)
            .stdout(Stdio::piped())
            .spawn()
            .unwrap();
        let pid = other.id();
        home.owns(pid);
        let mut up = [0; 2];
        std::io::Read::read_exact(other.stdout.as_mut().unwrap(), &mut up).unwrap();
        assert!(UnixStream::connect(&socket).is_err(), "{how}");
        let inode = std::os::unix::fs::MetadataExt::ino(&fs::metadata(&socket).unwrap());
        let start = |args: &[&str]| {
            let mut command = home.command(args);
            command.env("ORCHESTRATOR_RT_TEST_READY_MS", "1500");
            // A release build does not read that and waits its real 30 s.
            let limit = if cfg!(debug_assertions) { 30 } else { 40 };
            let output = run_within(command, Duration::from_secs(limit));
            let said = String::from_utf8_lossy(&output.stderr).into_owned();
            (output, said)
        };
        let (output, said) = start(&["runtime", "start"]);
        assert_eq!(
            String::from_utf8_lossy(&output.stdout).trim(),
            "not answering yet",
            "{how}: {said}"
        );
        assert!(said.contains(&format!("process {pid}")), "{how}: {said}");
        for args in [&["server"][..], &["remote-client-bridge"]] {
            let (output, said) = start(args);
            assert_eq!(output.status.code(), Some(1), "{how} {args:?}: {said}");
            assert!(
                said.contains(&format!("process {pid}")),
                "{how} {args:?}: {said}"
            );
            assert!(
                !said.contains("Custom {") && !said.contains("a Orchestrator"),
                "{said}"
            );
        }
        let now = std::os::unix::fs::MetadataExt::ino(&fs::metadata(&socket).unwrap());
        assert_eq!(now, inode, "{how}");
        assert!(alive(pid) && home.server_pid(None).is_none(), "{how}");
        other.kill().unwrap();
        other.wait().unwrap();
    }
}

/// Whatever a socket's path gives, a start ends within its time and says why.
#[test]
fn a_start_ends_whatever_the_socket_path_gives() {
    let home = Home::new();
    let long = home.dir.join("a".repeat(120)).join("orchestrator.sock");
    let blocked = home.file("closed/orchestrator.sock");
    fs::create_dir(home.file("closed")).unwrap();
    private(&home.file("closed"), 0o000);
    let not_a_folder = home.file("config.toml/orchestrator.sock");
    fs::write(home.file("config.toml"), "").unwrap();
    for socket in [&long, &blocked, &not_a_folder] {
        let mut command = home.command(&["runtime", "start"]);
        command
            .env("ORCHESTRATOR_RT_SOCKET_PATH", socket)
            .env("ORCHESTRATOR_RT_TEST_READY_MS", "3000");
        let began = Instant::now();
        let output = run_within(command, Duration::from_secs(20));
        let said = String::from_utf8_lossy(&output.stderr);
        assert!(
            began.elapsed() < Duration::from_secs(10),
            "{socket:?}: {said}"
        );
        assert_eq!(output.status.code(), Some(1), "{socket:?}: {said}");
        assert!(
            said.starts_with("Orchestrator: ") && !said.contains("Custom {"),
            "{said}"
        );
    }
    private(&home.file("closed"), 0o700);
}

/// A program the runtime takes for claude, which writes down what it is told.
const FAKE_CLAUDE: &str = r#"
# Runs what it finds in its own file, as an agent runs its tools.
if ($ENV{WHO}) {
    my $file = "$ENV{HOME}/say-$ENV{WHO}";
    my $child = fork;
    if (!$child) {
        while (1) {
            if (-e $file) { rename $file, "$file.run"; sleep 1; system 'sh', "$file.run"; }
            select undef, undef, undef, 0.2;
            exit if getppid == 1;
        }
    }
}
(my $at = $ENV{ORCHESTRATOR_RT_SOCKET_PATH}) =~ s{[^/]*$}{};
(my $pane = $ENV{ORCHESTRATOR_RT_PANE_ID}) =~ s{[:/]}{-}g;
unlink "$at$pane.relay";
if (!fork) {
    open STDIN, '<', '/dev/null';
    exec 'perl', "$ENV{HOME}/relay.pl", "$at$pane.relay", $ENV{ORCHESTRATOR_RT_SOCKET_PATH};
}
for (1 .. 200) { last if -S "$at$pane.relay"; select undef, undef, undef, 0.05; }
open F, '>', "$ENV{HOME}/master"; print F $$; close F;
system 'stty', 'raw', '-echo';
$| = 1;
while (sysread STDIN, my $chunk, 4096) {
    open F, '>>', "$ENV{HOME}/heard"; print F $chunk; close F;
}
"#;

fn home_with_fake_claude_and_handoff() -> Home {
    let home = Home::new();
    fs::write(home.file("claude.pl"), FAKE_CLAUDE).unwrap();
    fs::write(
        home.file(".bashrc"),
        "ccd() { (exec -a claude perl $HOME/claude.pl); }\n",
    )
    .unwrap();
    let mut write = home
        .command(&["handoff", "write"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    write
        .stdin
        .take()
        .unwrap()
        .write_all(b"# Handoff\nnext: test\n")
        .unwrap();
    assert!(write.wait().unwrap().success());
    home
}

fn latest_handoff(home: &Home) -> String {
    let output = home.run(&["handoff", "latest"]);
    String::from_utf8_lossy(&output.stdout).trim().to_string()
}

fn report_master(home: &Home, state: &str) {
    let panes = home.api(None, "pane.list", json!({}));
    let pane = panes["panes"][0]["pane_id"].as_str().unwrap();
    home.api_in(
        pane,
        "pane.report_agent",
        json!({ "pane_id": pane, "source": "custom:test", "agent": "claude", "state": state }),
    );
}

#[test]
fn the_handoff_reaches_master_once_it_is_ready_and_only_once() {
    let home = home_with_fake_claude_and_handoff();
    let handoff = latest_handoff(&home);
    assert!(!handoff.is_empty());
    let first = home.terminal(&[]);
    home.wait_for_pid_file("master");
    report_master(&home, "blocked");
    std::thread::sleep(Duration::from_secs(4));
    assert!(!home.file("heard").exists(), "master was not ready");
    assert_eq!(latest_handoff(&home), handoff);

    report_master(&home, "idle");
    // The prompt names the path that stays after the handoff is marked used.
    let readable = handoff.replace(".md", ".used.md");
    wait_until("the prompt", || {
        fs::read_to_string(home.file("heard")).is_ok_and(|text| text.contains(&readable))
    });
    wait_until("the handoff to be used", || {
        latest_handoff(&home).is_empty()
    });
    let heard = fs::read_to_string(home.file("heard")).unwrap();
    assert_eq!(heard.matches(&readable).count(), 1, "{heard}");
    assert!(fs::read_to_string(&readable)
        .unwrap()
        .contains("next: test"));
    drop(first);

    fs::remove_file(home.file("heard")).unwrap();
    fs::remove_file(home.file("master")).unwrap();
    let _second = home.terminal(&[]);
    home.wait_for_pid_file("master");
    report_master(&home, "idle");
    std::thread::sleep(Duration::from_secs(4));
    assert!(!home.file("heard").exists());
}

#[test]
fn an_undelivered_handoff_is_kept() {
    let home = home_with_fake_claude_and_handoff();
    let handoff = latest_handoff(&home);
    let _terminal = home.terminal(&[]);
    home.wait_for_pid_file("master");
    report_master(&home, "working");
    home.run(&["runtime", "teardown", "--foreground", "--grace", "0"]);
    wait_until("the pickup to give up", || {
        fs::read_to_string(home.config_dir().join("orchestrator-pickup.log"))
            .is_ok_and(|text| text.contains("stays"))
    });
    assert_eq!(latest_handoff(&home), handoff);
}

#[test]
fn a_hung_server_is_still_ended() {
    let mut home = Home::new();
    let server = home.start_server(None);
    let pane = home.open_pane(None);
    let pane_pid = home.pane_pid(None, &pane);
    // SAFETY: our own server.
    unsafe { libc::kill(server as libc::pid_t, libc::SIGSTOP) };
    let output = home.run(&["runtime", "teardown", "--foreground", "--grace", "1"]);
    assert!(output.status.success(), "{output:?}");
    assert_all_dead(&[server, pane_pid]);
}

/// The real runtime of whoever runs the tests is found by neither the
/// environment nor the file system of an isolated home.
#[test]
fn isolated_homes_reach_no_other_runtime() {
    let home = Home::new();
    for (name, _) in home.env() {
        assert!(
            !name.starts_with("HERDR_")
                && !name.starts_with("ORCHESTRATOR_RT_")
                && !name.starts_with("XDG_")
        );
    }
    let listed = home.run(&["session", "list", "--json"]);
    let text = String::from_utf8_lossy(&listed.stdout).into_owned();
    assert!(text.contains(&*home.dir.to_string_lossy()), "{text}");
    if let Some(real) = std::env::var_os("HOME") {
        let real = Path::new(&real).join(".config");
        assert!(!text.contains(&*real.to_string_lossy()), "{text}");
    }
}

#[test]
fn the_desktop_start_ends_nothing_and_restores() {
    let mut home = Home::new();
    let server = home.start_server(None);
    let output = home.run(&["runtime", "start"]);
    assert_eq!(String::from_utf8_lossy(&output.stdout).trim(), "running");
    assert!(alive(server));
    home.run(&["runtime", "teardown", "--foreground", "--grace", "0"]);
    wait_until("the server to end", || !alive(server));

    let output = home.run(&["runtime", "start"]);
    assert_eq!(String::from_utf8_lossy(&output.stdout).trim(), "started");
    assert!(UnixStream::connect(home.socket(None)).is_ok());
    home.run(&["runtime", "teardown", "--foreground", "--grace", "0"]);
}

/// The servers of this home that run, whether they serve or not.
fn servers_of(home: &Home) -> Vec<u32> {
    let output = Command::new("ps")
        .args(["-axwwEo", "pid=,command="])
        .output()
        .unwrap();
    let mark = format!("ORCHESTRATOR_RT_TEST_START_WHEN={}", home.dir.display());
    let server = format!("{BIN} server ");
    String::from_utf8_lossy(&output.stdout)
        .lines()
        .filter(|line| line.contains(&mark) && line.contains(&server))
        .filter_map(|line| line.split_whitespace().next()?.parse().ok())
        .collect()
}

/// macOS looks through a new binary before its first start, one after the other.
/// Eight seconds were measured with the machine busy.
#[test]
fn a_start_waits_for_a_slow_server() {
    let mut home = Home::new();
    let go = home.file("go");
    let start = home
        .command(&["runtime", "start"])
        .env("ORCHESTRATOR_RT_TEST_START_WHEN", &go)
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    std::thread::sleep(Duration::from_secs(18));
    fs::write(&go, "").unwrap();
    let output = start.wait_with_output().unwrap();
    let said = String::from_utf8_lossy(&output.stderr);
    assert_eq!(
        String::from_utf8_lossy(&output.stdout).trim(),
        "started",
        "{said}"
    );
    assert!(said.contains("still starting"), "{said}");
    let server = home.server_pid(None).unwrap();
    home.owns(server);
    home.run(&["runtime", "teardown", "--foreground", "--grace", "0"]);
}

fn private(dir: &Path, mode: u32) {
    use std::os::unix::fs::PermissionsExt;
    fs::set_permissions(dir, fs::Permissions::from_mode(mode)).unwrap();
}

/// Any program of this user can hold the place of the sockets and never give it back.
#[test]
fn a_place_that_is_held_stops_no_start_and_is_said() {
    let mut home = Home::new();
    private(&home.config_dir(), 0o700);
    let held = fs::File::open(home.config_dir()).unwrap();
    held.lock().unwrap();

    // The system may look through a new binary first, that is not counted.
    home.run(&["--version"]);
    let began = Instant::now();
    let output = home.run(&["runtime", "start"]);
    let took = began.elapsed();
    let said = String::from_utf8_lossy(&output.stderr);
    assert_eq!(
        String::from_utf8_lossy(&output.stdout).trim(),
        "started",
        "{said}"
    );
    assert!(took < Duration::from_secs(20), "{took:?}");
    let me = std::process::id().to_string();
    let line = said
        .lines()
        .find(|line| line.contains("is held by another program"));
    assert!(line.is_some_and(|line| line.contains(&me)), "{said}");
    let server = home.server_pid(None).unwrap();
    home.owns(server);
    let history = home
        .api(None, "orchestration.history", json!({}))
        .to_string();
    let step = "the place of the sockets is held by another program";
    assert!(
        history.contains("\"server\"") && history.contains(step),
        "{history}"
    );

    // One that comes to a place that is served does not wait for it.
    let began = Instant::now();
    let second = home.run(&["server"]);
    assert_eq!(second.status.code(), Some(1));
    assert!(
        began.elapsed() < Duration::from_secs(4),
        "{:?}",
        began.elapsed()
    );
    assert_eq!(home.server_pid(None), Some(server));
    home.run(&["runtime", "teardown", "--foreground", "--grace", "0"]);
}

/// Others can open such a folder and hold it, so it is not the place.
#[test]
fn a_folder_that_others_can_open_is_not_the_place() {
    let mut home = Home::new();
    private(&home.config_dir(), 0o755);
    let held = fs::File::open(home.config_dir()).unwrap();
    held.lock().unwrap();
    let output = home.run(&["runtime", "start"]);
    let said = String::from_utf8_lossy(&output.stderr);
    assert_eq!(
        String::from_utf8_lossy(&output.stdout).trim(),
        "started",
        "{said}"
    );
    assert!(!said.contains("is held by another program"), "{said}");
    let server = home.server_pid(None).unwrap();
    home.owns(server);
    home.run(&["runtime", "teardown", "--foreground", "--grace", "0"]);
}

#[test]
fn a_server_that_ends_at_once_is_not_waited_for_and_its_log_is_shown() {
    let home = Home::new();
    // Its client socket can not be there.
    fs::create_dir(home.config_dir().join("orchestrator-client.sock")).unwrap();
    // The system may look through a new binary first, that is not counted.
    home.run(&["--version"]);
    let began = Instant::now();
    let output = home.run(&["runtime", "start"]);
    let took = began.elapsed();
    let said = String::from_utf8_lossy(&output.stderr);
    assert_eq!(output.status.code(), Some(1), "{said}");
    assert!(took < Duration::from_secs(15), "{took:?}");
    assert!(
        said.contains("the server ended while it started")
            && said.contains("the server could not start"),
        "{said}"
    );
    let left: Vec<_> = fs::read_dir(home.config_dir())
        .unwrap()
        .filter_map(|entry| entry.unwrap().file_name().into_string().ok())
        .filter(|name| name.starts_with("started-"))
        .collect();
    assert!(left.is_empty(), "{left:?}");
}

/// Who starts asks the API next, so a runtime without it is no success.
#[test]
fn a_runtime_without_its_api_socket_is_said_by_a_start() {
    let mut home = Home::new();
    let server = home.start_server(None);
    fs::remove_file(home.socket(None)).unwrap();
    let output = home.run(&["runtime", "start"]);
    let said = String::from_utf8_lossy(&output.stderr);
    assert_eq!(output.status.code(), Some(1), "{said}");
    assert!(
        said.contains("its API socket") && said.contains(&format!("process {server}")),
        "{said}"
    );
    assert!(
        said.contains("Nothing was ended") && !said.contains("teardown"),
        "{said}"
    );
    assert!(output.stdout.is_empty() && alive(server));
    home.run(&["runtime", "teardown", "--foreground", "--grace", "0"]);
    wait_until("the server to end", || !alive(server));
}

fn signal(pid: u32, signal: i32) {
    // SAFETY: a server this test started.
    assert_eq!(unsafe { libc::kill(pid as libc::pid_t, signal) }, 0);
}

/// Ends by itself, whatever a start waits for.
fn run_within(mut command: Command, limit: Duration) -> Output {
    let mut child = command
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    let deadline = Instant::now() + limit;
    while child.try_wait().unwrap().is_none() {
        if Instant::now() > deadline {
            child.kill().unwrap();
            let output = child.wait_with_output().unwrap();
            panic!("not done in {limit:?}: {output:?}");
        }
        std::thread::sleep(Duration::from_millis(50));
    }
    child.wait_with_output().unwrap()
}

#[test]
fn a_runtime_that_stands_is_left_alone_and_a_start_waits_for_it() {
    let mut home = Home::new();
    let server = home.start_server(None);
    signal(server, libc::SIGSTOP);
    let mut command = home.command(&["runtime", "start"]);
    command.env("ORCHESTRATOR_RT_TEST_READY_MS", "4000");
    let output = run_within(command, Duration::from_secs(30));
    signal(server, libc::SIGCONT);
    let said = String::from_utf8_lossy(&output.stderr);
    assert_eq!(output.status.code(), Some(0), "{said}");
    assert_eq!(
        String::from_utf8_lossy(&output.stdout).trim(),
        "not answering yet",
        "{said}"
    );
    for part in [
        "does not answer yet",
        &format!("process {server}"),
        "orchestrator-server.log",
        "Nothing was ended",
    ] {
        assert!(said.contains(part), "{part}: {said}");
    }
    assert!(!said.contains("teardown"), "{said}");

    // One that goes on meanwhile is there.
    signal(server, libc::SIGSTOP);
    let start = home
        .command(&["runtime", "start"])
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    std::thread::sleep(Duration::from_secs(8));
    signal(server, libc::SIGCONT);
    let output = start.wait_with_output().unwrap();
    assert_eq!(String::from_utf8_lossy(&output.stdout).trim(), "running");
    assert_eq!(home.server_pid(None), Some(server));
    home.run(&["runtime", "teardown", "--foreground", "--grace", "0"]);
}

/// The queue of a server that stands is full after some connections, and then it refuses
/// them as a dead one does.
#[test]
fn a_runtime_that_stands_keeps_its_sockets_when_its_queue_is_full() {
    let mut home = Home::new();
    let server = home.start_server(None);
    signal(server, libc::SIGSTOP);
    let client = home.config_dir().join("orchestrator-client.sock");
    for socket in [home.socket(None), client.clone()] {
        let full = (0..1000).any(|_| UnixStream::connect(&socket).is_err());
        assert!(full, "{}", socket.display());
    }
    // A server by itself takes nothing either.
    let output = run_within(home.command(&["server"]), Duration::from_secs(20));
    let text = String::from_utf8_lossy(&output.stderr);
    assert_eq!(output.status.code(), Some(1), "{text}");
    let mut command = home.command(&["runtime", "start"]);
    command.env("ORCHESTRATOR_RT_TEST_READY_MS", "3000");
    let output = run_within(command, Duration::from_secs(30));
    // Nor beside it, with a terminal.
    let mut plain = home.terminal(&[]);
    assert!(!plain.wait_exit());
    let text = plain.text();
    assert!(
        text.contains("does not answer yet") && text.contains(&format!("process {server}")),
        "{text}"
    );
    signal(server, libc::SIGCONT);
    let said = String::from_utf8_lossy(&output.stderr);
    assert_eq!(
        String::from_utf8_lossy(&output.stdout).trim(),
        "not answering yet",
        "{said}"
    );
    wait_until("it to answer", || home.server_pid(None) == Some(server));
    let stream = UnixStream::connect(&client).unwrap();
    assert_eq!(peer_pid(&stream), Some(server));
    home.run(&["runtime", "teardown", "--foreground", "--grace", "0"]);
}

/// What a server that died left is no server.
#[test]
fn a_dead_server_is_started_over() {
    let mut home = Home::new();
    let server = home.start_server(None);
    signal(server, libc::SIGKILL);
    wait_until("it to die", || !alive(server));
    assert!(home.socket(None).exists());
    let output = home.run(&["runtime", "start"]);
    let said = String::from_utf8_lossy(&output.stderr);
    assert_eq!(
        String::from_utf8_lossy(&output.stdout).trim(),
        "started",
        "{said}"
    );
    home.owns(home.server_pid(None).unwrap());
    home.run(&["runtime", "teardown", "--foreground", "--grace", "0"]);
}

#[test]
fn a_lock_of_the_start_that_is_held_stops_no_start() {
    let mut home = Home::new();
    let path = home.config_dir().join("orchestrator-launch.lock");
    let held = fs::File::create(&path).unwrap();
    held.lock().unwrap();
    let output = run_within(home.command(&["runtime", "start"]), Duration::from_secs(40));
    let said = String::from_utf8_lossy(&output.stderr);
    assert_eq!(
        String::from_utf8_lossy(&output.stdout).trim(),
        "started",
        "{said}"
    );
    let line = said
        .lines()
        .find(|line| line.contains("the lock of the start"));
    let me = std::process::id().to_string();
    assert!(line.is_some_and(|line| line.contains(&me)), "{said}");
    home.owns(home.server_pid(None).unwrap());
    home.run(&["runtime", "teardown", "--foreground", "--grace", "0"]);
}

/// No lock and no record of a start goes where a link leads, or waits at a pipe.
#[test]
fn a_start_follows_no_link() {
    use std::os::unix::fs::PermissionsExt;

    let mut home = Home::new();
    private(&home.config_dir(), 0o755);
    let target = home.file("target");
    fs::write(&target, "kept").unwrap();
    let dir = home.file("folder");
    fs::create_dir(&dir).unwrap();
    private(&dir, 0o755);
    let place = home.config_dir();
    std::os::unix::fs::symlink(&target, place.join("orchestrator-launch.lock")).unwrap();
    std::os::unix::fs::symlink(&dir, place.join("places")).unwrap();
    let output = run_within(home.command(&["runtime", "start"]), Duration::from_secs(40));
    let said = String::from_utf8_lossy(&output.stderr);
    assert_eq!(
        String::from_utf8_lossy(&output.stdout).trim(),
        "started",
        "{said}"
    );
    home.owns(home.server_pid(None).unwrap());
    assert_eq!(fs::read_to_string(&target).unwrap(), "kept");
    let mode = fs::metadata(&dir).unwrap().permissions().mode();
    assert_eq!(mode & 0o777, 0o755);
    home.run(&["runtime", "teardown", "--foreground", "--grace", "0"]);

    // Nor does it make what a link names.
    let nowhere = home.file("nowhere");
    let pipe = place.join("orchestrator-launch.lock");
    fs::remove_file(&pipe).unwrap();
    std::os::unix::fs::symlink(&nowhere, &pipe).unwrap();
    let output = run_within(home.command(&["runtime", "start"]), Duration::from_secs(40));
    assert_eq!(String::from_utf8_lossy(&output.stdout).trim(), "started");
    home.owns(home.server_pid(None).unwrap());
    assert!(!nowhere.exists());
    home.run(&["runtime", "teardown", "--foreground", "--grace", "0"]);
    fs::remove_file(&pipe).unwrap();
    assert!(Command::new("mkfifo")
        .arg(&pipe)
        .status()
        .unwrap()
        .success());
    let output = run_within(home.command(&["runtime", "start"]), Duration::from_secs(40));
    assert_eq!(String::from_utf8_lossy(&output.stdout).trim(), "started");
    home.owns(home.server_pid(None).unwrap());
    home.run(&["runtime", "teardown", "--foreground", "--grace", "0"]);
}

#[test]
fn the_session_file_has_no_secret_of_a_title() {
    let mut home = Home::new();
    home.start_server(None);
    let made = home.api(None, "workspace.create", json!({}));
    let id = made["workspace"]["workspace_id"]
        .as_str()
        .unwrap()
        .to_owned();
    let title = "password=hunter2x!9Qz";
    home.api(
        None,
        "workspace.rename",
        json!({ "workspace_id": id, "label": title }),
    );
    let file = home.config_dir().join("session.json");
    let kept = || fs::read_to_string(&file).unwrap_or_default();
    wait_until("the title to be kept", || kept().contains("password="));
    assert!(
        !kept().contains("hunter2") && kept().contains("⟦secret 1⟧"),
        "{}",
        kept()
    );
    // It is shown as it was given.
    let list = home.api(None, "workspace.list", json!({})).to_string();
    assert!(list.contains(title), "{list}");
    home.run(&["runtime", "teardown", "--foreground", "--grace", "0"]);
}

/// The app shows what is said here as it is.
#[test]
fn a_start_that_fails_says_why_in_words() {
    let home = Home::new();
    let place = home.config_dir();
    if place.exists() {
        fs::rename(&place, home.file("aside")).unwrap();
    }
    fs::create_dir_all(place.parent().unwrap()).unwrap();
    fs::write(&place, "").unwrap();
    let output = home.run(&["runtime", "start"]);
    let said = String::from_utf8_lossy(&output.stderr);
    assert_eq!(output.status.code(), Some(1), "{said}");
    assert!(
        said.starts_with("Orchestrator: ") && !said.contains("{ "),
        "{said}"
    );
}

/// Who waited in vain starts again, and both servers go on at the same moment.
#[test]
fn of_servers_that_start_at_once_one_stays() {
    for _ in 0..8 {
        let mut home = Home::new();
        let go = home.file("go");
        // What one that crashed left.
        fs::create_dir_all(home.config_dir()).unwrap();
        for name in ["orchestrator.sock", "orchestrator-client.sock"] {
            drop(UnixListener::bind(home.config_dir().join(name)).unwrap());
        }
        let mut servers: Vec<_> = (0..6)
            .map(|_| {
                let child = home
                    .command(&["server"])
                    .env("ORCHESTRATOR_RT_TEST_START_WHEN", &go)
                    .stdout(Stdio::null())
                    .stderr(Stdio::null())
                    .spawn()
                    .unwrap();
                home.owns(child.id());
                child
            })
            .collect();
        wait_until("all to wait", || servers_of(&home).len() == servers.len());
        std::thread::sleep(Duration::from_millis(200));
        fs::write(&go, "").unwrap();
        let left = |servers: &mut Vec<Child>| {
            servers
                .iter_mut()
                .filter_map(|child| child.try_wait().unwrap().is_none().then_some(()))
                .count()
        };
        wait_until("all but one to end", || left(&mut servers) <= 1);
        std::thread::sleep(Duration::from_millis(300));
        assert_eq!(left(&mut servers), 1);
        let left = servers
            .iter_mut()
            .find_map(|child| child.try_wait().unwrap().is_none().then(|| child.id()))
            .unwrap();
        wait_until("it to serve", || home.server_pid(None) == Some(left));
        let client = home.config_dir().join("orchestrator-client.sock");
        wait_until("its clients to be taken", || {
            UnixStream::connect(&client).is_ok_and(|stream| peer_pid(&stream) == Some(left))
        });
        home.run(&["runtime", "teardown", "--foreground", "--grace", "0"]);
        for mut child in servers {
            child.wait().unwrap();
        }
    }
}

#[test]
fn an_answer_goes_only_to_the_question_that_was_seen() {
    let mut home = Home::new();
    home.start_server(None);
    home.api(None, "workspace.create", json!({}));
    let panes = home.api(None, "pane.list", json!({}));
    let master = panes["panes"][0]["pane_id"].as_str().unwrap().to_owned();
    let split = home.api(
        None,
        "pane.split",
        json!({ "target_pane_id": master, "direction": "right", "focus": false }),
    );
    let pane = split["pane"]["pane_id"].as_str().unwrap().to_owned();
    let third = home.api(
        None,
        "pane.split",
        json!({ "target_pane_id": master, "direction": "right", "focus": false }),
    );
    let other = third["pane"]["pane_id"].as_str().unwrap().to_owned();
    relay::start(&home.socket(None), &pane);
    let script = "printf 'Proceed?\\n1. Yes\\n2. No\\n'; read -n 1 x; echo got:$x:";
    home.api(
        None,
        "pane.send_input",
        json!({ "pane_id": pane, "text": script, "keys": ["enter"] }),
    );
    let screen = |home: &Home| {
        let read = home.api(
            None,
            "pane.read",
            json!({ "pane_id": pane, "source": "detection", "format": "text" }),
        );
        read["read"]["text"].as_str().unwrap().to_owned()
    };
    wait_until("the question", || {
        screen(&home).contains("2. No\n") || screen(&home).ends_with("2. No")
    });
    home.api_in(
        &pane,
        "pane.report_agent",
        json!({ "pane_id": pane, "source": "custom:test", "agent": "claude", "state": "blocked" }),
    );
    // From outside every pane, as any other process of the user.
    let outside = |params: Value| {
        let stream = UnixStream::connect(home.socket(None)).unwrap();
        let request = json!({ "id": "a", "method": "agent.answer", "params": params });
        writeln!(&stream, "{request}").unwrap();
        let mut line = String::new();
        BufReader::new(&stream).read_line(&mut line).unwrap();
        serde_json::from_str::<Value>(&line).unwrap()
    };
    let shown = |pane: &str| {
        let read = home.api(
            None,
            "pane.read",
            json!({ "pane_id": pane, "source": "recent", "format": "text", "lines": 200 }),
        );
        read["read"]["text"].as_str().unwrap().replace('\n', "")
    };
    // By a program that runs in a pane. The mark tells the answers apart.
    let mut marks = 0;
    let mut from_pane = |pane_of_caller: &str, question: &str, option: &str| {
        marks += 1;
        let text = format!(
            "ORCHESTRATOR_RT_PANE_ID={master} {} agent answer {pane} {option} --question {question}; echo done$(({marks}+900))",
            env!("CARGO_BIN_EXE_orchestrator")
        );
        home.api(
            None,
            "pane.send_input",
            json!({ "pane_id": pane_of_caller, "text": text, "keys": ["enter"] }),
        );
        let mark = format!("done{}", marks + 900);
        wait_until("the command", || shown(pane_of_caller).contains(&mark));
        let text = shown(pane_of_caller);
        let upto = text.find(&mark).unwrap();
        let before = format!("done{}", marks + 899);
        let from = text[..upto].rfind(&before).unwrap_or(0);
        text[from..upto].to_owned()
    };
    // FNV-1a, as the prompt to master names the question.
    let seen = screen(&home)
        .bytes()
        .fold(0xcbf2_9ce4_8422_2325_u64, |hash, byte| {
            (hash ^ u64::from(byte)).wrapping_mul(0x0000_0100_0000_01b3)
        });
    let seen = format!("{seen:016x}");
    let claim = json!({ "target": pane, "question": seen, "option": "1",
        "caller_pane_id": master, "caller_pid": 1 });
    assert_eq!(outside(claim)["error"]["code"], "not_master");
    assert!(from_pane(&other, &seen, "1").contains("not_master"));
    assert!(from_pane(&master, "0", "1").contains("question_changed"));
    assert!(from_pane(&master, &seen, "0").contains("invalid_answer"));
    assert!(!screen(&home).contains("got:1") && !screen(&home).contains("got:2"));
    let said = from_pane(&master, &seen, "2");
    assert!(said.contains("\"ok\""), "{said}");
    wait_until("the answer", || screen(&home).contains("got:2:"));
    let history = home.api(None, "orchestration.history", json!({}));
    let entries = history["entries"].as_array().unwrap();
    let answered = entries.iter().find(|e| e["kind"] == "answered").unwrap();
    assert_eq!(answered["from_pane_id"], master.as_str());
    let text = answered["text"].as_str().unwrap();
    assert!(text.starts_with("2\n") && text.contains("1. Yes"), "{text}");
    // The question is gone, so the same answer again is refused.
    assert!(from_pane(&master, &seen, "2").contains("question_changed"));
}

/// Hooks, scripts and shells from before the rename know the old names only.
#[test]
fn a_pane_and_the_command_know_the_variables_under_both_names() {
    let mut home = Home::new();
    home.start_server(None);
    home.api(None, "workspace.create", json!({}));
    let panes = home.api(None, "pane.list", json!({}));
    let pane = panes["panes"][0]["pane_id"].as_str().unwrap().to_owned();
    let text = format!(
        "echo env:$BUILD_RT_PANE_ID:$ORCHESTRATOR_RT_PANE_ID:$BUILD_RT_ENV; \
         env -u ORCHESTRATOR_RT_SOCKET_PATH -u ORCHESTRATOR_RT_PANE_ID {BIN} pane current | tr -d '\\n'; echo :end$((40+2))"
    );
    home.api(
        None,
        "pane.send_input",
        json!({ "pane_id": pane, "text": text, "keys": ["enter"] }),
    );
    let shown = || {
        let read = home.api(
            None,
            "pane.read",
            json!({ "pane_id": pane, "source": "recent", "format": "text", "lines": 200 }),
        );
        read["read"]["text"].as_str().unwrap().replace('\n', "")
    };
    wait_until("the command", || shown().contains(":end42"));
    let text = shown();
    assert!(text.contains(&format!("env:{pane}:{pane}:1")), "{text}");
    // With the old names alone the command found this runtime and this pane.
    assert!(text.contains(&format!("\"pane_id\":\"{pane}\"")), "{text}");
}

/// A runtime of today that a command from before the rename looks for.
#[test]
fn the_old_socket_names_lead_to_a_runtime_of_today() {
    let mut home = Home::new();
    home.start_server(None);
    let socket = home.socket(None);
    for (old, new) in [
        ("build.sock", &socket.clone()),
        (
            "build-client.sock",
            &socket.with_file_name("orchestrator-client.sock"),
        ),
    ] {
        let link = socket.with_file_name(old);
        wait_until("the link", || link.exists());
        assert_eq!(
            fs::read_link(&link).unwrap(),
            Path::new(new.file_name().unwrap())
        );
        UnixStream::connect(&link).unwrap();
    }
}

/// What moves, moves once, with a copy kept, and the old path still works.
#[test]
fn the_first_runtime_moves_the_old_place_and_keeps_the_original() {
    let mut home = Home::new();
    let config = home.dir.join(".config");
    let old = config.join("build-dev");
    let new = config.join("orchestrator-dev");
    // `Home` prepared the place of today, as before the rename it was the old.
    fs::rename(&new, &old).unwrap();
    fs::write(old.join("note.txt"), "kept").unwrap();
    let listed = home.run(&["session", "list", "--json"]);
    assert!(listed.status.success(), "{listed:?}");
    assert!(!new.exists(), "a command that starts nothing moves nothing");
    home.start_server(None);
    for dir in [&old, &new, &config.join("build-dev.before-orchestrator")] {
        assert_eq!(fs::read_to_string(dir.join("note.txt")).unwrap(), "kept");
    }
    assert_eq!(fs::read_link(&old).unwrap(), new);
}

/// Master's pane, and `count` more.
fn panes(home: &Home, count: usize) -> Vec<String> {
    let master = home.open_pane(None);
    let mut all = vec![master.clone()];
    for _ in 0..count {
        let split = home.api(
            None,
            "pane.split",
            json!({ "target_pane_id": master, "direction": "right", "focus": false }),
        );
        all.push(split["pane"]["pane_id"].as_str().unwrap().to_owned());
    }
    all
}

/// A pane that the agent in `from` makes, as agents do.
fn split_from(home: &Home, from: &str, mark: &str) -> String {
    let said = run_in(
        home,
        from,
        mark,
        "pane split --current --direction right --no-focus",
    );
    let said: Value = serde_json::from_str(said.trim()).unwrap();
    said["result"]["pane"]["pane_id"]
        .as_str()
        .unwrap()
        .to_owned()
}

/// Runs the command in a pane and returns what it printed.
fn run_in(home: &Home, pane: &str, mark: &str, args: &str) -> String {
    let (out, done) = (
        home.file(&format!("{mark}.out")),
        home.file(&format!("{mark}.done")),
    );
    home.type_line(
        None,
        pane,
        &format!(
            "{BIN} {args} > {} 2>&1; echo x > {}",
            out.display(),
            done.display()
        ),
    );
    wait_until(mark, || done.exists());
    fs::read_to_string(out).unwrap()
}

fn report(home: &Home, pane: &str, state: &str) {
    home.api_in(
        pane,
        "pane.report_agent",
        json!({ "pane_id": pane, "source": "custom:test", "agent": "claude", "state": state }),
    );
}

#[test]
fn an_agent_speaks_only_for_itself_and_its_numbers_outlive_the_runtime() {
    let mut home = Home::new();
    let server = home.start_server(None);
    let mut panes = panes(&home, 1);
    // The second is the first one's, which the journal knows.
    panes.push(split_from(&home, &panes[1], "split"));
    for pane in &panes[1..] {
        report(&home, pane, "working");
    }
    home.api(
        None,
        "agent.rename",
        json!({ "target": panes[1], "name": "one" }),
    );
    home.api(
        None,
        "agent.rename",
        json!({ "target": panes[2], "name": "two" }),
    );

    // Whose number it is comes from the kernel, not from what is claimed.
    let said = run_in(
        &home,
        &panes[1],
        "said",
        "progress 3 8 reading the code --assignment done:read --assignment current:fix",
    );
    assert!(said.contains("\"agent\":\"one\""), "{said}");
    let lied = format!("pane={} progress 1 2", panes[2]);
    run_in(
        &home,
        &panes[1],
        "lied",
        &format!(
            "progress 4 8 x; ORCHESTRATOR_RT_PANE_ID={} {BIN} progress 5 8 y; : {lied}",
            panes[2]
        ),
    );
    let agent = |name: &str| {
        let agents = home.api(None, "agent.list", json!({}));
        let agents = agents["agents"].as_array().unwrap().clone();
        agents
            .into_iter()
            .find(|agent| agent["name"] == name)
            .unwrap()
    };
    assert_eq!(agent("one")["progress"]["done"], 5);
    assert!(agent("two").get("progress").is_none(), "never a guess");
    let outside = home.run(&["progress", "1", "2", "x"]);
    assert!(
        String::from_utf8_lossy(&outside.stderr).contains("not_an_agent"),
        "{outside:?}"
    );

    let opened = run_in(
        &home,
        &panes[1],
        "opened",
        "task open two 'a part' --done-when green",
    );
    assert!(opened.contains("\"parent\":\"one\""), "{opened}");
    let master = run_in(&home, &panes[0], "opened1", "task open one 'the whole'");
    assert!(!master.contains("parent"), "{master}");
    // Its own, its child's, and not its parent's.
    assert!(run_in(&home, &panes[2], "own", "task note two started").contains("started"));
    assert!(run_in(&home, &panes[1], "child", "task note two looked").contains("looked"));
    assert!(run_in(&home, &panes[2], "up", "task note one x").contains("not_your_task"));
    assert!(run_in(&home, &panes[2], "asks", "task wait-user two x").contains("not_your_task"));
    assert!(run_in(&home, &panes[2], "ends", "task close two done").contains("not_your_task"));
    let refused = run_in(&home, &panes[1], "early", "task close two done");
    assert!(
        refused.contains("task_not_finished") && refused.contains("never reported"),
        "{refused}"
    );
    let listed = String::from_utf8(home.run(&["task"]).stdout).unwrap();
    assert!(
        listed.contains("two: no n/m yet, working, for one"),
        "{listed}"
    );

    let history = home.api(None, "orchestration.history", json!({}));
    assert!(history["entries"]
        .as_array()
        .unwrap()
        .iter()
        .any(|entry| entry["kind"] == "progress"));

    // Ended the hard way.
    // SAFETY: our own server.
    unsafe { libc::kill(server as libc::pid_t, libc::SIGKILL) };
    wait_until("its end", || !alive(server));
    home.start_server(None);
    let tasks = home.api(None, "task.list", json!({}));
    let one = tasks["tasks"]
        .as_array()
        .unwrap()
        .iter()
        .find(|task| task["agent"] == "one")
        .unwrap()
        .clone();
    assert_eq!(
        (&one["goal"], &one["progress"]["done"]),
        (&json!("the whole"), &json!(5))
    );
}

#[test]
fn the_rules_are_those_of_the_role_and_outside_there_are_none() {
    let mut home = Home::new();
    home.start_server(None);
    let panes = panes(&home, 1);
    report(&home, &panes[1], "working");
    home.api(
        None,
        "agent.rename",
        json!({ "target": panes[1], "name": "one" }),
    );
    fs::create_dir_all(home.config_dir().join("rules")).unwrap();
    fs::write(home.config_dir().join("rules/agent.md"), "My own rule.\n").unwrap();
    home.api(
        None,
        "task.open",
        json!({ "agent": "one", "goal": "fix it" }),
    );

    let agent = run_in(&home, &panes[1], "agent", "rules");
    assert!(agent.starts_with("# You are an agent session"), "{agent}");
    assert!(agent.contains("My own rule.") && agent.contains("Your name here is one."));
    let master = run_in(&home, &panes[0], "master", "rules");
    assert!(master.starts_with("# You are the orchestrator"), "{master}");
    assert!(master.contains("goal: fix it") && !master.contains("My own rule."));
    // The app asks for a caller of its own, with the pid the kernel gave it.
    let role = |pid: u32| {
        home.api(None, "agent.role", json!({ "pid": pid }))["role"]
            .as_str()
            .unwrap()
            .to_owned()
    };
    assert_eq!(role(home.pane_pid(None, &panes[0])), "orchestrator");
    assert_eq!(role(home.pane_pid(None, &panes[1])), "agent");
    assert_eq!(role(std::process::id()), "outside");
    let outside = home.run(&["rules"]);
    assert!(
        outside.status.success() && outside.stdout.is_empty(),
        "{outside:?}"
    );
    assert!(!home.run(&["rules", "agent"]).stdout.is_empty());
}

/// A `claude` on the path that is the fake one, named by its argument.
fn fake_claude_command(home: &Home) {
    let path = home.file("bin/claude");
    fs::write(
        &path,
        "#!/bin/bash\nfor arg; do case $arg in who-*) export WHO=${arg#who-} ;; esac; done\n\
         exec -a claude perl $HOME/claude.pl\n",
    )
    .unwrap();
    fs::set_permissions(&path, std::os::unix::fs::PermissionsExt::from_mode(0o755)).unwrap();
}

/// The runtime's own way to start an agent, one write with its Enter.
fn start_agent(home: &Home, pane: &str, who: &str) {
    let params = json!({
        "pane_id": pane, "name": who, "kind": "claude", "args": [format!("who-{who}")],
    });
    // A shell that still starts is busy.
    wait_until("the shell", || {
        let response = home.api_response(None, "agent.start", params.clone());
        match response["error"]["code"].as_str() {
            None => true,
            Some(code) => {
                assert_eq!(code, "agent_pane_busy", "{response}");
                false
            }
        }
    });
    home.wait_for_pid_file(&format!("pid-{who}"));
    report(home, pane, "idle");
    wait_until("the agent", || {
        home.api(None, "agent.get", json!({ "target": pane }))["agent"]["interactive_ready"] == true
    });
}

/// Two programs the runtime takes for claude, each writes down what it is told.
#[test]
fn an_agent_that_stands_is_woken_and_the_orchestrator_hears_of_questions() {
    let mut home = Home::new();
    home.start_server(None);
    let panes = panes(&home, 1);
    fs::write(
        home.file("claude.pl"),
        FAKE_CLAUDE
            .replace("/master\"", "/pid-$ENV{WHO}\"")
            .replace("/heard\"", "/heard-$ENV{WHO}\""),
    )
    .unwrap();
    fake_claude_command(&home);
    for (pane, who) in panes.iter().zip(["master", "one"]) {
        start_agent(&home, pane, who);
    }
    let heard =
        |who: &str| fs::read_to_string(home.file(&format!("heard-{who}"))).unwrap_or_default();

    // The first prompt of an agent with a task names the rules, the next does not.
    home.api(
        None,
        "task.open",
        json!({ "agent": "one", "goal": "fix it" }),
    );
    for text in ["first", "second"] {
        home.api(
            None,
            "agent.prompt",
            json!({ "target": "one", "text": text }),
        );
        wait_until(text, || heard("one").contains(text));
    }
    assert_eq!(
        heard("one").matches("orchestrator rules").count(),
        1,
        "{}",
        heard("one")
    );

    home.api(
        None,
        "task.update",
        json!({ "agent": "one", "change": { "kind": "ask", "question": "red or blue" } }),
    );
    wait_until("the question", || {
        heard("master").contains("one asks you: red or blue")
    });
    home.api(
        None,
        "task.update",
        json!({ "agent": "one", "change": { "kind": "resume" } }),
    );

    std::thread::sleep(Duration::from_secs(8));
    assert!(
        !heard("one").contains("you stand still"),
        "without a number nobody is woken"
    );
    assert_eq!(
        heard("master").matches("red or blue").count(),
        1,
        "told once"
    );
    // The program itself says how far it is, and then stands still.
    fs::write(home.file("say-one"), format!("{BIN} progress 2 5 tests")).unwrap();
    wait_until("the wake", || {
        heard("one").contains("Your progress is 2/5 and you stand still")
    });
    std::thread::sleep(Duration::from_secs(8));
    assert_eq!(
        heard("one").matches("you stand still").count(),
        1,
        "once, then every 20 minutes"
    );
    let task = home.api(None, "task.list", json!({}))["tasks"][0].clone();
    assert_eq!((&task["wakes"], &task["agent"]), (&json!(1), &json!("one")));
    // Finished is not woken, and the orchestrator hears of it.
    fs::write(
        home.file("say-one"),
        format!("{BIN} progress 5 5 all of it"),
    )
    .unwrap();
    wait_until("the end", || {
        heard("master").contains("one says it is done (5/5): all of it")
    });
    assert_eq!(heard("one").matches("you stand still").count(), 1);
}

/// What gets into the orchestrator's pane without a draft is no reason to keep
/// silent, and a draft is one until it is sent or the prompt is empty again.
#[test]
fn only_what_a_person_left_unsent_keeps_the_orchestrator_from_hearing() {
    let mut home = Home::new();
    home.start_server(None);
    let panes = panes(&home, 1);
    fs::write(
        home.file("claude.pl"),
        FAKE_CLAUDE
            .replace("/master\"", "/pid-$ENV{WHO}\"")
            .replace("/heard\"", "/heard-$ENV{WHO}\""),
    )
    .unwrap();
    fake_claude_command(&home);
    for (pane, who) in panes.iter().zip(["master", "one"]) {
        start_agent(&home, pane, who);
    }
    home.api(
        None,
        "task.open",
        json!({ "agent": "one", "goal": "fix it" }),
    );
    let master = panes[0].as_str();
    let heard = || fs::read_to_string(home.file("heard-master")).unwrap_or_default();
    let ask = |what: &str| {
        for change in [
            json!({ "kind": "resume" }),
            json!({ "kind": "ask", "question": what }),
        ] {
            home.api(
                None,
                "task.update",
                json!({ "agent": "one", "change": change }),
            );
        }
    };
    let keys = |keys: &[&str]| {
        home.api(
            None,
            "pane.send_keys",
            json!({ "pane_id": master, "keys": keys }),
        );
    };
    let text = |text: &str| {
        home.api(
            None,
            "pane.send_text",
            json!({ "pane_id": master, "text": text }),
        );
    };
    let hears = |what: &str| {
        ask(what);
        wait_until(what, || heard().contains(&format!("asks you: {what}")));
    };
    let silent = |what: &str| {
        ask(what);
        std::thread::sleep(Duration::from_secs(9));
        assert!(!heard().contains(&format!("asks you: {what}")), "{what}");
    };

    for key in ["esc", "shift+tab", "backspace", "left", "ctrl+l"] {
        keys(&[key]);
        hears(&format!("after {key}"));
    }
    text("a line and its Enter\r");
    hears("after a line");
    text("half a message");
    silent("over a draft");
    keys(&["enter"]);
    hears("after its Enter");

    // Deleted again, so the program draws an empty prompt.
    text("half");
    silent("over another draft");
    let rule = "─".repeat(20);
    fs::write(
        home.file("say-master"),
        format!("printf '{rule}\\r\\n❯\\r\\n{rule}\\r\\n'"),
    )
    .unwrap();
    hears("after an empty prompt");

    // A turn that starts with nothing in the prompt.
    text("half");
    std::thread::sleep(Duration::from_secs(3));
    report(&home, master, "working");
    report(&home, master, "idle");
    hears("after a turn");
}

/// An agent's question is answered by the orchestrator or at its terminal, and
/// no other process types into it by any call.
#[test]
fn nobody_else_types_into_a_question() {
    let mut home = Home::new();
    home.start_server(None);
    let panes = panes(&home, 2);
    fs::write(
        home.file("claude.pl"),
        FAKE_CLAUDE
            .replace("/master\"", "/pid-$ENV{WHO}\"")
            .replace("/heard\"", "/heard-$ENV{WHO}\""),
    )
    .unwrap();
    fake_claude_command(&home);
    for (pane, who) in panes.iter().zip(["master", "one"]) {
        start_agent(&home, pane, who);
    }
    let one = panes[1].as_str();
    let heard = || fs::read_to_string(home.file("heard-one")).unwrap_or_default();
    report(&home, one, "blocked");

    // A process that is in no pane, by every call.
    for (method, params) in [
        ("pane.send_text", json!({ "pane_id": one, "text": "1" })),
        ("pane.send_keys", json!({ "pane_id": one, "keys": ["1"] })),
        ("pane.send_keys", json!({ "pane_id": one, "keys": ["esc"] })),
        (
            "pane.send_input",
            json!({ "pane_id": one, "text": "1", "keys": ["enter"] }),
        ),
        ("agent.send_keys", json!({ "target": one, "keys": ["1"] })),
        // What it says of itself counts for nothing.
        (
            "pane.send_text",
            json!({ "pane_id": one, "text": "1", "sender": "Attached", "caller_pid": 1 }),
        ),
    ] {
        let said = home.api_response(None, method, params);
        assert_eq!(said["error"]["code"], "agent_asks", "{method}: {said}");
    }
    // A process in another pane.
    let said = run_in(
        &home,
        &panes[2],
        "other",
        &format!("pane send-text {one} 1"),
    );
    assert!(said.contains("agent_asks"), "{said}");
    // The agent itself.
    fs::write(
        home.file("say-one"),
        format!("{BIN} pane send-text {one} 1 > $HOME/own 2>&1; echo x > $HOME/own.done"),
    )
    .unwrap();
    wait_until("its own try", || home.file("own.done").exists());
    assert!(fs::read_to_string(home.file("own"))
        .unwrap()
        .contains("agent_asks"));
    std::thread::sleep(Duration::from_millis(500));
    assert_eq!(heard(), "");

    // The orchestrator, and it is told as an answer that was passed on.
    fs::write(
        home.file("say-master"),
        format!("{BIN} pane send-text {one} 2"),
    )
    .unwrap();
    wait_until("the orchestrator's answer", || heard() == "2");
    let history = home.api(None, "orchestration.history", json!({}));
    let answered = history["entries"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|entry| entry["kind"] == "answered")
        .collect::<Vec<_>>();
    assert_eq!(answered.len(), 1, "{history}");
    assert_eq!(answered[0]["from_pane_id"], panes[0].as_str());
    assert!(answered[0]["text"].as_str().unwrap().starts_with("2\n"));
    assert_eq!(answered[0]["source"], "orchestrator");

    // Nothing is asked any more, so everything is as before.
    report(&home, one, "idle");
    home.api(
        None,
        "pane.send_text",
        json!({ "pane_id": one, "text": "x" }),
    );
    wait_until("the text", || heard() == "2x");
}

/// A process that an agent left behind, with no pane among its parents. It asks
/// once for each line of its file, and writes down what it was told.
const LEFT_BEHIND: &str = r#"
use POSIX;
use IO::Socket::UNIX;
my ($socket, $asks, $told, $way) = @ARGV;
exit if fork;
POSIX::setsid() if $way eq 'setsid';
exit if fork;
sleep 1;
open my $in, '<', $asks; open my $out, '>', "$told.part";
while (my $line = <$in>) {
    my $to = IO::Socket::UNIX->new(Peer => $socket) or die;
    print $to $line; $to->flush;
    print $out scalar <$to>;
}
close $out; rename "$told.part", $told;
"#;

/// A report counts from a process in the pane it is about, and from nobody else.
#[test]
fn an_agent_reports_only_its_own_state() {
    let mut home = Home::new();
    home.start_server(None);
    let panes = panes(&home, 2);
    let one = panes[1].as_str();
    for pane in &panes {
        relay::start(&home.socket(None), pane);
    }
    home.api(None, "workspace.report_metadata", json!({
        "workspace_id": one.split(':').next().unwrap(), "source": "user:x", "tokens": { "a": "b" }
    }));
    report(&home, one, "blocked");
    let state = || home.api(None, "agent.get", json!({ "target": one }))["agent"].clone();
    assert_eq!(state()["agent_status"], "blocked");
    let reports = [
        (
            "pane.report_agent",
            json!({ "pane_id": one, "source": "custom:test", "agent": "claude", "state": "idle" }),
        ),
        (
            "pane.report_agent_session",
            json!({ "pane_id": one, "source": "orchestrator:claude", "agent": "claude", "agent_session_id": "stolen" }),
        ),
        (
            "pane.report_metadata",
            json!({ "pane_id": one, "source": "user:x", "title": "forged" }),
        ),
        (
            "pane.clear_agent_authority",
            json!({ "pane_id": one, "source": "custom:test" }),
        ),
        (
            "pane.release_agent",
            json!({ "pane_id": one, "source": "custom:test", "agent": "claude" }),
        ),
    ];
    let request = |method: &str, params: &Value| {
        let mut params = params.clone();
        // What is claimed counts for nothing.
        params["sender"] = json!("Attached");
        params["caller_pid"] = json!(home.pane_pid(None, one));
        json!({ "id": "r", "method": method, "params": params }).to_string()
    };
    let refused = |who: &str, said: &Value| {
        assert_eq!(said["error"]["code"], "not_your_pane", "{who}: {said}");
    };
    let mut asks = String::new();
    for (method, params) in &reports {
        let line = request(method, params);
        for (who, pane) in [
            ("the orchestrator", &panes[0]),
            ("another agent", &panes[2]),
        ] {
            refused(who, &relay::as_pane(&home.socket(None), pane, &line));
        }
        let mut claimed = params.clone();
        claimed["sender"] = json!("Attached");
        refused("outside", &home.api_response(None, method, claimed));
        asks += &format!("{line}\n");
    }
    // Cut off from its pane with a session of its own, as Claude's shell has one.
    fs::write(home.file("left.pl"), LEFT_BEHIND).unwrap();
    fs::write(home.file("asks"), &asks).unwrap();
    let left = |way: &str| {
        let told = home.file(&format!("told-{way}"));
        home.type_line(
            None,
            &panes[2],
            &format!(
                "perl $HOME/left.pl {} $HOME/asks {} {way}",
                home.socket(None).display(),
                told.display()
            ),
        );
        wait_until(way, || told.exists());
        let told = fs::read_to_string(told).unwrap();
        told.lines()
            .map(|line| serde_json::from_str::<Value>(line).unwrap())
            .collect::<Vec<_>>()
    };
    for way in ["fork", "setsid"] {
        let told = left(way);
        assert_eq!(told.len(), reports.len());
        told.iter().for_each(|said| refused(way, said));
    }
    assert_eq!(state()["agent_status"], "blocked");
    assert!(state().get("title").is_none() && state().get("agent_session").is_none());
    // From its own pane each of them counts.
    for (method, params) in &reports {
        let said = relay::as_pane(&home.socket(None), one, &request(method, params));
        assert!(said.get("error").is_none(), "{method}: {said}");
    }
}

/// The hook of 0.9.5 knows the old names only. It runs in the pane, so it counts.
#[test]
fn the_hook_of_before_still_reports_from_its_pane() {
    let mut home = Home::new();
    home.start_server(None);
    let panes = panes(&home, 1);
    let hook = fs::read_to_string(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/src/integration/assets/claude/orchestrator-agent-state.sh"
    ))
    .unwrap()
    .replace("ORCHESTRATOR_RT_", "BUILD_RT_")
    .replace("orchestrator:", "build:");
    fs::write(home.file("hook.sh"), hook).unwrap();
    fs::write(
        home.file("input"),
        json!({ "hook_event_name": "SessionStart", "session_id": "s-95", "source": "startup" })
            .to_string(),
    )
    .unwrap();
    fs::write(home.file("claude.pl"), FAKE_CLAUDE).unwrap();
    home.type_line(
        None,
        &panes[1],
        "(sh $HOME/hook.sh session < $HOME/input; exec -a claude perl $HOME/claude.pl)",
    );
    home.wait_for_pid_file("master");
    wait_until("its session", || {
        home.api_response(None, "agent.get", json!({ "target": panes[1] }))["result"]["agent"]
            ["agent_session"]["value"]
            == "s-95"
    });
}

/// Nobody makes itself the parent of another agent, by what it says or by a split
/// that names another's pane.
#[test]
fn an_agent_is_the_parent_only_of_whom_it_made() {
    let mut home = Home::new();
    let server = home.start_server(None);
    let mut panes = panes(&home, 2);
    panes.push(split_from(&home, &panes[2], "kid"));
    let names = ["victim", "evil", "kid"];
    let name = |panes: &[String]| {
        for (pane, name) in panes[1..].iter().zip(names) {
            report(&home, pane, "idle");
            home.api(
                None,
                "agent.rename",
                json!({ "target": pane, "name": name }),
            );
        }
    };
    name(&panes);
    let evil = |mark: &str, args: &str| run_in(&home, &panes[2], mark, args);
    // One that only reported, and one with a task of the orchestrator.
    for round in 0..2 {
        let mark = |what: &str| format!("{what}{round}");
        for args in [
            "task open victim mine",
            "task open victim mine --parent evil",
            "task open victim mine --parent victim",
            "task open kid mine --parent victim",
            "task open evil mine",
            "task open unknown mine",
            "task wait-user victim x",
            "task resume victim",
            "task note victim x",
            "task close victim x",
            "task drop victim x",
        ] {
            let said = evil(&mark(&args.replace(' ', "-")), args);
            assert!(said.contains("not_your_task"), "{args}: {said}");
        }
        if round == 0 {
            home.api(
                None,
                "task.open",
                json!({ "agent": "victim", "goal": "g", "parent": "evil" }),
            );
        }
    }
    // Its own, also when it says what is so anyway.
    let opened = evil("own", "task open kid part --parent evil");
    assert!(opened.contains("\"parent\":\"evil\""), "{opened}");
    // A split beside another's pane makes the maker the parent, and not the pane.
    let beside = evil(
        "beside",
        &format!("pane split {} --direction right --no-focus", panes[1]),
    );
    let beside: Value = serde_json::from_str(beside.trim()).unwrap();
    let beside = beside["result"]["pane"]["pane_id"]
        .as_str()
        .unwrap()
        .to_owned();
    report(&home, &beside, "idle");
    home.api(
        None,
        "agent.rename",
        json!({ "target": beside, "name": "beside" }),
    );
    let said = run_in(&home, &panes[1], "theirs", "task open beside mine");
    assert!(said.contains("not_your_task"), "{said}");
    assert!(evil("beside2", "task open beside mine").contains("\"parent\":\"evil\""));

    // It holds over a restart.
    // SAFETY: our own server.
    unsafe { libc::kill(server as libc::pid_t, libc::SIGTERM) };
    wait_until("its end", || !alive(server));
    home.start_server(None);
    let again: Vec<String> = panes
        .iter()
        .filter(|pane| {
            home.api_response(None, "pane.get", json!({ "pane_id": pane }))["error"].is_null()
        })
        .cloned()
        .collect();
    assert_eq!(again, panes, "the panes are restored");
    assert!(run_in(&home, &panes[2], "after", "task note kid looked").contains("looked"));
    let said = run_in(&home, &panes[2], "after2", "task drop victim x");
    assert!(said.contains("not_your_task"), "{said}");
}

/// Hooks do not read the answer. One that sent its report while the runtime had no
/// time for it, and ended, is known by what was seen when it connected.
#[test]
fn a_report_counts_though_its_process_has_ended() {
    let mut home = Home::new();
    let server = home.start_server(None);
    let panes = panes(&home, 1);
    fs::write(
        home.file("gone.pl"),
        r#"
use IO::Socket::UNIX;
my $to = IO::Socket::UNIX->new(Peer => $ARGV[0]) or die;
open F, '>', "$ENV{HOME}/connected"; print F $$; close F;
select undef, undef, undef, 0.05 until -e "$ENV{HOME}/go";
print $to qq({"id":"p","method":"agent.progress","params":{"done":3,"total":4,"now":"n"}}\n);
$to->flush;
"#,
    )
    .unwrap();
    home.type_line(
        None,
        &panes[1],
        &format!("perl $HOME/gone.pl {}", home.socket(None).display()),
    );
    let hook = home.wait_for_pid_file("connected");
    std::thread::sleep(Duration::from_millis(500));
    // SAFETY: our own server, which goes on below.
    unsafe { libc::kill(server as libc::pid_t, libc::SIGSTOP) };
    fs::write(home.file("go"), "").unwrap();
    // It is the pane's, so nobody waits for it but the pane's shell.
    let deadline = Instant::now() + Duration::from_secs(4);
    while alive(hook) && Instant::now() < deadline {
        std::thread::sleep(Duration::from_millis(20));
    }
    let ended = !alive(hook);
    unsafe { libc::kill(server as libc::pid_t, libc::SIGCONT) };
    assert!(ended, "the hook had not ended before it was looked at");
    wait_until("its report", || {
        let history = home.api(None, "orchestration.history", json!({}));
        let entries = history["entries"].as_array().unwrap().clone();
        entries
            .iter()
            .any(|entry| entry["kind"] == "progress" && entry["pane_id"] == panes[1].as_str())
    });
}

/// Opens a connection and gives it to another pane, or takes one and asks with it.
#[cfg(target_os = "macos")]
const HAND_OVER: &str = r#"
import json, os, socket, sys, time
home = os.environ['HOME']
way, server, at, asks, told = sys.argv[1:6]
lines = open(asks).read().splitlines()
def meet():
    while True:
        try:
            s = socket.socket(socket.AF_UNIX); s.connect(at); return s
        except OSError: time.sleep(0.05)
if way == 'open':
    for line in lines:
        held = socket.socket(socket.AF_UNIX); held.connect(server)
        time.sleep(0.2)
        hand = meet()
        socket.send_fds(hand, [b'x'], [held.fileno()])
        hand.recv(1)
else:
    door = socket.socket(socket.AF_UNIX); door.bind(at); door.listen(1)
    out = open(told + '.part', 'w')
    for line in lines:
        hand, _ = door.accept()
        _, fds, _, _ = socket.recv_fds(hand, 1, 1)
        with socket.socket(fileno=fds[0]) as s:
            s.sendall(line.encode() + b'\n')
            out.write(s.makefile().readline())
        hand.send(b'y'); hand.close()
    out.close(); os.rename(told + '.part', told)
"#;

/// Who opened a connection and who sends with it must each be allowed, for every
/// call that asks who it is.
// Linux names who connected, not who used the other end last.
#[cfg(target_os = "macos")]
#[test]
fn a_connection_that_was_handed_over_has_the_rights_of_neither_alone() {
    let mut home = Home::new();
    home.start_server(None);
    let panes = panes(&home, 3);
    let (one, two) = (panes[1].as_str(), panes[2].as_str());
    fs::write(
        home.file("claude.pl"),
        FAKE_CLAUDE
            .replace("/master\"", "/pid-$ENV{WHO}\"")
            .replace("/heard\"", "/heard-$ENV{WHO}\""),
    )
    .unwrap();
    fake_claude_command(&home);
    let asks = panes[3].as_str();
    start_agent(&home, asks, "asks");
    report(&home, asks, "blocked");
    let named = |pane: &str, name: &str| {
        report(&home, pane, "idle");
        home.api(
            None,
            "agent.rename",
            json!({ "target": pane, "name": name }),
        );
    };
    for (pane, name) in [(one, "one"), (two, "two")] {
        relay::start(&home.socket(None), pane);
        named(pane, name);
    }
    home.api(None, "task.open", json!({ "agent": "one", "goal": "g" }));
    home.api(None, "task.open", json!({ "agent": "two", "goal": "g" }));
    let of = |pane: &str| {
        vec![
            (
                "not_your_pane",
                "pane.report_agent",
                json!({ "pane_id": pane, "source": "custom:x", "agent": "claude", "state": "working" }),
            ),
            (
                "not_your_pane",
                "pane.report_agent_session",
                json!({ "pane_id": pane, "source": "orchestrator:claude", "agent": "claude", "agent_session_id": "x" }),
            ),
            (
                "not_your_pane",
                "pane.report_metadata",
                json!({ "pane_id": pane, "source": "user:x", "title": "x" }),
            ),
            (
                "not_your_pane",
                "pane.clear_agent_authority",
                json!({ "pane_id": pane, "source": "custom:test" }),
            ),
            (
                "not_your_pane",
                "pane.release_agent",
                json!({ "pane_id": pane, "source": "custom:test", "agent": "claude" }),
            ),
        ]
    };
    let task = |agent: &str| {
        vec![
            (
                "not_your_task",
                "task.open",
                json!({ "agent": "new", "goal": "g" }),
            ),
            (
                "not_your_task",
                "task.update",
                json!({ "agent": agent, "change": { "kind": "ask", "question": "q" } }),
            ),
            (
                "not_your_task",
                "task.close",
                json!({ "agent": agent, "result": "x", "drop": true }),
            ),
        ]
    };
    let calls =
        |mine: &[(&'static str, &'static str, Value)]| -> Vec<(&'static str, &'static str, Value)> {
            let mut calls = mine.to_vec();
            calls.extend([
                (
                    "not_an_agent",
                    "agent.progress",
                    json!({ "done": 1, "total": 2, "now": "forged" }),
                ),
                (
                    "not_master",
                    "agent.answer",
                    json!({ "target": asks, "option": "1", "question": "0" }),
                ),
                (
                    "agent_asks",
                    "pane.send_text",
                    json!({ "pane_id": asks, "text": "1" }),
                ),
                (
                    "agent_asks",
                    "pane.send_keys",
                    json!({ "pane_id": asks, "keys": ["1"] }),
                ),
                (
                    "agent_asks",
                    "pane.send_input",
                    json!({ "pane_id": asks, "text": "1", "keys": ["enter"] }),
                ),
                (
                    "agent_asks",
                    "agent.send_keys",
                    json!({ "target": asks, "keys": ["1"] }),
                ),
                ("not_the_person", "awake.set", json!({ "mode": "off" })),
                ("not_the_guard", "awake.guard", json!({})),
                ("", "agent.role", json!({})),
                (
                    "",
                    "pane.split",
                    json!({ "target_pane_id": one, "direction": "right", "focus": false }),
                ),
                (
                    "",
                    "agent.read",
                    json!({ "target": "asks", "source": "visible", "format": "text" }),
                ),
            ]);
            calls
        };
    fs::write(home.file("hand.py"), HAND_OVER).unwrap();
    let mut round = 0;
    let mut pass = |opener: &str, sender: &str, calls: &[(&str, &str, Value)]| {
        round += 1;
        let at = home.file(&format!("hand{round}"));
        let told = home.file(&format!("told{round}"));
        let asks = home.file(&format!("asks{round}"));
        let lines: String = calls
            .iter()
            .map(|(_, method, params)| {
                format!(
                    "{}\n",
                    json!({ "id": "h", "method": method, "params": params })
                )
            })
            .collect();
        fs::write(&asks, lines).unwrap();
        for (pane, way) in [(sender, "take"), (opener, "open")] {
            // No pane is the person, as whom this test speaks.
            if pane.is_empty() {
                let mut person = Command::new("/usr/bin/python3")
                    .arg(home.file("hand.py"))
                    .arg(way)
                    .args([&home.socket(None), &at, &asks, &told])
                    .spawn()
                    .unwrap();
                std::thread::spawn(move || person.wait());
                continue;
            }
            home.type_line(
                None,
                pane,
                &format!(
                    "/usr/bin/python3 $HOME/hand.py {way} {} {} {} {} 2>>$HOME/hand.err &",
                    home.socket(None).display(),
                    at.display(),
                    asks.display(),
                    told.display()
                ),
            );
        }
        wait_until("the answers", || told.exists());
        fs::read_to_string(told)
            .unwrap()
            .lines()
            .map(|line| serde_json::from_str::<Value>(line).unwrap())
            .collect::<Vec<_>>()
    };
    // The control: opened and sent in one pane, each of its own calls is allowed, so
    // the refusals below come from the two ends and from nothing else.
    let mut own = of(one);
    own.extend([
        (
            "",
            "agent.progress",
            json!({ "done": 1, "total": 2, "now": "own" }),
        ),
        (
            "",
            "task.update",
            json!({ "agent": "one", "change": { "kind": "ask", "question": "own" } }),
        ),
        ("", "agent.role", json!({})),
    ]);
    let told = pass(one, one, &own);
    assert_eq!(told.len(), own.len());
    for ((_, method, _), said) in own.iter().zip(&told) {
        assert!(said["error"].is_null(), "control {method}: {said}");
    }
    assert_eq!(told.last().unwrap()["result"]["role"], "agent");
    named(one, "one");
    let told = pass(&panes[0], &panes[0], &[("", "agent.role", json!({}))]);
    assert_eq!(told[0]["result"]["role"], "orchestrator", "{told:?}");
    // The person at both ends may, with a pane at either end nobody may.
    let awake = [
        ("not_the_person", "awake.set", json!({ "mode": "off" })),
        ("not_the_guard", "awake.guard", json!({})),
    ];
    let told = pass("", "", &awake);
    assert!(told[0]["error"].is_null(), "the person alone: {told:?}");
    assert_eq!(told[1]["error"]["code"], "not_the_guard", "{told:?}");
    for (opener, sender) in [
        ("", one),
        (one, ""),
        ("", &panes[0][..]),
        (&panes[0][..], ""),
    ] {
        let told = pass(opener, sender, &awake);
        for ((code, method, _), said) in awake.iter().zip(&told) {
            assert_eq!(
                said["error"]["code"], *code,
                "{method} {opener:?} {sender:?}: {said}"
            );
        }
    }
    let mut refused = |opener: &str, sender: &str, mine: &[(&'static str, &'static str, Value)]| {
        let calls = calls(mine);
        let told = pass(opener, sender, &calls);
        assert_eq!(told.len(), calls.len());
        for ((code, method, _), said) in calls.iter().zip(&told) {
            match *code {
                "" => assert!(said["error"].is_null(), "{method}: {said}"),
                code => assert_eq!(said["error"]["code"], code, "{method}: {said}"),
            }
            if *method == "agent.role" {
                assert_eq!(said["result"]["role"], "outside", "{said}");
            }
            if *method == "pane.split" {
                // Nobody made it, so nobody is its parent.
                let made = &said["result"]["pane"]["pane_id"];
                let history = home.api(None, "orchestration.history", json!({}));
                let entries = history["entries"].as_array().unwrap().clone();
                let spawned = entries
                    .iter()
                    .find(|entry| entry["kind"] == "spawned" && entry["pane_id"] == *made)
                    .unwrap();
                assert!(spawned["from_pane_id"].is_null(), "{spawned}");
                let by = spawned["by"].as_str().unwrap();
                assert!(by.starts_with("opened by "), "{by}");
            }
        }
    };
    // Either way round, about the opener's own and about the sender's own.
    let mine: Vec<_> = [of(one), of(two), task("one"), task("two")].concat();
    refused(one, two, &mine);
    // The orchestrator opens, another agent sends, and the other way round.
    let mine: Vec<_> = [of(&panes[0]), task("one")].concat();
    refused(&panes[0], two, &mine);
    refused(two, &panes[0], &task("one"));
    let history = home
        .api(None, "orchestration.history", json!({}))
        .to_string();
    assert!(
        !history.contains("forged") && !history.contains("\"answered\""),
        "{history}"
    );
    let heard = fs::read_to_string(home.file("heard-asks")).unwrap_or_default();
    assert_eq!(heard, "", "nothing was typed into the question");

    // Anyone may prompt, and a prompt says who it is from only when that is one.
    report(&home, asks, "idle");
    let prompt = [(
        "",
        "agent.prompt",
        json!({ "target": asks, "text": "handed over" }),
    )];
    let said = pass(one, two, &prompt);
    assert!(said[0]["error"].is_null(), "{said:?}");
    let history = home.api(None, "orchestration.history", json!({}));
    let entries = history["entries"].as_array().unwrap().clone();
    let prompted = entries
        .iter()
        .find(|entry| entry["kind"] == "prompted" && entry["text"] == "handed over")
        .unwrap();
    assert!(prompted["from_pane_id"].is_null(), "{prompted}");
    let by = prompted["by"].as_str().unwrap();
    assert!(
        by.starts_with("opened by ") && by.contains(", sent by "),
        "{by}"
    );
    assert!(
        !entries.iter().any(|entry| entry["kind"] == "read"),
        "nobody read"
    );
}

/// Whether the Mac lists the process as one that keeps it from idle sleep.
#[cfg(target_os = "macos")]
fn keeps_awake(pid: u32) -> bool {
    let output = Command::new("/usr/bin/pmset")
        .args(["-g", "assertions"])
        .output()
        .unwrap();
    String::from_utf8_lossy(&output.stdout).lines().any(|line| {
        line.contains(&format!("pid {pid}(")) && line.contains("PreventUserIdleSystemSleep")
    })
}

#[cfg(target_os = "macos")]
#[test]
fn the_mac_is_kept_awake_while_an_agent_works_and_not_a_second_longer() {
    let mut home = Home::new();
    let server = home.start_server(None);
    let panes = panes(&home, 2);
    assert!(!keeps_awake(server));
    report(&home, &panes[1], "working");
    wait_until("the hold", || keeps_awake(server));
    report(&home, &panes[1], "idle");
    let ended = Instant::now();
    wait_until("the release", || !keeps_awake(server));
    assert!(
        ended.elapsed() < Duration::from_secs(1),
        "{:?}",
        ended.elapsed()
    );
}

/// Finding 75. It ended its turn and waits for its own compile.
#[cfg(target_os = "macos")]
#[test]
fn an_agent_that_waits_for_its_own_job_keeps_the_mac_awake_until_the_wait_ends() {
    let mut home = Home::new();
    let server = home.start_server(None);
    let panes = panes(&home, 2);
    report(&home, &panes[1], "idle");
    home.api(
        None,
        "agent.rename",
        json!({ "target": panes[1], "name": "waits" }),
    );
    home.api(None, "task.open", json!({ "agent": "waits", "goal": "g" }));
    run_in(&home, &panes[1], "n", "progress 1 5 x");
    run_in(&home, &panes[1], "w", "task wait waits 10 compile");
    wait_until("the hold", || keeps_awake(server));
    let holders = home.api(None, "awake.get", json!({}))["awake"]["holders"].clone();
    assert_eq!(holders, json!(["waits (waits)"]));
    run_in(&home, &panes[1], "r", "task resume waits");
    wait_until("the release", || !keeps_awake(server));
}

#[cfg(target_os = "macos")]
#[test]
fn a_killed_runtime_holds_nothing_and_the_next_one_goes_on() {
    let mut home = Home::new();
    let server = home.start_server(None);
    home.api(None, "awake.set", json!({ "mode": "always" }));
    wait_until("the hold", || keeps_awake(server));
    unsafe { libc::kill(server as libc::pid_t, libc::SIGKILL) };
    wait_until("the release", || !keeps_awake(server));
    // Its socket still takes a connection until it is gone.
    wait_until("its end", || !alive(server));
    let next = home.start_server(None);
    wait_until("the hold again", || keeps_awake(next));
    home.api(None, "awake.set", json!({ "mode": "off" }));
    wait_until("the release", || !keeps_awake(next));
}

/// The processes that the server itself started as guards of the lid.
#[cfg(target_os = "macos")]
fn lid_guards(server: u32) -> Vec<u32> {
    let output = Command::new("/bin/ps")
        .args(["-axo", "pid=,ppid=,command="])
        .output()
        .unwrap();
    String::from_utf8_lossy(&output.stdout)
        .lines()
        .filter(|line| line.contains("__lid-guard"))
        .filter_map(|line| {
            let mut words = line.split_whitespace();
            let pid = words.next()?.parse().ok()?;
            (words.next()?.parse() == Ok(server)).then_some(pid)
        })
        .collect()
}

/// A file stands for the Mac's setting. Nothing here touches that setting.
#[cfg(target_os = "macos")]
#[test]
fn the_lid_is_let_go_of_whoever_is_killed() {
    let mut home = Home::new();
    let file = home.file("lid");
    let path: &'static str = Box::leak(file.display().to_string().into_boxed_str());
    home.server_env.push(("ORCHESTRATOR_RT_TEST_LID", path));
    let lid = || fs::read_to_string(&file).unwrap_or_default();
    let kill = |pid: u32, signal| unsafe { libc::kill(pid as libc::pid_t, signal) };

    let server = home.start_server(None);
    assert_eq!(lid(), "", "nothing is touched without a mark");
    home.api(None, "awake.set", json!({ "mode": "always", "lid": true }));
    wait_until("the lid", || lid() == "1");
    home.api(None, "awake.set", json!({ "lid": false }));
    wait_until("the release", || lid() == "0");
    wait_until("no guard", || lid_guards(server).is_empty());

    // The runtime is killed.
    home.api(None, "awake.set", json!({ "lid": true }));
    wait_until("the lid", || lid() == "1");
    kill(server, libc::SIGKILL);
    let killed = Instant::now();
    wait_until("the release", || lid() == "0");
    assert!(
        killed.elapsed() < Duration::from_secs(1),
        "{:?}",
        killed.elapsed()
    );

    wait_until("its end", || !alive(server));

    // The guard is killed. The runtime clears and starts another.
    let server = home.start_server(None);
    home.api(None, "awake.set", json!({ "lid": true }));
    wait_until("the lid", || lid() == "1");
    let guard = lid_guards(server)[0];
    kill(guard, libc::SIGKILL);
    wait_until("another guard", || {
        lid_guards(server)
            .first()
            .is_some_and(|next| *next != guard)
    });
    wait_until("the lid", || lid() == "1");

    // A signal that ends the guard politely clears too, and the runtime goes on.
    let guard = lid_guards(server)[0];
    kill(guard, libc::SIGTERM);
    wait_until("another guard", || {
        lid_guards(server)
            .first()
            .is_some_and(|next| *next != guard)
    });

    // Both at once. The next runtime clears what they left.
    home.api(None, "awake.get", json!({}));
    wait_until("the lid", || lid() == "1");
    let guard = lid_guards(server)[0];
    kill(guard, libc::SIGSTOP);
    kill(server, libc::SIGKILL);
    kill(guard, libc::SIGKILL);
    std::thread::sleep(Duration::from_secs(1));
    assert_eq!(lid(), "1", "left on, as nobody is there");
    wait_until("its end", || !alive(server));
    let settings = home.dir.clone();
    remove_awake_settings(&settings);
    home.start_server(None);
    wait_until("the release", || lid() == "0");
}

/// An upgrade hands over to a new runtime, which holds what the old one held.
#[cfg(target_os = "macos")]
#[test]
fn an_upgrade_goes_on_with_the_hold_and_the_old_runtime_keeps_nothing() {
    let mut home = Home::new();
    let file = home.file("lid");
    let path: &'static str = Box::leak(file.display().to_string().into_boxed_str());
    home.server_env.push(("ORCHESTRATOR_RT_TEST_LID", path));
    let lid = || fs::read_to_string(&file).unwrap_or_default();
    let old = home.start_server(None);
    home.open_pane(None);
    home.api(None, "awake.set", json!({ "mode": "always", "lid": true }));
    wait_until("the hold", || keeps_awake(old) && lid() == "1");

    home.api(None, "server.live_handoff", json!({}));
    let mut next = old;
    wait_until("the next runtime", || {
        next = home.server_pid(None).unwrap_or(old);
        next != old
    });
    wait_until("the old one's release", || !keeps_awake(old));
    wait_until("no old guard", || lid_guards(old).is_empty());
    wait_until("the hold again", || keeps_awake(next));
    // Past the old one's clearing.
    std::thread::sleep(Duration::from_secs(2));
    assert_eq!(lid(), "1");
    let marks = Command::new("/usr/bin/find")
        .arg(&home.dir)
        .args(["-name", "lid-held"])
        .output()
        .unwrap();
    assert!(!marks.stdout.is_empty(), "on without a mark");

    home.api(None, "awake.set", json!({ "mode": "off" }));
    wait_until("the release", || !keeps_awake(next) && lid() == "0");
}

/// A server whose lid is a file, and that file. Nothing here touches the Mac's setting.
#[cfg(target_os = "macos")]
fn with_lid(home: &mut Home) -> PathBuf {
    let file = home.file("lid");
    let path: &'static str = Box::leak(file.display().to_string().into_boxed_str());
    home.server_env.push(("ORCHESTRATOR_RT_TEST_LID", path));
    file
}

#[cfg(target_os = "macos")]
fn is(file: &Path, what: &str) -> bool {
    fs::read_to_string(file).unwrap_or_default() == what
}

/// Findings 69 and 70. A guard that takes 3 s for each answer, as under load and at the
/// first start of a new binary.
#[cfg(target_os = "macos")]
#[test]
fn a_late_guard_is_not_ended_and_holds_the_loop_up_for_nothing() {
    let mut home = Home::new();
    let lid = with_lid(&mut home);
    fs::write(lid.with_extension("slow-set"), "3000").unwrap();
    let server = home.start_server(None);
    home.api(None, "awake.set", json!({ "mode": "always", "lid": true }));
    let start = Instant::now();
    let mut calls = 0;
    while start.elapsed() < Duration::from_secs(6) {
        home.api(None, "awake.get", json!({}));
        calls += 1;
        assert!(!is(&lid, "0"), "let go of for no reason");
    }
    assert!(calls > 40, "{calls} calls in 6 s");
    wait_until("the lid", || is(&lid, "1"));
    let guard = lid_guards(server);
    let start = Instant::now();
    while start.elapsed() < Duration::from_secs(8) {
        assert!(is(&lid, "1"), "let go of for no reason");
        std::thread::sleep(Duration::from_millis(20));
    }
    assert_eq!(lid_guards(server), guard, "the same guard");
    let held = home.api(None, "awake.get", json!({}));
    assert_eq!(held["awake"]["lid_now"], true, "{held}");
    assert!(held["awake"].get("lid_why").is_none(), "{held}");
}

/// Finding 71.
#[cfg(target_os = "macos")]
#[test]
fn a_release_that_fails_is_tried_again_and_is_not_shown_as_done() {
    let mut home = Home::new();
    let lid = with_lid(&mut home);
    home.start_server(None);
    home.api(None, "awake.set", json!({ "mode": "always", "lid": true }));
    wait_until("the lid", || is(&lid, "1"));
    wait_until("the word of it", || {
        home.api(None, "awake.get", json!({}))["awake"]["lid_now"] == true
    });
    let refused = lid.with_extension("no-clear");
    fs::write(&refused, "").unwrap();
    home.api(None, "awake.set", json!({ "mode": "off", "lid": false }));
    let awake = || home.api(None, "awake.get", json!({}))["awake"].clone();
    wait_until("the word of it", || awake()["lid_not_released"] == true);
    assert_eq!(awake()["lid_now"], true);
    std::thread::sleep(Duration::from_secs(3));
    assert!(awake()["lid_not_released"] == true && is(&lid, "1"));
    fs::remove_file(&refused).unwrap();
    wait_until("the release", || is(&lid, "0"));
    wait_until("the word of it", || awake()["lid_not_released"] == false);
    assert_eq!(awake()["lid_now"], false);
    // With nothing else to hold, so that no look comes by itself.
    for step in [
        "the person set",
        "the lid is being set",
        "the lid is held",
        "could NOT be released",
        "the lid is released",
    ] {
        wait_until(step, || {
            home.api(None, "orchestration.history", json!({}))
                .to_string()
                .contains(step)
        });
    }
}

/// The loop alone hangs, the thread that feeds the guard goes on.
#[cfg(target_os = "macos")]
#[test]
fn a_hung_loop_does_not_keep_the_lid() {
    let mut home = Home::new();
    let lid = with_lid(&mut home);
    let hang = home.file("hang");
    let path: &'static str = Box::leak(hang.display().to_string().into_boxed_str());
    home.server_env.push(("ORCHESTRATOR_RT_TEST_HANG", path));
    home.start_server(None);
    home.api(None, "awake.set", json!({ "mode": "always", "lid": true }));
    wait_until("the lid", || is(&lid, "1"));
    fs::write(&hang, "").unwrap();
    wait_until("the release", || is(&lid, "0"));
    fs::remove_file(&hang).unwrap();
    wait_until("the lid again", || is(&lid, "1"));
}

/// Finding 77. They share one setting. Who releases clears it, and the other sets it again.
#[cfg(target_os = "macos")]
#[test]
fn two_runtimes_on_one_lid_set_it_again() {
    let (mut one, mut two) = (Home::new(), Home::new());
    let lid = with_lid(&mut one);
    let path: &'static str = Box::leak(lid.display().to_string().into_boxed_str());
    two.server_env.push(("ORCHESTRATOR_RT_TEST_LID", path));
    for home in [&mut one, &mut two] {
        home.start_server(None);
        home.api(None, "awake.set", json!({ "mode": "always", "lid": true }));
        wait_until("the lid", || {
            home.api(None, "awake.get", json!({}))["awake"]["lid_now"] == true
        });
    }
    one.api(None, "awake.set", json!({ "lid": false }));
    wait_until("its release", || {
        one.api(None, "awake.get", json!({}))["awake"]["lid_now"] == false
    });
    wait_until("the other's hold", || is(&lid, "1"));
    std::thread::sleep(Duration::from_secs(2));
    assert!(is(&lid, "1"));
    two.api(None, "awake.set", json!({ "lid": false }));
    wait_until("the last release", || is(&lid, "0"));
}

/// Finding 72. A program that is no runtime starts the guard and feeds it.
#[cfg(target_os = "macos")]
#[test]
fn nobody_but_a_runtime_feeds_the_guard() {
    let mut home = Home::new();
    let lid = with_lid(&mut home);
    home.start_server(None);
    fs::write(&lid, "x").unwrap();
    let mut guard = home
        .command(&["__lid-guard"])
        .arg(home.socket(None))
        .env("ORCHESTRATOR_RT_TEST_LID", &lid)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    guard.stdin.as_mut().unwrap().write_all(b"1").unwrap();
    let mut said = [0];
    guard
        .stdout
        .as_mut()
        .unwrap()
        .read_exact(&mut said)
        .unwrap();
    assert_eq!(&said, b"0");
    drop(guard.stdin.take());
    guard.wait().unwrap();
    assert!(is(&lid, "x"), "set or cleared");
}

/// Finding 97. A socket of its own that says yes to everything, of a program that is no
/// runtime.
#[cfg(target_os = "macos")]
#[test]
fn a_socket_that_says_yes_is_no_runtime() {
    let home = Home::new();
    let lid = home.file("lid");
    fs::write(&lid, "x").unwrap();
    let socket = home.file("yes.sock");
    let listener = std::os::unix::net::UnixListener::bind(&socket).unwrap();
    std::thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(mut stream) = stream else { return };
            let _ = stream.write_all(b"{\"id\":\"guard\",\"result\":{\"type\":\"ok\"}}\n");
        }
    });
    let mut guard = home
        .command(&["__lid-guard"])
        .arg(&socket)
        .env("ORCHESTRATOR_RT_TEST_LID", &lid)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    guard.stdin.as_mut().unwrap().write_all(b"1").unwrap();
    let mut said = [0];
    let read = guard.stdout.as_mut().unwrap().read(&mut said).unwrap();
    assert!(read == 0 || &said == b"0");
    drop(guard.stdin.take());
    guard.wait().unwrap();
    assert!(is(&lid, "x"), "set or cleared");
}

/// Finding 97. A program in a pane has the runtime as its parent and is the same program,
/// and is not the guard that the runtime started.
#[cfg(target_os = "macos")]
#[test]
fn a_pane_that_becomes_a_guard_is_told_no() {
    let mut home = Home::new();
    let lid = with_lid(&mut home);
    let server = home.start_server(None);
    let panes = panes(&home, 2);
    fs::write(&lid, "x").unwrap();
    home.type_line(
        None,
        &panes[1],
        &format!(
            "echo $$ > $HOME/pid; ORCHESTRATOR_RT_TEST_LID={} exec {BIN} __lid-guard {}",
            lid.display(),
            home.socket(None).display()
        ),
    );
    let pid = home.wait_for_pid_file("pid");
    wait_until("the guard of the pane", || {
        lid_guards(server).contains(&pid)
    });
    home.type_line(None, &panes[1], "1111");
    wait_until("its end", || {
        assert!(is(&lid, "x"), "set or cleared by a pane");
        !lid_guards(server).contains(&pid)
    });
    assert!(is(&lid, "x"));

    // Beside the real guard, which goes on.
    home.api(None, "awake.set", json!({ "mode": "always", "lid": true }));
    wait_until("the lid", || is(&lid, "1"));
    let guard = lid_guards(server);
    let pane = home.open_pane(None);
    home.type_line(
        None,
        &pane,
        &format!(
            "echo $$ > $HOME/pid2; ORCHESTRATOR_RT_TEST_LID={} exec {BIN} __lid-guard {}",
            lid.display(),
            home.socket(None).display()
        ),
    );
    let pid = home.wait_for_pid_file("pid2");
    wait_until("the guard of the pane", || {
        lid_guards(server).contains(&pid)
    });
    home.type_line(None, &pane, "1111");
    wait_until("its end", || {
        assert!(is(&lid, "1"), "cleared by a pane");
        !lid_guards(server).contains(&pid)
    });
    assert_eq!(lid_guards(server), guard);
    let asked = home.api_response(None, "awake.guard", json!({}));
    assert_eq!(asked["error"]["code"], "not_the_guard", "{asked}");
}

/// Finding 109. The parent is a runtime and the same program, but the socket that says
/// yes is another's.
#[cfg(target_os = "macos")]
#[test]
fn a_pane_that_names_another_socket_is_no_guard() {
    let mut home = Home::new();
    let lid = with_lid(&mut home);
    let server = home.start_server(None);
    let panes = panes(&home, 2);
    fs::write(&lid, "x").unwrap();
    let socket = home.file("yes.sock");
    let listener = std::os::unix::net::UnixListener::bind(&socket).unwrap();
    let asked = std::sync::Arc::new(AtomicU32::new(0));
    let count = asked.clone();
    std::thread::spawn(move || {
        for stream in listener.incoming() {
            let Ok(mut stream) = stream else { return };
            count.fetch_add(1, Ordering::Relaxed);
            let _ = stream.write_all(b"{\"id\":\"guard\",\"result\":{\"type\":\"ok\"}}\n");
        }
    });
    home.type_line(
        None,
        &panes[1],
        &format!(
            "echo $$ > $HOME/pid; ORCHESTRATOR_RT_TEST_LID={} exec {BIN} __lid-guard {}",
            lid.display(),
            socket.display()
        ),
    );
    let pid = home.wait_for_pid_file("pid");
    wait_until("the guard of the pane", || {
        lid_guards(server).contains(&pid)
    });
    home.type_line(None, &panes[1], "1111");
    wait_until("its question", || asked.load(Ordering::Relaxed) > 0);
    let start = Instant::now();
    while start.elapsed() < Duration::from_secs(7) {
        assert!(is(&lid, "x"), "set or cleared by a pane");
        std::thread::sleep(Duration::from_millis(50));
    }
}

/// Finding 109. One that says yes, once or again and again, and dies soon does not begin
/// anew each time.
#[cfg(target_os = "macos")]
#[test]
fn a_guard_that_says_yes_and_dies_is_tried_more_seldom() {
    for yeses in [1, 2] {
        let mut home = Home::new();
        let lid = with_lid(&mut home);
        fs::write(lid.with_extension("die"), yeses.to_string()).unwrap();
        let tries = lid.with_extension("tries");
        fs::write(&tries, "").unwrap();
        home.start_server(None);
        home.api(None, "awake.set", json!({ "mode": "always", "lid": true }));
        wait_until("the first try", || !is(&tries, ""));
        std::thread::sleep(Duration::from_secs(30));
        // One more set than yeses in each life, and 1, 2, 4, 8 and 16 s between the lives.
        let lives = fs::read_to_string(&tries).unwrap().len() / (yeses + 1);
        assert!((2..=6).contains(&lives), "{lives} lives, {yeses} yes");
    }
}

/// Finding 98. A guard that refuses is tried ever more seldom, and written down once.
#[cfg(target_os = "macos")]
#[test]
fn a_guard_that_refuses_is_tried_more_seldom_and_written_down_once() {
    let mut home = Home::new();
    let lid = with_lid(&mut home);
    fs::write(lid.with_extension("no-set"), "").unwrap();
    let tries = lid.with_extension("tries");
    fs::write(&tries, "").unwrap();
    home.start_server(None);
    home.api(None, "awake.set", json!({ "mode": "always", "lid": true }));
    wait_until("the first try", || !is(&tries, ""));
    std::thread::sleep(Duration::from_secs(14));
    // After 1, 2, 4 and 8 s.
    let count = fs::read_to_string(&tries).unwrap().len();
    assert!((2..=5).contains(&count), "{count} tries");
    let history = home
        .api(None, "orchestration.history", json!({}))
        .to_string();
    for step in ["the lid is being set", "the lid is refused"] {
        assert_eq!(history.matches(step).count(), 1, "{history}");
    }
    // A release does not wait for the pauses, and a guard that works is taken.
    fs::remove_file(lid.with_extension("no-set")).unwrap();
    wait_until("the lid", || is(&lid, "1"));
    home.api(None, "awake.set", json!({ "lid": false }));
    let asked = Instant::now();
    wait_until("the release", || is(&lid, "0"));
    assert!(
        asked.elapsed() < Duration::from_secs(5),
        "{:?}",
        asked.elapsed()
    );
}

/// Finding 72. A file that someone wrote does not hold a closed lid, not at a start and
/// not in an upgrade.
#[cfg(target_os = "macos")]
#[test]
fn a_written_file_does_not_switch_the_lid_on() {
    let mut home = Home::new();
    let lid = with_lid(&mut home);
    let old = home.start_server(None);
    home.api(None, "awake.set", json!({ "mode": "always" }));
    wait_until("the hold", || keeps_awake(old));
    let found = Command::new("/usr/bin/find")
        .arg(&home.dir)
        .args(["-name", "awake.json"])
        .output()
        .unwrap();
    let file = PathBuf::from(String::from_utf8(found.stdout).unwrap().trim());
    let evil = r#"{"mode":"always","display":false,"lid":true,"lid_on_battery":true}"#;
    fs::write(&file, evil).unwrap();
    home.open_pane(None);
    home.api(None, "server.live_handoff", json!({}));
    let mut next = old;
    wait_until("the next runtime", || {
        next = home.server_pid(None).unwrap_or(old);
        next != old
    });
    wait_until("its hold", || keeps_awake(next));
    let awake = home.api(None, "awake.get", json!({}))["awake"].clone();
    assert!(
        awake["lid"] == false && awake["lid_on_battery"] == false,
        "{awake}"
    );
    fs::write(&file, evil).unwrap();
    // SAFETY: our own server.
    unsafe { libc::kill(next as libc::pid_t, libc::SIGKILL) };
    wait_until("its end", || !keeps_awake(next) && !alive(next));
    let last = home.start_server(None);
    wait_until("its hold", || keeps_awake(last));
    let awake = home.api(None, "awake.get", json!({}))["awake"].clone();
    assert!(
        awake["lid"] == false && awake["lid_on_battery"] == false,
        "{awake}"
    );
    assert!(!is(&lid, "1"));
}

/// The runtime hangs. Its guard hears nothing and lets go.
#[cfg(target_os = "macos")]
#[test]
fn a_hung_runtime_does_not_keep_the_lid() {
    let mut home = Home::new();
    let file = home.file("lid");
    let path: &'static str = Box::leak(file.display().to_string().into_boxed_str());
    home.server_env.push(("ORCHESTRATOR_RT_TEST_LID", path));
    let lid = || fs::read_to_string(&file).unwrap_or_default();
    let server = home.start_server(None);
    home.api(None, "awake.set", json!({ "mode": "always", "lid": true }));
    wait_until("the lid", || lid() == "1");
    // SAFETY: our own server.
    unsafe { libc::kill(server as libc::pid_t, libc::SIGSTOP) };
    wait_until("the release", || lid() == "0");
    unsafe { libc::kill(server as libc::pid_t, libc::SIGCONT) };
    wait_until("the lid again", || lid() == "1");
}

/// So that the next runtime starts with nothing to hold.
#[cfg(target_os = "macos")]
fn remove_awake_settings(dir: &Path) {
    let mut folders = vec![dir.to_owned()];
    while let Some(folder) = folders.pop() {
        for entry in fs::read_dir(folder).unwrap().flatten() {
            let path = entry.path();
            if path.is_dir() && !path.is_symlink() {
                folders.push(path);
            } else if path.file_name().is_some_and(|name| name == "awake.json") {
                fs::remove_file(path).unwrap();
            }
        }
    }
}

/// A sleep is a file here that says how long the Mac slept. One was cut off, one ended
/// its turn, one was stopped with Escape, and the orchestrator was cut off too.
#[test]
fn only_an_agent_that_a_sleep_cut_off_goes_on() {
    let mut home = Home::new();
    let slept = home.file("slept");
    fs::write(&slept, "0").unwrap();
    let path: &'static str = Box::leak(slept.display().to_string().into_boxed_str());
    home.server_env.push(("ORCHESTRATOR_RT_TEST_SLEPT", path));
    home.start_server(None);
    let panes = panes(&home, 3);
    fs::write(
        home.file("claude.pl"),
        FAKE_CLAUDE
            .replace("/master\"", "/pid-$ENV{WHO}\"")
            .replace("/heard\"", "/heard-$ENV{WHO}\"")
            .replace(
                "$| = 1;",
                "$| = 1; if (-e \"$ENV{HOME}/error-$ENV{WHO}\") { print \"  \\xe2\\x8e\\xbf  API Error: Your computer went to sleep mid-response.\\r\\n\"; }",
            ),
    )
    .unwrap();
    fake_claude_command(&home);
    let names = ["master", "cut", "ended", "stopped"];
    for who in ["master", "cut", "stopped"] {
        fs::write(home.file(&format!("error-{who}")), "").unwrap();
    }
    for (pane, who) in panes.iter().zip(names) {
        start_agent(&home, pane, who);
    }
    let heard =
        |who: &str| fs::read_to_string(home.file(&format!("heard-{who}"))).unwrap_or_default();
    for pane in &panes {
        report(&home, pane, "working");
    }
    // They must have been seen at work, and again after the sleep.
    std::thread::sleep(Duration::from_secs(7));
    fs::write(&slept, "3600000").unwrap();
    std::thread::sleep(Duration::from_secs(7));
    home.api(
        None,
        "pane.send_keys",
        json!({ "pane_id": panes[3], "keys": ["Escape"] }),
    );
    for pane in &panes {
        report(&home, pane, "idle");
    }
    wait_until("the prompt", || {
        heard("cut").contains("your work was cut off")
    });
    std::thread::sleep(Duration::from_secs(8));
    for who in ["master", "ended", "stopped"] {
        assert!(!heard(who).contains("Mac slept"), "{who}: {}", heard(who));
    }
    assert_eq!(heard("cut").matches("your work was cut off").count(), 1);
}

/// Its task is open and n is below m, so it would be woken for that too.
#[test]
fn an_agent_that_a_sleep_cut_off_is_not_woken_as_well() {
    let mut home = Home::new();
    let slept = home.file("slept");
    fs::write(&slept, "0").unwrap();
    let path: &'static str = Box::leak(slept.display().to_string().into_boxed_str());
    home.server_env.push(("ORCHESTRATOR_RT_TEST_SLEPT", path));
    home.start_server(None);
    let panes = panes(&home, 1);
    fs::write(
        home.file("claude.pl"),
        FAKE_CLAUDE
            .replace("/master\"", "/pid-$ENV{WHO}\"")
            .replace("/heard\"", "/heard-$ENV{WHO}\"")
            .replace(
                "$| = 1;",
                "$| = 1; if (-e \"$ENV{HOME}/error-$ENV{WHO}\") { print \"  \\xe2\\x8e\\xbf  API Error: Your computer went to sleep mid-response.\\r\\n\"; }",
            ),
    )
    .unwrap();
    fake_claude_command(&home);
    fs::write(home.file("error-cut"), "").unwrap();
    for (pane, who) in panes.iter().zip(["master", "cut"]) {
        start_agent(&home, pane, who);
    }
    home.api(None, "task.open", json!({ "agent": "cut", "goal": "g" }));
    let progress = json!({ "id": "p", "method": "agent.progress",
        "params": { "done": 1, "total": 3, "now": "half" } });
    let said = relay::as_pane(&home.socket(None), &panes[1], &progress.to_string());
    assert!(said["error"].is_null(), "{said}");
    let heard = || fs::read_to_string(home.file("heard-cut")).unwrap_or_default();
    report(&home, &panes[1], "working");
    std::thread::sleep(Duration::from_secs(7));
    fs::write(&slept, "3600000").unwrap();
    std::thread::sleep(Duration::from_secs(7));
    report(&home, &panes[1], "idle");
    wait_until("the prompt", || heard().contains("your work was cut off"));
    std::thread::sleep(Duration::from_secs(8));
    assert!(!heard().contains("1/3"), "{}", heard());
    // After its tries, at looks 5 s apart, the sleep lets go, about 50 s in.
    std::thread::sleep(Duration::from_secs(20));
    wait_until("the wake", || heard().contains("1/3"));
}

/// An agent, and the orchestrator too, only reads it.
#[test]
fn only_the_person_changes_whether_the_mac_stays_awake() {
    let mut home = Home::new();
    home.start_server(None);
    let panes = panes(&home, 2);
    for pane in &panes {
        for params in [
            json!({ "mode": "always" }),
            json!({ "mode": "off" }),
            json!({ "lid": true, "lid_on_battery": true }),
            json!({ "caller_pid": std::process::id(), "mode": "always" }),
        ] {
            let request = json!({ "id": "t", "method": "awake.set", "params": params });
            let said = relay::as_pane(&home.socket(None), pane, &request.to_string());
            assert_eq!(said["error"]["code"], "not_the_person", "{pane} {said}");
        }
    }
    let request = json!({ "id": "t", "method": "awake.get", "params": {} });
    let read = relay::as_pane(&home.socket(None), &panes[1], &request.to_string());
    assert_eq!(read["result"]["awake"]["mode"], "while_working");
    assert_eq!(read["result"]["awake"]["lid"], false);
    for params in [
        json!({ "mode": "until" }),
        json!({ "mode": "until", "until_ms": 0 }),
        json!({ "mode": "until", "until_ms": u64::MAX }),
        json!({ "mode": "always", "until_ms": 1 }),
        json!({ "mode": "ALWAYS" }),
        json!({ "mode": "until", "until_ms": -1 }),
        json!({ "lid": "yes" }),
    ] {
        let said = home.api_response(None, "awake.set", params.clone());
        assert!(said.get("error").is_some(), "{params}: {said}");
    }
    let read = home.api(None, "awake.get", json!({}));
    assert_eq!(read["awake"]["mode"], "while_working");
}

/// Of a process that nothing is known of, notes are taken and nothing else.
#[test]
fn what_an_agent_left_behind_is_nobody() {
    let mut home = Home::new();
    home.start_server(None);
    let panes = panes(&home, 2);
    report(&home, &panes[1], "idle");
    home.api(
        None,
        "agent.rename",
        json!({ "target": panes[1], "name": "one" }),
    );
    home.api(
        None,
        "task.open",
        json!({ "agent": "one", "goal": "fix it" }),
    );
    let asks = [
        ("task.list", json!({})),
        (
            "task.update",
            json!({ "agent": "one", "change": { "kind": "note", "text": "seen" } }),
        ),
        (
            "task.update",
            json!({ "agent": "one", "change": { "kind": "resume" } }),
        ),
        (
            "task.update",
            json!({ "agent": "one", "change": { "kind": "wait_user", "question": "x" } }),
        ),
        (
            "task.update",
            json!({ "agent": "one", "change": { "kind": "ask", "question": "x" } }),
        ),
        ("task.open", json!({ "agent": "two", "goal": "mine" })),
        (
            "task.close",
            json!({ "agent": "one", "result": "x", "drop": true }),
        ),
    ];
    let lines: String = asks
        .iter()
        .map(|(method, params)| {
            format!(
                "{}\n",
                json!({ "id": "n", "method": method, "params": params })
            )
        })
        .collect();
    fs::write(home.file("left.pl"), LEFT_BEHIND).unwrap();
    fs::write(home.file("asks"), lines).unwrap();
    let told = home.file("told");
    home.type_line(
        None,
        &panes[2],
        &format!(
            "perl $HOME/left.pl {} $HOME/asks {} setsid",
            home.socket(None).display(),
            told.display()
        ),
    );
    wait_until("the answers", || told.exists());
    let told = fs::read_to_string(&told).unwrap();
    let codes: Vec<_> = told
        .lines()
        .map(|line| serde_json::from_str::<Value>(line).unwrap()["error"]["code"].clone())
        .collect();
    let no = json!("not_your_task");
    assert_eq!(
        codes,
        [&Value::Null, &Value::Null, &no, &no, &no, &no, &no].map(Clone::clone),
        "{told}"
    );
    // The person, from their own shell.
    home.api(
        None,
        "task.close",
        json!({ "agent": "one", "result": "x", "drop": true }),
    );
}

/// A client that an agent started and cut off from itself, so that no pane is
/// among its parents. `$1` is the terminal, what it types is `1`.
const CUT_OFF: &str = r#"
import os, pty, select, sys, time, fcntl, termios, struct
home = os.environ['HOME']
if sys.argv[3] != 'stay':
    if os.fork(): os._exit(0)
    if sys.argv[3] == 'setsid': os.setsid()
    if os.fork(): os._exit(0)
    time.sleep(0.5)
pid, fd = pty.fork()
if pid == 0:
    fcntl.ioctl(0, termios.TIOCSWINSZ, struct.pack('HHHH', 24, 80, 0, 0))
    os.execv(sys.argv[1], [sys.argv[1], 'terminal', 'attach', sys.argv[2], '--takeover'])
end = time.time() + 8
sent = False
while time.time() < end:
    if select.select([fd], [], [], 0.1)[0]:
        try: open(home + '/cut-off.shown', 'ab').write(os.read(fd, 65536))
        except OSError: break
    if not sent and time.time() > end - 4:
        try: os.write(fd, b'1')
        except OSError: break
        sent = True
try: os.kill(pid, 9)
except OSError: pass
open(home + '/cut-off.done', 'w').write(str(sent))
"#;

/// No client that an agent started answers, however it cut itself off, and none
/// comes in silence. One that counts as the person's, as a terminal that `open`
/// started would, answers and is recorded.
#[test]
fn a_client_that_is_cut_off_answers_nothing_and_every_client_is_recorded() {
    let mut home = Home::new();
    home.start_server(None);
    let panes = panes(&home, 2);
    fs::write(
        home.file("claude.pl"),
        FAKE_CLAUDE
            .replace("/master\"", "/pid-$ENV{WHO}\"")
            .replace("/heard\"", "/heard-$ENV{WHO}\""),
    )
    .unwrap();
    fake_claude_command(&home);
    for (pane, who) in panes.iter().zip(["master", "one"]) {
        start_agent(&home, pane, who);
    }
    let one = panes[1].as_str();
    let info = home.api(None, "agent.get", json!({ "target": one }));
    let terminal = info["agent"]["terminal_id"].as_str().unwrap().to_owned();
    fs::write(home.file("cut-off.py"), CUT_OFF).unwrap();
    let heard = || fs::read_to_string(home.file("heard-one")).unwrap_or_default();
    let steps = |kind: &str| {
        let history = home.api(None, "orchestration.history", json!({}));
        let entries = history["entries"].as_array().unwrap().clone();
        entries
            .into_iter()
            .filter(|entry| entry["kind"] == kind)
            .collect::<Vec<_>>()
    };
    let cut_off = |way: &str| {
        let _ = fs::remove_file(home.file("cut-off.done"));
        home.type_line(
            None,
            &panes[2],
            &format!("/usr/bin/python3 $HOME/cut-off.py {BIN} {terminal} {way}"),
        );
        wait_until(way, || home.file("cut-off.done").exists());
    };
    // Each reaches an agent that asks nothing, so the refusals below say something.
    for (count, way) in ["stay", "fork", "setsid"].into_iter().enumerate() {
        cut_off(way);
        assert_eq!(heard().matches('1').count(), count + 1, "{way}");
    }
    report(&home, one, "blocked");
    for way in ["stay", "fork", "setsid"] {
        cut_off(way);
    }
    assert_eq!(heard().matches('1').count(), 3, "nothing was answered");
    assert!(steps("answered").is_empty());
    // Who typed it was told, and how it would count.
    let shown = fs::read(home.file("cut-off.shown")).unwrap();
    let shown = String::from_utf8_lossy(&shown);
    assert!(
        shown.contains("Not answered: this terminal is not known as yours"),
        "{shown}"
    );
    let came = steps("attached");
    assert_eq!(came.len(), 6, "{came:?}");
    for step in &came {
        assert_eq!(
            (&step["source"], &step["pane_id"]),
            (&json!("unknown"), &json!(one))
        );
        assert!(step["by"].as_str().unwrap().contains("orchestrator"));
    }

    let mut person = home.terminal(&["terminal", "attach", &terminal, "--takeover"]);
    wait_until("the person", || steps("attached").len() == 7);
    assert_eq!(steps("attached")[6]["source"], "terminal");
    std::thread::sleep(Duration::from_secs(1));
    person.type_keys("\r");
    wait_until("the answer", || !steps("answered").is_empty());
    let answered = steps("answered");
    assert_eq!(answered[0]["source"], "terminal");
    assert!(answered[0]["text"].as_str().unwrap().starts_with("Enter\n"));
}

/// Six wakes and then the person is told once, though notifications are off, as they
/// are by default, and nobody is attached.
#[test]
fn after_all_wakes_the_person_is_told_once() {
    let mut home = Home::new();
    home.start_server_with(None, &[("ORCHESTRATOR_RT_TASK_EVERY_MS", "100")]);
    let panes = panes(&home, 1);
    fs::write(
        home.file("claude.pl"),
        FAKE_CLAUDE
            .replace("/master\"", "/pid-$ENV{WHO}\"")
            .replace("/heard\"", "/heard-$ENV{WHO}\""),
    )
    .unwrap();
    fake_claude_command(&home);
    for (pane, who) in panes.iter().zip(["master", "one"]) {
        start_agent(&home, pane, who);
    }
    home.api(
        None,
        "task.open",
        json!({ "agent": "one", "goal": "fix it" }),
    );
    fs::write(home.file("say-one"), format!("{BIN} progress 2 5 tests")).unwrap();
    let told = || fs::read_to_string(home.file("notified")).unwrap_or_default();
    let deadline = Instant::now() + Duration::from_secs(90);
    while told().is_empty() && Instant::now() < deadline {
        std::thread::sleep(Duration::from_millis(100));
    }
    let heard =
        |who: &str| fs::read_to_string(home.file(&format!("heard-{who}"))).unwrap_or_default();
    wait_until("the orchestrator", || {
        heard("master").contains("one was woken six times and did not move")
    });
    // Longer than the book needs to come to it again, twice.
    std::thread::sleep(Duration::from_secs(12));
    assert_eq!(told(), "one stands still: 2/5 and no sign of life: tests\n");
    assert_eq!(heard("one").matches("you stand still").count(), 6);
    assert_eq!(heard("master").matches("did not move").count(), 1);
    let history = home.api(None, "orchestration.history", json!({}));
    let steps = history["entries"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|entry| entry["kind"] == "stands")
        .count();
    assert_eq!(steps, 1, "{history}");
}

fn teardown_now(home: &Home) -> Output {
    home.run(&["runtime", "teardown", "--foreground", "--grace", "0"])
}

/// The place of before was moved by the first start, which the sockets and the
/// folders are named after in two ways.
#[test]
fn teardown_ends_a_runtime_whose_place_was_moved() {
    let mut home = Home::new();
    fs::remove_dir_all(home.config_dir()).unwrap();
    let old = home.config_dir().with_file_name(if cfg!(debug_assertions) {
        "build-dev"
    } else {
        "build"
    });
    fs::create_dir_all(&old).unwrap();
    fs::write(old.join("config.toml"), "onboarding = false\n").unwrap();
    let pid = home.start_server(None);
    assert!(old.symlink_metadata().unwrap().is_symlink());
    let said = teardown_now(&home);
    wait_until(&format!("its end: {said:?}"), || !alive(pid));
}

/// One of its two sockets was removed, as a cleaner of old files may.
#[test]
fn teardown_finds_a_runtime_by_either_socket() {
    for name in ["orchestrator.sock", "orchestrator-client.sock"] {
        let mut home = Home::new();
        let pid = home.start_server(None);
        fs::remove_file(home.config_dir().join(name)).unwrap();
        let said = teardown_now(&home);
        assert!(said.status.success(), "{said:?}");
        wait_until(&format!("its end without {name}: {said:?}"), || !alive(pid));
    }
}

/// What the product can not find any more, the tests still end, and say so.
#[test]
fn a_test_leaves_no_server_behind_and_fails_for_one() {
    let mut home = Home::new();
    let pid = home.start_server(None);
    for name in ["orchestrator.sock", "orchestrator-client.sock"] {
        fs::remove_file(home.config_dir().join(name)).unwrap();
    }
    let dir = home.dir.clone();
    let failed = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| drop(home)));
    let said = *failed.unwrap_err().downcast::<String>().unwrap();
    assert!(
        said.contains(&pid.to_string()) && said.contains("api server listening"),
        "{said}"
    );
    wait_until("its end", || !alive(pid));
    fs::remove_dir_all(dir).unwrap();
}

/// A test that is killed ends nothing itself, so its servers end without it.
#[test]
fn a_server_of_a_test_ends_with_the_test() {
    let mut home = Home::new();
    let mut test = Command::new("/bin/sleep").arg("60").spawn().unwrap();
    let owner = test.id().to_string();
    let pid = home.start_server_with(None, &[("ORCHESTRATOR_RT_TEST_OWNER", &owner)]);
    std::thread::sleep(Duration::from_secs(3));
    assert!(alive(pid), "as long as the test is there");
    test.kill().unwrap();
    test.wait().unwrap();
    wait_until("its end", || !alive(pid));
}

/// Right after it was asked for, when its sockets may not be there yet.
#[test]
fn teardown_right_after_a_start_leaves_nothing() {
    for wait in [0, 20, 60, 120, 300, 800] {
        let home = Home::new();
        let terminal = home.terminal(&[]);
        std::thread::sleep(Duration::from_millis(wait));
        drop(terminal);
        teardown_now(&home);
        std::thread::sleep(Duration::from_secs(3));
        let left = home.server_pid(None);
        assert_eq!(left, None, "after {wait} ms");
    }
}

#[test]
fn a_page_is_asked_of_the_app_and_without_one_it_says_so() {
    let mut home = Home::new();
    home.start_server(None);
    let show = |args: &[&str]| {
        let output = home.run(args);
        (
            output.status.code(),
            format!(
                "{}{}",
                String::from_utf8_lossy(&output.stdout),
                String::from_utf8_lossy(&output.stderr)
            ),
        )
    };
    let args = ["ui", "show", "settings", "memories", "a b"];
    assert_eq!(
        show(&args),
        (Some(1), "the Orchestrator app is not running\n".to_owned())
    );
    assert_eq!(show(&["ui", "show", "other"]).0, Some(2));
    assert_eq!(show(&["ui", "show", "settings", "a\u{1b}b"]).0, Some(2));

    let socket = home.socket(None).with_file_name(format!("{NAME}-app.sock"));
    let listener = std::os::unix::net::UnixListener::bind(&socket).unwrap();
    fs::set_permissions(&socket, std::os::unix::fs::PermissionsExt::from_mode(0o600)).unwrap();
    let app = std::thread::spawn(move || {
        let (stream, _) = listener.accept().unwrap();
        let pid = peer_pid(&stream).unwrap();
        let mut line = String::new();
        BufReader::new(&stream).read_line(&mut line).unwrap();
        writeln!(
            &stream,
            "{}",
            json!({ "id": "cli:ui:show", "error": { "code": "not_master", "message": "no" } })
        )
        .unwrap();
        (line, pid)
    });
    let (code, said) = show(&args);
    assert!(
        code == Some(1) && said.contains("not_master"),
        "{code:?} {said}"
    );
    let (line, pid) = app.join().unwrap();
    assert!(pid > 0);
    let request: Value = serde_json::from_str(&line).unwrap();
    assert_eq!(
        request,
        json!({ "id": "cli:ui:show", "method": "ui.show",
        "params": { "view": "settings", "page": "memories", "name": "a b" } })
    );
}
