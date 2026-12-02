//! The setting that keeps a closed lid from sleeping outlives the process that set
//! it. So a small process of its own sets it, for as long as the runtime says so
//! through a pipe. It clears it when the pipe ends, when the runtime is silent, and
//! when it is asked to end. What is left when both are killed at once is cleared at
//! the next start of a runtime.

use std::io::{self, Read as _, Write as _};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::time::{Duration, Instant};

pub(crate) const COMMAND: &str = "__lid-guard";
const MARK_NAME: &str = "lid-held";
/// A guard that hears nothing for this long lets go, one that says nothing for this
/// long is ended, and no beat is sent when the runtime's loop stood for this long.
const SILENCE: Duration = Duration::from_secs(10);
const BEAT: Duration = Duration::from_millis(500);
/// Between tries after a failure, twice as long each time.
const FIRST_PAUSE: Duration = Duration::from_secs(1);
const LAST_PAUSE: Duration = Duration::from_secs(60);
/// At the runtime's end. The guard clears by itself when its pipe ends.
const GOODBYE: Duration = Duration::from_secs(2);

pub(crate) trait Lid {
    fn set(&mut self, on: bool) -> io::Result<()>;
}

/// In place of the Mac's setting, for tests.
struct FileLid(PathBuf);

impl Lid for FileLid {
    fn set(&mut self, on: bool) -> io::Result<()> {
        // What a test wants to go wrong: a file beside it, with how long it takes.
        let beside = |name: &str| self.0.with_extension(name);
        if let Ok(ms) = std::fs::read_to_string(beside(if on { "slow-set" } else { "slow-clear" }))
        {
            std::thread::sleep(Duration::from_millis(ms.trim().parse().unwrap_or(0)));
        }
        if on && beside("tries").exists() {
            let mut tries = std::fs::OpenOptions::new()
                .append(true)
                .open(beside("tries"))?;
            tries.write_all(b".")?;
        }
        // A guard that says yes as often as the file says, and dies at the next beat.
        static SETS: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
        if on {
            let before = SETS.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
            let lives = std::fs::read_to_string(beside("die"));
            if lives.is_ok_and(|lives| lives.trim().parse() == Ok(before)) {
                std::process::exit(9);
            }
        }
        if beside(if on { "no-set" } else { "no-clear" }).exists() {
            return Err(io::Error::other("refused by the test"));
        }
        std::fs::write(&self.0, if on { "1" } else { "0" })
    }
}

fn backend() -> Option<Box<dyn Lid>> {
    #[cfg(debug_assertions)]
    if let Some(path) = std::env::var_os("ORCHESTRATOR_RT_TEST_LID") {
        return Some(Box::new(FileLid(path.into())));
    }
    #[cfg(all(feature = "lid-live", target_os = "macos", not(test)))]
    {
        Some(Box::new(live::LiveLid))
    }
    #[cfg(not(all(feature = "lid-live", target_os = "macos", not(test))))]
    None
}

pub(crate) fn is_available() -> bool {
    backend().is_some()
}

// Tests run on debug builds, and those never have the live call.
#[cfg(all(feature = "lid-live", debug_assertions))]
compile_error!("lid-live is for release builds only");

/// The Mac's setting. Not in a build without the feature, and in no test.
#[cfg(all(feature = "lid-live", target_os = "macos", not(test)))]
mod live {
    use std::ffi::{c_char, c_void};
    use std::io;

    /// kPMSetClamshellSleepState of IOPMLibDefs.h.
    const SET_CLAMSHELL_SLEEP_STATE: u32 = 12;

    #[link(name = "IOKit", kind = "framework")]
    unsafe extern "C" {
        fn IOServiceMatching(name: *const c_char) -> *mut c_void;
        fn IOServiceGetMatchingService(port: u32, matching: *mut c_void) -> u32;
        fn IOServiceOpen(service: u32, task: u32, kind: u32, connection: *mut u32) -> i32;
        fn IOServiceClose(connection: u32) -> i32;
        fn IOObjectRelease(object: u32) -> i32;
        fn IOConnectCallScalarMethod(
            connection: u32,
            selector: u32,
            input: *const u64,
            inputs: u32,
            output: *mut u64,
            outputs: *mut u32,
        ) -> i32;
    }

