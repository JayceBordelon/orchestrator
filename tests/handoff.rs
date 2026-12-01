#![cfg(unix)]

//! The command sequence of the /teardown skill, against an isolated runtime.

pub mod support;

use std::fs;
use std::io::Write as _;
use std::os::unix::fs::PermissionsExt as _;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Output, Stdio};
use std::time::{Duration, Instant};

use support::{
    cleanup_test_base, register_runtime_dir, register_spawned_orchestrator_pid,
    unregister_spawned_orchestrator_pid, wait_for_socket,
};

const BIN: &str = env!("CARGO_BIN_EXE_orchestrator");
const ENV_PREFIX: &str = "ORCHESTRATOR_RT";

/// Short, because socket paths have a length limit.
fn test_base() -> PathBuf {
    let nanos = Instant::now().elapsed().subsec_nanos()
        ^ std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .subsec_nanos();
    PathBuf::from(format!("/tmp/hho-{}-{nanos}", std::process::id()))
}

/// Nothing is inherited, so no test can reach the runtime it runs inside.
fn isolated(base: &Path) -> Command {
    let mut command = Command::new(BIN);
    command
        .env_clear()
        .env("PATH", std::env::var_os("PATH").unwrap())
        .env("TERM", "xterm-256color")
        .env("SHELL", "/bin/sh")
        .env("HOME", base.join("home"))
        .env("XDG_CONFIG_HOME", base.join("config"))
        .env("XDG_RUNTIME_DIR", base.join("runtime"))
        .env(format!("{ENV_PREFIX}_SOCKET_PATH"), base.join("s.sock"))
        .stdin(Stdio::null());
    command
}

fn text(bytes: &[u8]) -> String {
    String::from_utf8_lossy(bytes).trim().to_owned()
}

fn write_handoff(base: &Path, markdown: &str) -> Output {
    let mut child = isolated(base)
        .args(["handoff", "write"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    let mut stdin = child.stdin.take().unwrap();
    stdin.write_all(markdown.as_bytes()).unwrap();
    drop(stdin);
    child.wait_with_output().unwrap()
}

struct Runtime {
    base: PathBuf,
    server: Child,
}

impl Runtime {
    fn start() -> Self {
        let base = test_base();
        for dir in ["home", "config", "runtime"] {
            fs::create_dir_all(base.join(dir)).unwrap();
        }
        register_runtime_dir(&base.join("runtime"));
        let server = isolated(&base)
            .arg("server")
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .unwrap();
        register_spawned_orchestrator_pid(Some(server.id()));
        wait_for_socket(&base.join("s.sock"), Duration::from_secs(10));
        Self { base, server }
    }

    fn run(&self, args: &[&str]) -> Output {
        isolated(&self.base).args(args).output().unwrap()
    }

    fn json(&self, args: &[&str]) -> serde_json::Value {
        let output = self.run(args);
        assert!(output.status.success(), "{args:?}: {output:?}");
        serde_json::from_slice(&output.stdout).unwrap_or_default()
    }

    fn split(&self, from: &str) -> String {
        let response = self.json(&["pane", "split", from, "--direction", "right", "--no-focus"]);
        response["result"]["pane"]["pane_id"]
            .as_str()
            .unwrap()
            .to_owned()
    }

    fn report(&self, pane: &str, state: &str) {
        let said = support::relay::as_pane(
            &self.base.join("s.sock"),
            pane,
            &serde_json::json!({
                "id": "report", "method": "pane.report_agent",
                "params": { "pane_id": pane, "source": "custom:fake", "agent": "pi", "state": state }
            })
            .to_string(),
        );
        assert!(said.get("error").is_none(), "{said}");
    }

    /// `handoff check` as a process inside `pane` would run it.
    fn check_from(&self, pane: &str) -> (Option<i32>, serde_json::Value, String) {
        let output = isolated(&self.base)
            .env(format!("{ENV_PREFIX}_ENV"), "1")
            .env(format!("{ENV_PREFIX}_PANE_ID"), pane)
            .args(["handoff", "check"])
            .output()
            .unwrap();
        (
            output.status.code(),
            serde_json::from_slice(&output.stdout).unwrap_or_default(),
            text(&output.stderr),
        )
    }

    fn wait_for_exit(&self, pane: &str, expected: i32) -> serde_json::Value {
        let deadline = Instant::now() + Duration::from_secs(15);
        loop {
            let (code, check, stderr) = self.check_from(pane);
            if code == Some(expected) {
                return check;
            }
            assert!(
                Instant::now() < deadline,
                "expected {expected}, got {code:?}: {check} {stderr}"
            );
            std::thread::sleep(Duration::from_millis(50));
        }
    }
}

impl Drop for Runtime {
    fn drop(&mut self) {
        // Our own child, not yet reaped, so the pid cannot have been reused.
        unsafe { libc::kill(self.server.id() as libc::pid_t, libc::SIGTERM) };
        let deadline = Instant::now() + Duration::from_secs(5);
        while matches!(self.server.try_wait(), Ok(None)) && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(20));
        }
        let _ = self.server.kill();
        let _ = self.server.wait();
        unregister_spawned_orchestrator_pid(Some(self.server.id()));
        cleanup_test_base(&self.base);
    }
}

