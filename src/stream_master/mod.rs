//! `orchestrator master`: the orchestrator's Claude Code in stream mode, hosted in
//! its pane.
//!
//! Claude runs as `claude -p` with stream-json in and out, as a child of this
//! host in the pane's process group, so the runtime still finds Claude in the
//! pane and every command of the master still comes from the master's pane. The
//! terminal is the input (the runtime's pastes and Enter become one message,
//! Escape stops a turn, digits and arrows answer a question), and the screen
//! speaks Claude Code's shapes, so detection, questions and the turning word
//! work as before. Every line of the stream goes to `master-live.jsonl`, which
//! the app reads to show the reply as it is written.

mod commands;
mod keys;
mod message;
mod queue;
mod screen;
mod turn;

use std::io::{self, BufRead, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::mpsc;
use std::time::Duration;

use serde_json::{json, Value};

use keys::{Input, Keys};
use message::Draft;
use queue::{Change, Queue};
use turn::{Answered, Turn};

/// The file the app reads the stream from, beside the runtime's socket.
pub(crate) const LIVE_FILE: &str = "master-live.jsonl";
const STDERR_FILE: &str = "master-stderr.log";
/// What the host itself has to say: its start, its end, a report that failed.
const LOG_FILE: &str = "master-host.log";
/// Started anew when it grows past this, between turns.
const LIVE_MOST_BYTES: u64 = 8 * 1024 * 1024;
const TICK: Duration = Duration::from_millis(250);
const SOURCE: &str = "orchestrator:claude";
const REPORT_TRIES: usize = 30;
const REPORT_AGAIN: Duration = Duration::from_secs(2);

enum Event {
    Line(String),
    Keys(Vec<u8>),
    ClaudeGone,
    Tick,
}

pub(crate) fn run(args: &[String]) -> io::Result<i32> {
    if args.iter().any(|arg| arg == "--help" || arg == "-h") {
        println!(
            "Usage: {} master [claude options]\n\nRuns the orchestrator's Claude Code in stream mode in this pane.",
            crate::fork_identity::COMMAND_NAME
        );
        return Ok(0);
    }
    let dir = crate::config::config_dir();
    std::fs::create_dir_all(&dir)?;
    let argv = claude_argv(args, crate::config::Config::load().config.agents.bypasses());
    log(&format!("start: {}", argv.join(" ")));
    let mut child = spawn_claude(&argv, &dir)?;
    let Some(mut stdin) = child.stdin.take() else {
        return Err(io::Error::other("claude has no input"));
    };
    let Some(stdout) = child.stdout.take() else {
        return Err(io::Error::other("claude has no output"));
    };
    let (tx, rx) = mpsc::channel();
    {
        let tx = tx.clone();
        crate::thread_spawn::spawn_named("orchestrator-master-out", move || {
            for line in io::BufReader::new(stdout).lines() {
                let Ok(line) = line else { break };
                if tx.send(Event::Line(line)).is_err() {
                    return;
                }
            }
            let _ = tx.send(Event::ClaudeGone);
        })?;
    }
    {
        let tx = tx.clone();
        crate::thread_spawn::spawn_named("orchestrator-master-keys", move || {
            let mut input = io::stdin();
            let mut buf = [0u8; 8192];
            loop {
                match input.read(&mut buf) {
                    Ok(0) | Err(_) => return,
                    Ok(read) => {
                        if tx.send(Event::Keys(buf[..read].to_vec())).is_err() {
                            return;
                        }
                    }
                }
            }
        })?;
    }
    crate::thread_spawn::spawn_named("orchestrator-master-tick", move || loop {
        std::thread::sleep(TICK);
        if tx.send(Event::Tick).is_err() {
            return;
        }
    })?;

    let terminal = Terminal::open();
    let project = project_of_this_pane();
    let mut host = Host {
        live: Live::open(&dir.join(live_file(project.as_deref()))),
        commands: commands::Commands::default(),
        commands_path: dir.join(commands::commands_file(project.as_deref())),
        turn: Turn::default(),
        queue: Queue::default(),
        draft: Draft::default(),
        keys: Keys::default(),
        frame: Vec::new(),
        title: String::new(),
        next_request: 0,
        reported: None,
        reset: None,
        args: args.to_vec(),
        stdin_open: true,
    };
    send(
        &mut stdin,
        &json!({"type": "control_request", "request_id": "host-init",
        "request": {"subtype": "initialize", "hooks": null}}),
    );
    host.draw();
    for event in rx {
        match event {
            Event::Line(line) => host.line(&line, &mut stdin),
            Event::Keys(bytes) => host.typed(&bytes, &mut stdin),
            Event::ClaudeGone => break,
            Event::Tick => {}
        }
        if !host.stdin_open {
            drop(stdin);
            break;
        }
        host.draw();
    }
    if let Some(live) = host.live.as_mut() {
        live.write(
            &json!({"type": "orchestrator_host", "ended": true}).to_string(),
            false,
        );
    }
    // The app offers what this file lists only while a host is there to run it.
    let _ = std::fs::remove_file(&host.commands_path);
    let status = child.wait()?;
    log(&format!("claude ended: {status}"));
    drop(terminal);
    Ok(status.code().unwrap_or(1))
}

/// Claude's command: print mode with stream-json, the person's options after.
fn claude_argv(args: &[String], bypass: bool) -> Vec<String> {
    let mut argv: Vec<String> = [
        "claude",
        "-p",
        "--input-format",
        "stream-json",
        "--output-format",
        "stream-json",
        "--include-partial-messages",
        "--verbose",
        "--permission-prompt-tool",
        "stdio",
    ]
    .iter()
    .map(|word| word.to_string())
    .collect();
    argv.extend(args.iter().cloned());
    crate::agent_bypass::argv(argv, bypass)
}

fn spawn_claude(argv: &[String], dir: &Path) -> io::Result<Child> {
    let stderr = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(dir.join(STDERR_FILE))?;
    Command::new(&argv[0])
        .args(&argv[1..])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(stderr)
        .spawn()
}

/// The options to start this session again: the same, resuming it.
fn resume_argv(args: &[String], session: &str) -> Vec<String> {
    let mut out = vec![
        crate::fork_identity::COMMAND_NAME.to_string(),
        "master".to_string(),
    ];
    let mut skip = false;
    for arg in args {
        if skip {
            skip = false;
            continue;
        }
        match arg.as_str() {
            "--resume" | "-r" | "--session-id" => skip = true,
            "--continue" | "-c" => {}
            _ if arg.starts_with("--resume=") || arg.starts_with("--session-id=") => {}
            _ => out.push(arg.clone()),
        }
    }
    out.push("--resume".to_string());
    out.push(session.to_string());
    out
}

fn send(stdin: &mut ChildStdin, value: &Value) -> bool {
    let mut line = value.to_string();
    line.push('\n');
    stdin
        .write_all(line.as_bytes())
        .and_then(|()| stdin.flush())
        .is_ok()
}

/// One line in the host's log beside the runtime's.
fn log(line: &str) {
    let path = crate::config::config_dir().join(LOG_FILE);
    if let Ok(mut file) = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(path)
    {
        let _ = writeln!(file, "{} {line}", now_ms());
    }
}

fn now_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |elapsed| elapsed.as_millis() as u64)
}