    unsafe extern "C" {
        static mach_task_self_: u32;
    }

    pub(super) struct LiveLid;

    impl super::Lid for LiveLid {
        fn set(&mut self, on: bool) -> io::Result<()> {
            let failed = |what: &str, code: i32| io::Error::other(format!("{what}: {code:#x}"));
            unsafe {
                let matching = IOServiceMatching(c"IOPMrootDomain".as_ptr());
                let service = IOServiceGetMatchingService(0, matching);
                if service == 0 {
                    return Err(failed("no root domain", 0));
                }
                let mut connection = 0;
                let opened = IOServiceOpen(service, mach_task_self_, 0, &mut connection);
                IOObjectRelease(service);
                if opened != 0 {
                    return Err(failed("not opened", opened));
                }
                let disable = u64::from(on);
                let set = IOConnectCallScalarMethod(
                    connection,
                    SET_CLAMSHELL_SLEEP_STATE,
                    &disable,
                    1,
                    std::ptr::null_mut(),
                    std::ptr::null_mut(),
                );
                IOServiceClose(connection);
                match set {
                    0 => Ok(()),
                    code => Err(failed("not set", code)),
                }
            }
        }
    }
}

/// What is known of the setting.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub(crate) enum State {
    #[default]
    Off,
    On,
    /// It may be on, and could not be cleared.
    NotReleased,
}

struct Shared {
    wanted: bool,
    /// When the runtime's loop last looked.
    looked: Option<Instant>,
    state: State,
    /// For the journal.
    steps: Vec<&'static str>,
    stop: bool,
}

/// The runtime's side. All waiting is on a thread of its own, so the loop never does.
pub(crate) struct Guard {
    dir: PathBuf,
    available: bool,
    shared: Arc<(Mutex<Shared>, Condvar)>,
    thread: Option<std::thread::JoinHandle<()>>,
}

fn locked(shared: &Mutex<Shared>) -> MutexGuard<'_, Shared> {
    shared.lock().unwrap_or_else(|err| err.into_inner())
}

impl Guard {
    /// What a killed runtime and its guard left on is cleared at the first look, unless
    /// that look wants it on.
    pub(crate) fn open(dir: &Path) -> Self {
        let available = is_available();
        let left_on = dir.join(MARK_NAME).exists();
        Self {
            dir: dir.to_owned(),
            available,
            shared: Arc::new((
                Mutex::new(Shared {
                    wanted: false,
                    looked: None,
                    // Nothing here can clear what another runtime set.
                    state: if left_on && !available {
                        State::NotReleased
                    } else {
                        State::Off
                    },
                    steps: Vec::new(),
                    stop: false,
                }),
                Condvar::new(),
            )),
            thread: None,
        }
    }

    pub(crate) fn state(&self) -> State {
        locked(&self.shared.0).state
    }

    /// Asked for, held, or left on by another process. Also before the first answer of
    /// the guard, or a release that comes that soon would be lost.
    pub(crate) fn is_unsettled(&self) -> bool {
        if !self.available {
            return false;
        }
        let shared = locked(&self.shared.0);
        shared.wanted
            || shared.state != State::Off
            || !shared.steps.is_empty()
            || (self.thread.is_none() && self.dir.join(MARK_NAME).exists())
    }

    pub(crate) fn steps(&mut self) -> Vec<&'static str> {
        std::mem::take(&mut locked(&self.shared.0).steps)
    }

    /// Says at once what is known. What is done about it is seen at a later look.
    pub(crate) fn hold(&mut self, on: bool) -> bool {
        if !self.available {
            return false;
        }
        if self.thread.is_none() && (on || self.is_unsettled()) {
            let worker = Worker::new(self.dir.clone(), Arc::clone(&self.shared));
            match std::thread::Builder::new()
                .name("lid".into())
                .spawn(move || worker.run())
            {
                Ok(thread) => self.thread = Some(thread),
                Err(err) => tracing::warn!(%err, "no thread for the lid"),
            }
        }
        let mut shared = locked(&self.shared.0);
        shared.looked = Some(Instant::now());
        if std::mem::replace(&mut shared.wanted, on) != on {
            self.shared.1.notify_one();
        }
        shared.state != State::Off
    }
}