#[test]
fn teardown_sequence_waits_for_every_agent_then_hands_off() {
    let runtime = Runtime::start();
    let created = runtime.json(&["workspace", "create", "--cwd", "/"]);
    let master = created["result"]["root_pane"]["pane_id"]
        .as_str()
        .unwrap()
        .to_owned();
    runtime.report(&master, "working");

    // Step 1: refused outside a pane and for every pane that is not master.
    let outside = runtime.run(&["handoff", "check"]);
    assert_eq!(outside.status.code(), Some(3), "{outside:?}");
    let finished = runtime.split(&master);
    let (code, check, stderr) = runtime.check_from(&finished);
    assert_eq!(code, Some(3), "{check} {stderr}");
    assert!(stderr.contains("only the master"), "{stderr}");
    assert_eq!(check, serde_json::Value::Null);
    let (code, _, stderr) = runtime.check_from("w99:p99");
    assert_eq!(code, Some(1), "{stderr}");

    // Step 2: one agent in every state.
    let working = runtime.split(&master);
    let blocked = runtime.split(&master);
    let unknown = runtime.split(&master);
    runtime.report(&finished, "idle");
    runtime.report(&working, "working");
    runtime.report(&blocked, "blocked");
    runtime.report(&unknown, "unknown");
    let check = runtime.wait_for_exit(&master, 4);
    assert_eq!(check["ready"], false);
    assert_eq!(check["master_pane_id"], master.as_str());
    let verdict = |check: &serde_json::Value, pane: &str| {
        check["agents"]
            .as_array()
            .unwrap()
            .iter()
            .find(|agent| agent["pane_id"] == pane)
            .unwrap_or_else(|| panic!("{pane} missing in {check}"))["verdict"]
            .as_str()
            .unwrap()
            .to_owned()
    };
    for (pane, expected) in [
        (&finished, "finished"),
        (&working, "wait"),
        (&blocked, "ask_user"),
        (&unknown, "ask_user"),
    ] {
        assert_eq!(verdict(&check, pane), expected, "{check}");
    }
    assert_eq!(check["agents"].as_array().unwrap().len(), 4, "{check}");

    // A timeout is an error and changes nothing.
    let timed_out = runtime.run(&["agent", "wait", &working, "--timeout", "200"]);
    assert!(!timed_out.status.success());
    assert!(text(&timed_out.stderr).contains("timeout"), "{timed_out:?}");

    // A wait returns for a blocked agent too, so only `check` decides.
    let blocked_wait = runtime.run(&["agent", "wait", &blocked, "--timeout", "5000"]);
    assert!(blocked_wait.status.success(), "{blocked_wait:?}");
    assert_eq!(runtime.check_from(&master).0, Some(4));

    // The wait ends when the agent does.
    let waiter = isolated(&runtime.base)
        .args(["agent", "wait", &working, "--timeout", "20000"])
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    runtime.report(&working, "idle");
    assert!(waiter.wait_with_output().unwrap().status.success());
    assert_eq!(runtime.check_from(&master).0, Some(4));
    runtime.report(&blocked, "idle");
    assert_eq!(runtime.check_from(&master).0, Some(4));
    runtime.report(&unknown, "idle");
    let check = runtime.wait_for_exit(&master, 0);
    assert_eq!(check["ready"], true);

    // A plain command in an agentless pane holds it as well.
    let shell = runtime.split(&master);
    runtime.wait_for_exit(&master, 0);
    runtime.json(&["pane", "run", &shell, "sleep 600"]);
    // The shell's child is still the shell for a moment, before it becomes the command.
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
    let row = loop {
        let check = runtime.wait_for_exit(&master, 4);
        let row = check["panes"]
            .as_array()
            .unwrap()
            .iter()
            .find(|row| row["pane_id"] == shell.as_str())
            .unwrap()
            .clone();
        let shell_only = row["running"] == serde_json::json!(["bash"]);
        if !shell_only || std::time::Instant::now() > deadline {
            break row;
        }
        std::thread::sleep(std::time::Duration::from_millis(50));
    };
    assert_eq!(row["running"], serde_json::json!(["sleep"]));
    assert_eq!(row["verdict"], "ask_user");
    let interrupted = runtime.run(&["pane", "send-keys", &shell, "ctrl+c"]);
    assert!(interrupted.status.success(), "{interrupted:?}");
    runtime.wait_for_exit(&master, 0);

    // The environment a pane really has is enough, with no help from here.
    let done = runtime.base.join("rc");
    let command = format!(
        "'{BIN}' handoff check >/dev/null 2>&1; echo $? > '{}'",
        done.display()
    );
    runtime.json(&["pane", "run", &master, &command]);
    let deadline = Instant::now() + Duration::from_secs(15);
    let rc = loop {
        match fs::read_to_string(&done) {
            Ok(rc) if rc.ends_with('\n') => break rc,
            _ if Instant::now() > deadline => panic!("check did not run inside master"),
            _ => std::thread::sleep(Duration::from_millis(50)),
        }
    };
    assert_eq!(rc.trim(), "0");

    // Step 4: write, read back, and confirm the next session will find it.
    let template = runtime.run(&["handoff", "new"]);
    assert!(text(&template.stdout).contains("## Next step"));
    let markdown = "# Handoff\n\n## Next step\nship it\n";
    let written = write_handoff(&runtime.base, markdown);
    assert!(written.status.success(), "{written:?}");
    let path = PathBuf::from(text(&written.stdout));
    assert_eq!(fs::read_to_string(&path).unwrap(), markdown);
    let latest = runtime.run(&["handoff", "latest"]);
    assert_eq!(text(&latest.stdout), path.display().to_string());
    let mode = |path: &Path| fs::metadata(path).unwrap().permissions().mode() & 0o777;
    assert_eq!(mode(&path), 0o600);
    assert_eq!(mode(path.parent().unwrap()), 0o700);
    let dir = runtime.run(&["handoff", "path"]);
    assert_eq!(text(&dir.stdout), path.parent().unwrap().to_str().unwrap());
    assert!(path.starts_with(runtime.base.join("home/.local/state")));

    // Step 5 gate: an agent that started working again closes it.
    runtime.report(&finished, "working");
    runtime.wait_for_exit(&master, 4);
    runtime.report(&finished, "idle");
    runtime.wait_for_exit(&master, 0);

    // Nothing in the sequence ended the runtime.
    assert!(runtime.run(&["pane", "list"]).status.success());
}

