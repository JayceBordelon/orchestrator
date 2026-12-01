//! Plain launch, attach and runtime teardown on isolated temporary homes.
//!
//! Nothing here inherits the environment, so no test can reach a runtime of
//! the user who runs it.

#![cfg(any(target_os = "macos", target_os = "linux"))]

use std::collections::BTreeSet;
use std::fs;
use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Output, Stdio};
use std::sync::atomic::{AtomicU32, Ordering};
use std::time::{Duration, Instant};

use portable_pty::{native_pty_system, CommandBuilder, PtySize};
use serde_json::{json, Value};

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
}

impl Home {
    fn new() -> Self {
        static NEXT: AtomicU32 = AtomicU32::new(0);
        // Short, because socket paths are limited to about 100 bytes.
        let dir = PathBuf::from(format!(
            "/tmp/rl-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir_all(dir.join("bin")).unwrap();
        fs::create_dir_all(dir.join("tmp")).unwrap();
        let home = Self {
            dir,
            server_pids: BTreeSet::new(),
        };
        fs::create_dir_all(home.config_dir()).unwrap();
        fs::write(
            home.config_dir().join("config.toml"),
            "onboarding = false\n",
        )
        .unwrap();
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
            .current_dir(&self.dir)
            .stdin(Stdio::null());
        command
    }

    fn run(&self, args: &[&str]) -> Output {
        self.command(args).output().unwrap()
    }

    fn start_server(&mut self, session: Option<&str>) -> u32 {
        let mut args = Vec::new();
        if let Some(name) = session {
            args.extend(["--session", name]);
        }
        args.push("server");
        let mut child = self
            .command(&args)
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .unwrap();
        let pid = child.id();
        self.server_pids.insert(pid);
        // Reap it whenever it ends.
        std::thread::spawn(move || child.wait());
        let socket = self.socket(session);
        wait_until("the server", || UnixStream::connect(&socket).is_ok());
        pid
    }

    fn api(&self, session: Option<&str>, method: &str, params: Value) -> Value {
        let mut stream = UnixStream::connect(self.socket(session)).unwrap();
        let request = json!({ "id": "t", "method": method, "params": params });
        writeln!(stream, "{request}").unwrap();
        let mut line = String::new();
        BufReader::new(stream).read_line(&mut line).unwrap();
        let response: Value = serde_json::from_str(&line).unwrap();
        assert!(response.get("error").is_none(), "{method}: {response}");
        response["result"].clone()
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

    fn server_pid(&self, session: Option<&str>) -> Option<u32> {
        let stream = UnixStream::connect(self.socket(session)).ok()?;
        peer_pid(&stream)
    }
}

impl Drop for Home {
    fn drop(&mut self) {
        // Only servers on this home's own sockets.
        for session in [None, Some("work")] {
            self.server_pids.extend(self.server_pid(session));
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
        if std::thread::panicking() {
            eprintln!("kept {}", self.dir.display());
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

/// A program the runtime takes for claude, which writes down what it is told.
const FAKE_CLAUDE: &str = r#"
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
    home.api(
        None,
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
    home.api(
        None,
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
