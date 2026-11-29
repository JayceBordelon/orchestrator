//! Ends a whole runtime: its server and every process that server started.
//!
//! Processes are identified only from the server's own records. The server is
//! the peer of its own socket, each pane reports the pid it started, and the
//! rest follows from kernel facts about those processes (parent, session and
//! process group). Names and command lines are never consulted, and every
//! signal is preceded by a start time check so a reused pid is left alone.
//!
//! A process that fully daemonized (new session, and its parent already gone)
//! no longer carries any of those facts, so it is not found and keeps running.

use std::collections::{HashMap, HashSet};
use std::io::{self, BufRead as _, Write as _};
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use crate::platform::{process_record, process_table, ProcessRecord};

pub(crate) const DEFAULT_GRACE: Duration = Duration::from_secs(5);
/// How long killed processes may take to disappear.
const KILL_TIMEOUT: Duration = Duration::from_secs(5);
const POLL: Duration = Duration::from_millis(50);
const API_TIMEOUT: Duration = Duration::from_secs(2);

/// Where one runtime listens.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct RuntimeSockets {
    pub api: PathBuf,
    pub client: PathBuf,
}

/// Processes known to belong to one or more runtimes.
#[derive(Debug, Default)]
pub(crate) struct RuntimeProcesses {
    /// pid to start time.
    known: HashMap<u32, u64>,
    /// Sessions led by one of ours, keyed to the leader's start time.
    sessions: HashMap<u32, u64>,
    groups: HashMap<u32, u64>,
    protected: HashSet<u32>,
}

impl RuntimeProcesses {
    pub(crate) fn is_empty(&self) -> bool {
        self.known.is_empty()
    }

    pub(crate) fn len(&self) -> usize {
        self.known.len()
    }

    pub(crate) fn contains(&self, record: &ProcessRecord) -> bool {
        self.known.get(&record.pid) == Some(&record.start)
    }

    /// `pid` is never added, even when it descends from a runtime.
    pub(crate) fn protect(&mut self, pid: u32) {
        self.protected.insert(pid);
        self.known.remove(&pid);
    }

    fn add_server(&mut self, record: &ProcessRecord) {
        if !self.admits(record) {
            return;
        }
        self.known.insert(record.pid, record.start);
        // A server run by hand shares a shell's process group, so only a
        // session it leads itself says anything about its members.
        if record.session == record.pid {
            self.sessions.insert(record.pid, record.start);
        }
    }

    fn add(&mut self, record: &ProcessRecord) {
        if !self.admits(record) {
            return;
        }
        self.known.insert(record.pid, record.start);
        if record.session == record.pid {
            self.sessions.insert(record.pid, record.start);
        }
        if record.group == record.pid {
            self.groups.insert(record.pid, record.start);
        }
    }

    fn admits(&self, record: &ProcessRecord) -> bool {
        record.pid > 1 && !self.protected.contains(&record.pid)
    }

    /// Drops what is gone and adds everything that now follows from what is
    /// left.
    fn refresh(&mut self, table: &[ProcessRecord]) {
        let live: HashMap<u32, ProcessRecord> =
            table.iter().map(|record| (record.pid, *record)).collect();

        self.known
            .retain(|pid, start| live.get(pid).is_some_and(|record| record.start == *start));
        // The kernel keeps a session or group id reserved while it has
        // members. Once it has none the id can be reused, so stop trusting it.
        let trusted = |id: &u32, start: &u64, has_members: bool| match live.get(id) {
            Some(leader) => leader.start == *start,
            None => has_members,
        };
        self.sessions.retain(|id, start| {
            trusted(id, start, table.iter().any(|record| record.session == *id))
        });
        self.groups.retain(|id, start| {
            trusted(id, start, table.iter().any(|record| record.group == *id))
        });

        loop {
            let found: Vec<ProcessRecord> = table
                .iter()
                .filter(|record| {
                    self.admits(record) && !self.contains(record) && self.follows(record)
                })
                .copied()
                .collect();
            if found.is_empty() {
                return;
            }
            for record in &found {
                self.add(record);
            }
        }
    }

    fn follows(&self, record: &ProcessRecord) -> bool {
        let after = |owner: Option<&u64>| owner.is_some_and(|start| record.start >= *start);
        // A parent id always names a live process: orphans are re-parented.
        after(self.known.get(&record.parent))
            || after(self.sessions.get(&record.session))
            || after(self.groups.get(&record.group))
    }

    fn live(&self, table: &[ProcessRecord]) -> Vec<ProcessRecord> {
        table
            .iter()
            .filter(|record| self.contains(record))
            .copied()
            .collect()
    }