#[test]
fn concurrent_consumers_in_two_processes_get_it_exactly_once() {
    let base = test_base();
    fs::create_dir_all(base.join("home")).unwrap();
    for _ in 0..10 {
        let written = write_handoff(&base, "# once\n");
        let path = text(&written.stdout);
        let consume = || {
            isolated(&base)
                .args(["handoff", "consume", &path])
                .stdout(Stdio::piped())
                .stderr(Stdio::piped())
                .spawn()
                .unwrap()
        };
        let (first, second) = (consume(), consume());
        let results = [first, second].map(|child| child.wait_with_output().unwrap());
        let winners: Vec<_> = results
            .iter()
            .filter(|output| output.status.success())
            .collect();
        assert_eq!(winners.len(), 1, "{results:?}");
        let used = PathBuf::from(text(&winners[0].stdout));
        assert!(used.to_str().unwrap().ends_with(".used.md"));
        assert_eq!(fs::read_to_string(used).unwrap(), "# once\n");
        assert!(!Path::new(&path).exists());
    }
    let latest = isolated(&base)
        .args(["handoff", "latest"])
        .output()
        .unwrap();
    assert_eq!(latest.status.code(), Some(1));
    assert!(latest.stdout.is_empty());
    let _ = fs::remove_dir_all(&base);
}

#[test]
fn skill_command_installs_prints_and_leaves_a_users_file_alone() {
    let base = test_base();
    fs::create_dir_all(base.join("home")).unwrap();
    let run = |args: &[&str]| isolated(&base).args(args).output().unwrap();
    let target = base.join("home/.claude/skills/teardown/SKILL.md");

    assert!(run(&["skill", "install", "teardown"]).status.success());
    let printed = run(&["skill", "print", "teardown"]);
    assert_eq!(fs::read(&target).unwrap(), printed.stdout);

    fs::write(&target, "mine").unwrap();
    let refused = run(&["skill", "install", "teardown"]);
    assert_eq!(refused.status.code(), Some(1));
    assert_eq!(fs::read_to_string(&target).unwrap(), "mine");

    let elsewhere = base.join("claude");
    let installed = isolated(&base)
        .env("CLAUDE_CONFIG_DIR", &elsewhere)
        .args(["skill", "install", "teardown"])
        .output()
        .unwrap();
    assert!(installed.status.success());
    assert!(elsewhere.join("skills/teardown/SKILL.md").is_file());

    for args in [
        &["skill"][..],
        &["skill", "install"],
        &["skill", "print", "other"],
        &["handoff"],
        &["handoff", "consume"],
        &["handoff", "nope"],
    ] {
        assert_eq!(run(args).status.code(), Some(2), "{args:?}");
    }
    for args in [&["handoff", "--help"][..], &["skill", "--help"]] {
        assert_eq!(run(args).status.code(), Some(0), "{args:?}");
    }
    let _ = fs::remove_dir_all(&base);
}