impl Drop for Guard {
    fn drop(&mut self) {
        let Some(thread) = self.thread.take() else {
            return;
        };
        *spawned() = None;
        locked(&self.shared.0).stop = true;
        self.shared.1.notify_one();
        let deadline = Instant::now() + GOODBYE;
        while !thread.is_finished() && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(5));
        }
    }
}

struct Running {
    child: Child,
    /// Since when an answer is due.
    asked: Option<Instant>,
    yes_since: Option<Instant>,
}

enum Heard {
    Nothing,
    Yes,
    No,
    Gone,
}

struct Worker {
    dir: PathBuf,
    shared: Arc<(Mutex<Shared>, Condvar)>,
    running: Option<Running>,
    /// Of the guard, until one held for a while.
    failures: u32,
    not_before: Option<Instant>,
    /// Of clearing. A release never waits for the guard's pauses.
    clear_failures: u32,
    clear_not_before: Option<Instant>,
}

/// Twice as long each time.
fn pause(failures: u32) -> Duration {
    (FIRST_PAUSE * 2_u32.pow(failures.min(6))).min(LAST_PAUSE)
}

impl Worker {
    fn new(dir: PathBuf, shared: Arc<(Mutex<Shared>, Condvar)>) -> Self {
        Self {
            dir,
            shared,
            running: None,
            failures: 0,
            not_before: None,
            clear_failures: 0,
            clear_not_before: None,
        }
    }

    fn run(mut self) {
        let mut before = (false, false);
        loop {
            let (wanted, fresh, stop) = {
                let shared = locked(&self.shared.0);
                // A change that came during the last step does not wait for a beat.
                let (shared, _) = self
                    .shared
                    .1
                    .wait_timeout_while(shared, BEAT, |now| (now.wanted, now.stop) == before)
                    .unwrap_or_else(|err| err.into_inner());
                let fresh = shared.looked.is_some_and(|at| at.elapsed() < SILENCE);
                (shared.wanted, fresh, shared.stop)
            };
            before = (wanted, stop);
            self.step(wanted && !stop, fresh);
            if stop {
                return;
            }
        }
    }

    fn step(&mut self, wanted: bool, fresh: bool) {
        if !wanted {
            if self.running.is_some() || self.mark().exists() {
                self.end(Some("the lid is released"));
            }
            return;
        }
        let Some(running) = &mut self.running else {
            if fresh && self.not_before.is_none_or(|at| Instant::now() >= at) {
                if let Err(err) = self.start() {
                    tracing::warn!(%err, "no lid guard");
                    self.failed();
                }
            }
            return;
        };
        match running.hear() {
            Heard::Nothing => {}
            Heard::Yes => {
                running.asked = None;
                match running.yes_since {
                    None => {
                        running.yes_since = Some(Instant::now());
                        self.say(State::On, Some("the lid is held"));
                    }
                    // One that says yes and dies at once does not begin anew each time.
                    Some(since) if since.elapsed() >= SILENCE => self.failures = 0,
                    Some(_) => {}
                }
                return;
            }
            Heard::No => return self.give_up("the lid is refused"),
            Heard::Gone => return self.give_up("the lid's guard is gone"),
        }
        // Late is not dead. One that never answers is.
        match running.asked {
            Some(at) if at.elapsed() >= SILENCE => self.give_up("the lid's guard does not answer"),
            Some(_) => {}
            None if fresh => {
                // A runtime that hands over clears the mark after this one wrote it.
                let mark = self.dir.join(MARK_NAME);
                if (!mark.exists() && std::fs::write(&mark, "").is_err()) || running.ask().is_err()
                {
                    self.give_up("the lid's guard is gone");
                }
            }
            None => {}
        }
    }

    fn mark(&self) -> PathBuf {
        self.dir.join(MARK_NAME)
    }