    /// The pid of `pid` or its nearest ancestor that belongs to the runtime.
    pub(crate) fn owner_of(&self, pid: u32) -> io::Result<Option<u32>> {
        let table = process_table()?;
        let by_pid: HashMap<u32, &ProcessRecord> =
            table.iter().map(|record| (record.pid, record)).collect();
        let mut current = pid;
        let mut seen = HashSet::new();
        while seen.insert(current) {
            let Some(record) = by_pid.get(&current) else {
                break;
            };
            if self.contains(record) {
                return Ok(Some(current));
            }
            current = record.parent;
        }
        Ok(None)
    }
}

#[derive(Debug, Default, PartialEq, Eq)]
pub(crate) struct TeardownOutcome {
    /// Every process that was asked to stop.
    pub signalled: usize,
    /// How many of those needed SIGKILL.
    pub killed: usize,
    /// Processes that could not be ended.
    pub survivors: Vec<u32>,
}

impl std::fmt::Display for TeardownOutcome {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let stopped = self.signalled.saturating_sub(self.survivors.len());
        write!(f, "stopped {stopped} processes")?;
        if self.killed > 0 {
            write!(f, ", {} by force", self.killed)?;
        }
        if !self.survivors.is_empty() {
            write!(f, ", still running: {:?}", self.survivors)?;
        }
        Ok(())
    }
}

/// Finds the processes of every runtime in `runtimes`. A runtime nobody serves
/// contributes nothing. Notes about incomplete records go to `warn`.
pub(crate) fn collect(
    runtimes: &[RuntimeSockets],
    mut warn: impl FnMut(String),
) -> io::Result<RuntimeProcesses> {
    let mut processes = RuntimeProcesses::default();
    for runtime in runtimes {
        for server in server_records(runtime)? {
            processes.add_server(&server);
        }
        match pane_records(&runtime.api) {
            Ok(panes) => panes.iter().for_each(|pane| processes.add(pane)),
            Err(err) if not_serving(&err) => {}
            Err(err) => warn(format!(
                "{} did not list its panes ({err}), using the server's process tree only",
                runtime.api.display()
            )),
        }
    }
    if !processes.is_empty() {
        processes.refresh(&process_table()?);
    }
    Ok(processes)
}

/// Asks every process to stop, forces the rest after `grace`, and returns once
/// none is left or the rest cannot be ended. Processes started meanwhile by
/// one of them are included.
pub(crate) fn terminate(
    processes: &mut RuntimeProcesses,
    grace: Duration,
) -> io::Result<TeardownOutcome> {
    let started = Instant::now();
    let mut asked: HashSet<(u32, u64)> = HashSet::new();
    let mut forced: HashSet<(u32, u64)> = HashSet::new();
    let mut empty_scans = 0;
    loop {
        let table = process_table()?;
        processes.refresh(&table);
        let live = processes.live(&table);
        empty_scans = if live.is_empty() { empty_scans + 1 } else { 0 };
        let expired = started.elapsed() >= grace + KILL_TIMEOUT;
        // One scan is not atomic, so a process forked during it needs another.
        if empty_scans >= 2 || (expired && !live.is_empty()) {
            return Ok(TeardownOutcome {
                signalled: asked.len(),
                killed: forced.len(),
                survivors: live.iter().map(|record| record.pid).collect(),
            });
        }
        for record in &live {
            let identity = (record.pid, record.start);
            if asked.insert(identity) {
                ask_to_stop(record);
            } else if started.elapsed() >= grace && signal(record, libc::SIGKILL) {
                forced.insert(identity);
            }
        }
        std::thread::sleep(POLL);
    }
}

fn ask_to_stop(record: &ProcessRecord) {
    // Interactive shells ignore SIGTERM but leave on a hangup, and a stopped
    // job needs SIGCONT to act on either.
    for number in [libc::SIGTERM, libc::SIGHUP, libc::SIGCONT] {
        signal(record, number);
    }
}

/// Signals exactly the recorded process, never a later one with the same pid.
fn signal(record: &ProcessRecord, number: libc::c_int) -> bool {
    let Ok(pid) = libc::pid_t::try_from(record.pid) else {
        return false;
    };
    let same = process_record(record.pid)
        .is_some_and(|now| now.start == record.start && now.uid == record.uid);
    // SAFETY: a positive pid addresses a single process.
    pid > 1 && same && unsafe { libc::kill(pid, number) } == 0
}

fn not_serving(err: &io::Error) -> bool {
    matches!(
        err.kind(),
        io::ErrorKind::NotFound | io::ErrorKind::ConnectionRefused
    )
}