struct Host {
    live: Option<Live>,
    /// The skills and commands this Claude offers, for the app's `/` menu.
    commands: commands::Commands,
    commands_path: PathBuf,
    turn: Turn,
    queue: Queue,
    draft: Draft,
    keys: Keys,
    frame: Vec<String>,
    title: String,
    next_request: u64,
    reported: Option<String>,
    /// Why the next session starts: Claude Code's `conversation_reset` trigger, as
    /// "clear" after /clear. The runtime takes a new session for the pane only so.
    reset: Option<String>,
    args: Vec<String>,
    stdin_open: bool,
}

impl Host {
    fn line(&mut self, line: &str, stdin: &mut ChildStdin) {
        let Ok(value) = serde_json::from_str::<Value>(line) else {
            return;
        };
        let started_anew = match self.live.as_mut() {
            Some(live) => live.write(line, value["type"] == "result"),
            None => false,
        };
        if let Some(response) = self.turn.take(&value, now_ms()) {
            send(stdin, &response);
        }
        self.queue.init(&value);
        if self.commands.take(&value) {
            if let Some(document) = self.commands.to_write() {
                if let Err(err) = commands::write(&self.commands_path, &document) {
                    log(&format!("the commands could not be written: {err}"));
                }
            }
        }
        match self.queue.lifecycle(&value) {
            Change::Started(text) => self.turn.waited_went_in(text),
            Change::SendNow => self.interrupt_now(stdin, true),
            Change::Nothing => {}
        }
        // Again at the end of each turn, so an app that opened on the end of a long
        // file learns that this master has a host and what waits.
        self.publish(started_anew || value["type"] == "result");
        if value["type"] == "conversation_reset" {
            self.reset = Some(value["trigger"].as_str().unwrap_or("clear").to_string());
        }
        if let Some(session) = self.turn.session_id.clone() {
            if self.reported.as_deref() != Some(session.as_str()) {
                let start = if self.reported.is_none() { None } else { self.reset.take() };
                self.reported = Some(session.clone());
                report_session(&session, resume_argv(&self.args, &session), start);
            }
        }
    }