    fn start(&mut self) -> io::Result<()> {
        // Before it is set, so nothing that is on is without a mark.
        std::fs::write(self.mark(), "")?;
        let child = Command::new(std::env::current_exe()?)
            .arg(COMMAND)
            .arg(crate::api::socket_path())
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()?;
        // Before its first byte, and it asks after that.
        let pid = child.id();
        *spawned() = crate::platform::process_start_token(pid).map(|token| (pid, token));
        let mut running = Running {
            child,
            asked: None,
            yes_since: None,
        };
        let asked = running.ask();
        self.running = Some(running);
        // Also for one that is released before it answers, and not for each try.
        if self.failures == 0 {
            locked(&self.shared.0).steps.push("the lid is being set");
        }
        asked
    }

    fn give_up(&mut self, why: &'static str) {
        let held = self
            .running
            .as_ref()
            .is_some_and(|running| running.yes_since.is_some());
        let first = self.failures == 0;
        if first || held {
            tracing::warn!(why);
        }
        self.end((first || held).then_some(why));
        self.failed();
    }

    fn failed(&mut self) {
        self.not_before = Some(Instant::now() + pause(self.failures));
        self.failures += 1;
    }

    /// Ends the guard, which clears, and clears too, for one that was killed.
    fn end(&mut self, why: Option<&'static str>) {
        if let Some(mut running) = self.running.take() {
            // Before its pid can be another process.
            *spawned() = None;
            drop(running.child.stdin.take());
            let deadline = Instant::now() + SILENCE;
            while matches!(running.child.try_wait(), Ok(None)) {
                if Instant::now() >= deadline {
                    let _ = running.child.kill();
                    let _ = running.child.wait();
                    break;
                }
                std::thread::sleep(Duration::from_millis(5));
            }
        } else if self.clear_not_before.is_some_and(|at| Instant::now() < at) {
            // A clear that failed, tried again later.
            return;
        }
        let Some(mut lid) = backend() else { return };
        match lid.set(false) {
            Ok(()) => {
                let _ = std::fs::remove_file(self.mark());
                self.clear_failures = 0;
                self.clear_not_before = None;
                self.say(State::Off, why);
            }
            Err(err) => {
                tracing::error!(%err, "lid NOT released");
                let first = locked(&self.shared.0).state != State::NotReleased;
                self.say(
                    State::NotReleased,
                    first.then_some("the lid could NOT be released"),
                );
                self.clear_not_before = Some(Instant::now() + pause(self.clear_failures));
                self.clear_failures += 1;
            }
        }
    }

    fn say(&self, state: State, step: Option<&'static str>) {
        let mut shared = locked(&self.shared.0);
        shared.state = state;
        shared.steps.extend(step);
    }
}

impl Running {
    fn ask(&mut self) -> io::Result<()> {
        let pipe = self.child.stdin.as_mut();
        pipe.ok_or_else(|| io::Error::from(io::ErrorKind::BrokenPipe))?
            .write_all(b"1")?;
        self.asked = Some(Instant::now());
        Ok(())
    }

    fn hear(&mut self) -> Heard {
        let Some(answers) = self.child.stdout.as_mut() else {
            return Heard::Gone;
        };
        if !readable(answers) {
            return Heard::Nothing;
        }
        let mut said = [0];
        match answers.read(&mut said) {
            Ok(1) if said == *b"1" => Heard::Yes,
            Ok(1) => Heard::No,
            Ok(_) => Heard::Gone,
            Err(err) if err.kind() == io::ErrorKind::Interrupted => Heard::Nothing,
            Err(_) => Heard::Gone,
        }
    }
}

/// Without waiting. One that a signal cut short is asked again at the next beat.
#[cfg(unix)]
fn readable(answers: &std::process::ChildStdout) -> bool {
    use std::os::fd::AsRawFd as _;
    let mut poll = libc::pollfd {
        fd: answers.as_raw_fd(),
        events: libc::POLLIN,
        revents: 0,
    };
    // SAFETY: one descriptor, which the child's handle keeps open.
    unsafe { libc::poll(&mut poll, 1, 0) == 1 }
}