/// The processes serving the runtime's sockets.
fn server_records(runtime: &RuntimeSockets) -> io::Result<Vec<ProcessRecord>> {
    let mut records = Vec::new();
    for socket in [&runtime.api, &runtime.client] {
        match server_record(socket) {
            Ok(record) if !records.contains(&record) => records.push(record),
            Ok(_) => {}
            Err(err) if not_serving(&err) => {}
            Err(err) => {
                return Err(io::Error::new(
                    err.kind(),
                    format!("cannot identify the server at {}: {err}", socket.display()),
                ))
            }
        }
    }
    Ok(records)
}

fn server_record(socket: &Path) -> io::Result<ProcessRecord> {
    let stream = connect(socket)?;
    let pid = crate::platform::local_stream_peer_pid(&stream)
        .ok_or_else(|| io::Error::other("the socket does not report its process"))?;
    let record = process_record(pid)
        .ok_or_else(|| io::Error::other("the server process is already gone"))?;
    // SAFETY: getuid has no preconditions.
    if record.uid != unsafe { libc::getuid() } {
        return Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            "the server belongs to another user",
        ));
    }
    Ok(record)
}

/// The server process behind `socket`, to notice when it was replaced.
pub(crate) fn server_identity(socket: &Path) -> io::Result<(u32, u64)> {
    server_record(socket).map(|record| (record.pid, record.start))
}

fn connect(socket: &Path) -> io::Result<crate::ipc::LocalStream> {
    crate::ipc::connect_local_stream_cancellable(
        socket,
        &std::sync::atomic::AtomicBool::new(false),
        Instant::now() + API_TIMEOUT,
    )
}

/// The process each pane of the server started.
fn pane_records(api: &Path) -> io::Result<Vec<ProcessRecord>> {
    let panes = request(api, "pane.list", serde_json::json!({}))?;
    let panes = panes["panes"]
        .as_array()
        .ok_or_else(|| io::Error::other("the pane list has an unknown shape"))?;
    let mut records = Vec::new();
    for pane in panes {
        let Some(pane_id) = pane["pane_id"].as_str() else {
            continue;
        };
        // A pane may close while this runs.
        let Ok(info) = request(
            api,
            "pane.process_info",
            serde_json::json!({ "pane_id": pane_id }),
        ) else {
            continue;
        };
        let record = info["process_info"]["shell_pid"]
            .as_u64()
            .and_then(|pid| u32::try_from(pid).ok())
            .and_then(process_record);
        // A pane process always leads its own session. Anything else is not
        // the process the server started.
        records.extend(record.filter(|record| record.session == record.pid));
    }
    Ok(records)
}

/// One API call in plain JSON, so it also works on an older server.
pub(crate) fn request(
    api: &Path,
    method: &str,
    params: serde_json::Value,
) -> io::Result<serde_json::Value> {
    request_within(api, method, params, API_TIMEOUT)
}

pub(crate) fn request_within(
    api: &Path,
    method: &str,
    params: serde_json::Value,
    timeout: Duration,
) -> io::Result<serde_json::Value> {
    use interprocess::local_socket::traits::Stream as _;

    let mut stream = connect(api)?;
    stream.set_send_timeout(Some(timeout))?;
    stream.set_recv_timeout(Some(timeout))?;
    let request = serde_json::json!({ "id": "runtime", "method": method, "params": params });
    stream.write_all(format!("{request}\n").as_bytes())?;
    let mut line = String::new();
    io::BufReader::new(stream).read_line(&mut line)?;
    let mut response: serde_json::Value = serde_json::from_str(&line)?;
    match response.get("error") {
        Some(error) => {
            let code = error["code"].as_str().unwrap_or_default();
            let message = error["message"].as_str().unwrap_or("request failed");
            // These are refusals before anything was typed, safe to retry.
            let kind = match code {
                "agent_not_ready" | "agent_blocked" | "agent_not_found" => {
                    io::ErrorKind::WouldBlock
                }
                _ => io::ErrorKind::Other,
            };
            Err(io::Error::new(kind, format!("{code}: {message}")))
        }
        None => Ok(response["result"].take()),
    }
}

/// The runtimes under one config directory: the default one and every named
/// session.
pub(crate) fn runtimes_under(config_dir: &Path, name: &str) -> Vec<RuntimeSockets> {
    let sockets = |dir: &Path| RuntimeSockets {
        api: dir.join(format!("{name}.sock")),
        client: dir.join(format!("{name}-client.sock")),
    };
    let mut runtimes = vec![sockets(config_dir)];
    if let Ok(entries) = std::fs::read_dir(config_dir.join("sessions")) {
        for entry in entries.flatten() {
            if entry.file_type().is_ok_and(|kind| kind.is_dir()) {
                runtimes.push(sockets(&entry.path()));
            }
        }
    }
    runtimes
}

#[cfg(test)]
#[path = "runtime_teardown/tests.rs"]
mod tests;