    fn request_id(&mut self) -> String {
        self.next_request += 1;
        format!("host-{}", self.next_request)
    }

    /// Escape: the turn stops, Claude keeps what it did, and what waits goes next,
    /// as in Claude Code.
    fn interrupt(&mut self, stdin: &mut ChildStdin) {
        self.interrupt_now(stdin, false);
    }

    fn interrupt_now(&mut self, stdin: &mut ChildStdin, send_now: bool) {
        let id = self.request_id();
        send(stdin, &queue::interrupt(id, send_now));
    }

    /// What waits for the app, when it changed or the file is new.
    fn publish(&mut self, again: bool) {
        if !self.queue.knows_lifecycle {
            return;
        }
        if let (Some(line), Some(live)) = (self.queue.publish(again), self.live.as_mut()) {
            live.write(&line.to_string(), false);
        }
    }

    /// Enter: the draft goes to Claude, which queues it while it works.
    fn submit(&mut self, stdin: &mut ChildStdin) {
        let draft = std::mem::take(&mut self.draft);
        let Some(content) = message::content(&draft) else {
            return;
        };
        let uuid = queue::new_uuid();
        let waits = self.turn.working;
        if send(stdin, &message::user_line(content, &uuid)) {
            let (text, files) = draft.split();
            self.queue.sent(uuid, text, files, waits);
            // One that waits is shown under the prompt until Claude takes it in.
            if !(waits && self.queue.knows_lifecycle) {
                self.turn.person_said(draft.shown(), now_ms());
            }
            self.publish(false);
        }
    }

    /// Claude Code's Send now: the draft goes too, and what waits goes in now.
    fn send_now(&mut self, stdin: &mut ChildStdin) {
        let working = self.turn.working;
        self.submit(stdin);
        if working && self.queue.send_now() {
            self.interrupt_now(stdin, true);
        }
    }

    /// Up with an empty prompt while messages wait: they come back to edit.
    fn take_back(&mut self, stdin: &mut ChildStdin) -> bool {
        let back = self.queue.take_back();
        if back.is_empty() {
            return false;
        }
        for (at, sent) in back.iter().enumerate() {
            let id = self.request_id();
            send(stdin, &queue::cancel(id, &sent.uuid));
            for file in &sent.files {
                self.draft.paste(file);
            }
            if at > 0 {
                self.draft.type_text("\n");
            }
            self.draft.type_text(&sent.text);
        }
        self.publish(false);
        true
    }

    /// What the app asks by name.
    fn command(&mut self, command: &str, stdin: &mut ChildStdin) {
        if let Some(uuid) = command.strip_prefix("cancel:") {
            if self.queue.remove(uuid) {
                let id = self.request_id();
                send(stdin, &queue::cancel(id, uuid));
                self.publish(false);
            }
        }
    }