#[cfg(not(unix))]
fn readable(_answers: &std::process::ChildStdout) -> bool {
    false
}

/// The one guard that this runtime started by itself, as the kernel names it.
static SPAWNED: Mutex<Option<(u32, u64)>> = Mutex::new(None);

fn spawned() -> MutexGuard<'static, Option<(u32, u64)>> {
    SPAWNED.lock().unwrap_or_else(|err| err.into_inner())
}

/// Whether the process that asks is that guard. Nothing a caller can say counts.
/// Who opened the connection and who sent the request, each of them.
pub(crate) fn is_mine(peer: Option<&crate::peer::Peer>) -> bool {
    let guard = *spawned();
    peer.is_some_and(|peer| {
        guard.is_some_and(|guard| peer.each().all(|seen| (seen.pid, seen.start) == guard))
    })
}

/// Whether the parent is a runtime, the listener of its socket and the same program,
/// and whether it started this process as its guard. None while it can not be asked.
/// A program in a pane has the same parent, and is told no. Any program of the same
/// user can still start a runtime of its own, see AWAKE.md.
#[cfg(target_os = "macos")]
fn started_by_runtime(parent: libc::pid_t, socket: &Path) -> Option<bool> {
    use std::io::BufRead as _;
    use std::os::fd::AsRawFd as _;
    let mut stream = std::os::unix::net::UnixStream::connect(socket).ok()?;
    let mut pid: libc::pid_t = 0;
    let mut size = std::mem::size_of::<libc::pid_t>() as libc::socklen_t;
    // SAFETY: the kernel writes a pid into the place of that size.
    let found = unsafe {
        libc::getsockopt(
            stream.as_raw_fd(),
            libc::SOL_LOCAL,
            libc::LOCAL_PEERPID,
            (&raw mut pid).cast(),
            &mut size,
        )
    };
    let program = |pid: libc::pid_t| crate::platform::process_path(pid as u32);
    let is_runtime = found == 0
        && pid == parent
        && program(parent).is_some()
        && program(parent) == program(std::process::id() as libc::pid_t);
    if !is_runtime {
        return None;
    }
    let patience = Some(SILENCE / 2);
    stream.set_read_timeout(patience).ok()?;
    stream.set_write_timeout(patience).ok()?;
    stream
        .write_all(b"{\"id\":\"guard\",\"method\":\"awake.guard\",\"params\":{}}\n")
        .ok()?;
    let mut line = String::new();
    io::BufReader::new(stream.take(4096))
        .read_line(&mut line)
        .ok()?;
    let said: serde_json::Value = serde_json::from_str(&line).ok()?;
    Some(said.get("error").is_none() && said.get("result").is_some())
}

#[cfg(all(unix, not(target_os = "macos")))]
fn started_by_runtime(_parent: libc::pid_t, _socket: &Path) -> Option<bool> {
    Some(false)
}