    fn typed(&mut self, bytes: &[u8], stdin: &mut ChildStdin) {
        for input in self.keys.feed(bytes) {
            if self.turn.asking.is_some() {
                let answered = match input {
                    Input::Text(text) | Input::Paste(text) => self.turn.question_text(&text),
                    Input::Enter => self.turn.question_enter(),
                    Input::Up => {
                        self.turn.question_move(false);
                        Answered::Nothing
                    }
                    Input::Down => {
                        self.turn.question_move(true);
                        Answered::Nothing
                    }
                    Input::Backspace => {
                        self.turn.question_backspace();
                        Answered::Nothing
                    }
                    Input::Command(command) => {
                        self.command(&command, stdin);
                        Answered::Nothing
                    }
                    Input::SendNow => Answered::Nothing,
                    Input::Escape | Input::CtrlC | Input::CtrlD => {
                        if let Some(response) = self.turn.dismiss() {
                            send(stdin, &response);
                        }
                        if input == Input::CtrlC {
                            self.interrupt(stdin);
                        }
                        Answered::Nothing
                    }
                };
                if let Answered::Done(response) = answered {
                    send(stdin, &response);
                }
                continue;
            }
            match input {
                Input::Text(text) => self.draft.type_text(&text),
                Input::Paste(text) => self.draft.paste(&text),
                Input::Backspace => self.draft.backspace(),
                Input::Enter => self.submit(stdin),
                Input::SendNow => self.send_now(stdin),
                Input::Command(command) => self.command(&command, stdin),
                Input::Escape if self.turn.working => self.interrupt(stdin),
                Input::Escape => {}
                Input::CtrlC if self.turn.working => self.interrupt(stdin),
                Input::CtrlC => self.draft = Draft::default(),
                Input::CtrlD if self.draft.is_empty() && !self.turn.working => {
                    self.stdin_open = false;
                }
                Input::Up if self.draft.is_empty() => {
                    self.take_back(stdin);
                }
                Input::CtrlD | Input::Up | Input::Down => {}
            }
        }
    }

    fn draw(&mut self) {
        let (width, height) = crossterm::terminal::size().unwrap_or((100, 30));
        let waiting: Vec<String> = self
            .queue
            .waiting()
            .iter()
            .map(|sent| queue::shown(sent))
            .collect();
        let frame = screen::lines(
            &self.turn,
            &self.draft.shown(),
            &waiting,
            usize::from(width),
            usize::from(height),
            now_ms(),
        );
        let working = self.turn.working && self.turn.asking.is_none();
        let title = format!(
            "{} {}",
            if working { "◐" } else { "✳" },
            crate::fork_identity::PRODUCT_NAME
        );
        if frame == self.frame && title == self.title {
            return;
        }
        let mut out = String::from("\x1b[?2026h");
        if title != self.title {
            out.push_str(&format!("\x1b]0;{title}\x07"));
        }
        out.push_str("\x1b[H");
        for (at, line) in frame.iter().enumerate() {
            out.push_str(line);
            out.push_str("\x1b[K");
            if at + 1 < frame.len() {
                out.push_str("\r\n");
            }
        }
        out.push_str("\x1b[J\x1b[?2026l");
        let mut stdout = io::stdout();
        let _ = stdout.write_all(out.as_bytes());
        let _ = stdout.flush();
        self.frame = frame;
        self.title = title;
    }
}

/// The file of this master: the one of always for the home master, and one of its
/// own for the master of a project, named by the project's workspace.
pub(crate) fn live_file(project: Option<&str>) -> String {
    let plain = |id: &&str| !id.is_empty() && id.chars().all(|c| c.is_ascii_alphanumeric());
    match project.filter(plain) {
        Some(workspace) => format!("master-live-{workspace}.jsonl"),
        None => LIVE_FILE.to_string(),
    }
}

/// The project whose master runs here, as the runtime knows it from the kernel.
/// None for the home master, and when no runtime answers.
fn project_of_this_pane() -> Option<String> {
    let socket = std::env::var_os("ORCHESTRATOR_RT_SOCKET_PATH").map(PathBuf::from)?;
    let role = crate::runtime_teardown::request(&socket, "agent.role", json!({})).ok()?;
    let project = role["project"].as_str().map(str::to_string);
    log(&format!("project: {project:?}"));
    project
}