/// The guard's side, until the pipe ends.
#[cfg(unix)]
pub(crate) fn run() -> i32 {
    use std::os::fd::AsRawFd as _;
    use std::sync::atomic::{AtomicBool, Ordering};

    static ASKED: AtomicBool = AtomicBool::new(false);
    extern "C" fn asked(_signal: libc::c_int) {
        ASKED.store(true, Ordering::Relaxed);
    }

    let Some(mut lid) = backend() else { return 1 };
    let socket = PathBuf::from(std::env::args_os().nth(2).unwrap_or_default());
    // SAFETY: asks the kernel for a number.
    let parent = unsafe { libc::getppid() };
    // A signal to the runtime's group must not take the guard before the runtime.
    unsafe {
        libc::setsid();
        for signal in [libc::SIGTERM, libc::SIGINT, libc::SIGHUP] {
            let handler = asked as extern "C" fn(libc::c_int);
            libc::signal(signal, handler as libc::sighandler_t);
        }
        libc::signal(libc::SIGPIPE, libc::SIG_IGN);
    }
    let stdin = io::stdin();
    let mut on = false;
    let mut known = false;
    // A runtime that is just taking over has its socket a moment later.
    let patience = Instant::now() + SILENCE / 2;
    loop {
        let mut poll = libc::pollfd {
            fd: stdin.as_raw_fd(),
            events: libc::POLLIN,
            revents: 0,
        };
        let ready = unsafe { libc::poll(&mut poll, 1, SILENCE.as_millis() as libc::c_int) };
        if ASKED.load(Ordering::Relaxed) {
            break;
        }
        if ready < 0 {
            if io::Error::last_os_error().kind() == io::ErrorKind::Interrupted {
                continue;
            }
            break;
        }
        if ready == 0 {
            if on && lid.set(false).is_ok() {
                on = false;
            }
            continue;
        }
        let mut byte = [0_u8];
        match unsafe { libc::read(stdin.as_raw_fd(), byte.as_mut_ptr().cast(), 1) } {
            1 => {
                while !known && Instant::now() < patience {
                    match started_by_runtime(parent, &socket) {
                        Some(true) => known = true,
                        // Whoever this is, it is not the guard.
                        Some(false) => return 1,
                        None => std::thread::sleep(Duration::from_millis(100)),
                    }
                }
                // Nobody else feeds it, not through a pipe that was passed on either.
                let same = unsafe { libc::getppid() } == parent;
                on = known && same && lid.set(true).is_ok();
                let said: &[u8] = if on { b"1" } else { b"0" };
                if io::stdout().write_all(said).is_err() || io::stdout().flush().is_err() {
                    break;
                }
            }
            _ => break,
        }
    }
    // One that never was a runtime's guard touches nothing.
    i32::from(known && lid.set(false).is_err())
}

#[cfg(not(unix))]
pub(crate) fn run() -> i32 {
    1
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Finding 97. The record is of one process, and its pid alone is not enough.
    #[cfg(target_os = "macos")]
    #[test]
    fn only_the_process_that_was_started_is_the_guard() {
        use crate::peer::{Peer, Seen};
        let me = Seen::now(std::process::id()).unwrap();
        let alone = Peer::new(me.clone(), None);
        assert!(!is_mine(Some(&alone)), "nothing was started");
        *spawned() = Some((me.pid, me.start));
        assert!(is_mine(Some(&alone)));
        assert!(!is_mine(None));
        assert!(!is_mine(Some(&Peer::new(Seen::test(1), None))));
        // Opened by it and sent by another, or the other way around.
        assert!(!is_mine(Some(&Peer::new(me.clone(), Some(Seen::test(1))))));
        assert!(!is_mine(Some(&Peer::new(Seen::test(1), Some(me.clone())))));
        // The guard was killed, and its pid was given anew.
        *spawned() = Some((me.pid, me.start - 1));
        assert!(!is_mine(Some(&alone)));
        *spawned() = None;
        assert!(!is_mine(Some(&alone)));
    }

    fn worker(name: &str) -> Worker {
        let dir = std::env::temp_dir().join(format!("orch-guard-{name}-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let guard = Guard::open(&dir);
        let mut worker = Worker::new(dir, Arc::clone(&guard.shared));
        let child = Command::new("/bin/cat")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .unwrap();
        worker.running = Some(Running {
            child,
            asked: None,
            yes_since: None,
        });
        *spawned() = Some((1, 1));
        worker
    }

    /// Finding 109. Nobody is the guard while none is wanted, in each way that one ends.
    #[cfg(unix)]
    #[test]
    fn the_record_is_empty_once_a_guard_ends() {
        let mut released = worker("released");
        released.step(false, true);
        assert_eq!(*spawned(), None, "released");

        let mut given_up = worker("given-up");
        given_up.give_up("gone");
        assert_eq!(*spawned(), None, "given up");

        let mut dropped = Guard::open(&released.dir);
        dropped.thread = Some(std::thread::spawn(|| {}));
        *spawned() = Some((1, 1));
        drop(dropped);
        assert_eq!(*spawned(), None, "dropped");
        for worker in [released, given_up] {
            let _ = std::fs::remove_dir_all(worker.dir);
        }
    }
}