/// Tells the runtime this pane holds the session, and how to start it again.
fn report_session(session: &str, resume: Vec<String>, start: Option<String>) {
    let (Some(pane), Some(socket)) = (
        std::env::var("ORCHESTRATOR_RT_PANE_ID").ok(),
        std::env::var_os("ORCHESTRATOR_RT_SOCKET_PATH").map(PathBuf::from),
    ) else {
        log("no pane to report the session to");
        return;
    };
    let session = session.to_string();
    let _ = crate::thread_spawn::spawn_named("orchestrator-master-report", move || {
        // The runtime takes a resume command only once it found Claude in the pane,
        // which can be a moment after the start. Each try is a newer report.
        for _ in 0..REPORT_TRIES {
            let seq = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map_or(0, |elapsed| elapsed.as_nanos() as u64);
            let params = json!({
                "pane_id": pane,
                "source": SOURCE,
                "agent": "claude",
                "seq": seq,
                "agent_session_id": session,
                "resume_argv": resume,
                "session_start_source": start,
            });
            match crate::runtime_teardown::request(&socket, "pane.report_agent_session", params) {
                Ok(_) => return log(&format!("session {session} reported")),
                Err(err) if err.to_string().starts_with("resume_not_accepted") => {
                    std::thread::sleep(REPORT_AGAIN);
                }
                Err(err) => return log(&format!("session {session} could not be reported: {err}")),
            }
        }
        log(&format!(
            "session {session} was not accepted, a restart brings Claude back without the host"
        ));
    });
}

/// The stream as the app reads it. Only the person can read it.
struct Live {
    file: std::fs::File,
    written: u64,
}

impl Live {
    fn open(path: &Path) -> Option<Self> {
        let mut options = std::fs::OpenOptions::new();
        options.create(true).write(true).truncate(true);
        #[cfg(unix)]
        std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
        let file = options.open(path).ok()?;
        Some(Self { file, written: 0 })
    }

    /// True when the file was started anew after this line.
    fn write(&mut self, line: &str, turn_ended: bool) -> bool {
        let _ = self.file.write_all(line.as_bytes());
        let _ = self.file.write_all(b"\n");
        self.written += line.len() as u64 + 1;
        if turn_ended && self.written > LIVE_MOST_BYTES {
            use std::io::Seek;
            if self.file.set_len(0).is_ok() && self.file.seek(io::SeekFrom::Start(0)).is_ok() {
                self.written = 0;
                return true;
            }
        }
        false
    }
}

/// Raw keys and bracketed paste while the host runs, the terminal as it was after.
struct Terminal {
    raw: bool,
}

impl Terminal {
    fn open() -> Self {
        let raw = crossterm::terminal::enable_raw_mode().is_ok();
        let mut stdout = io::stdout();
        let _ = stdout.write_all(b"\x1b[?2004h\x1b[?25l\x1b[2J\x1b[H");
        let _ = stdout.flush();
        Self { raw }
    }
}

impl Drop for Terminal {
    fn drop(&mut self) {
        let mut stdout = io::stdout();
        let _ = stdout.write_all(b"\x1b[?2004l\x1b[?25h\r\n");
        let _ = stdout.flush();
        if self.raw {
            let _ = crossterm::terminal::disable_raw_mode();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_home_master_keeps_its_file_and_a_project_has_one_of_its_own() {
        for (project, expected) in [
            (None, "master-live.jsonl"),
            (Some("w2"), "master-live-w2.jsonl"),
            (Some("wAb9"), "master-live-wAb9.jsonl"),
            // Never a name that leaves the folder.
            (Some("../x"), "master-live.jsonl"),
            (Some(""), "master-live.jsonl"),
        ] {
            assert_eq!(
                live_file(project),
                expected,
                "the live file of the master of project {project:?}"
            );
        }
    }

    fn words(line: &str) -> Vec<String> {
        line.split(' ').map(str::to_string).collect()
    }

    #[test]
    fn claude_runs_in_stream_mode_with_the_setting() {
        let argv = claude_argv(&words("--model opus"), true);
        assert_eq!(
            argv[..2],
            words("claude --dangerously-skip-permissions")[..]
        );
        assert!(argv.join(" ").contains("-p --input-format stream-json --output-format stream-json --include-partial-messages --verbose --permission-prompt-tool stdio --model opus"));
        assert!(!claude_argv(&[], false).contains(&"--dangerously-skip-permissions".to_string()));
    }

    #[test]
    fn a_restart_resumes_the_same_session_with_the_same_options() {
        let argv = resume_argv(
            &words("--model m --resume old --append-system-prompt-file /a.md -c"),
            "new",
        );
        assert_eq!(
            argv,
            words("orchestrator master --model m --append-system-prompt-file /a.md --resume new")
        );
        crate::agent_resume::validate_resume_argv(&argv).unwrap();
    }
}
