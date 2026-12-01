//! The setting that keeps a closed lid from sleeping outlives the process that set
//! it. So a small process of its own sets it, for as long as the runtime says so
//! through a pipe. It clears it when the pipe ends, when the runtime is silent, and
//! when it is asked to end. What is left when both are killed at once is cleared at
//! the next start of a runtime.

use std::io::{self, Read as _, Write as _};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};

pub(crate) const COMMAND: &str = "__lid-guard";
const MARK_NAME: &str = "lid-held";
/// The runtime says it again at every look.
const SILENCE: Duration = Duration::from_secs(10);
const ANSWER: Duration = Duration::from_millis(500);

pub(crate) trait Lid {
    fn set(&mut self, on: bool) -> io::Result<()>;
}

/// In place of the Mac's setting, for tests.
struct FileLid(PathBuf);

impl Lid for FileLid {
    fn set(&mut self, on: bool) -> io::Result<()> {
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

/// The runtime's side.
pub(crate) struct Guard {
    dir: PathBuf,
    child: Option<Child>,
}

impl Guard {
    /// Clears what a killed runtime and its guard left on.
    pub(crate) fn open(dir: &Path) -> Self {
        let guard = Self {
            dir: dir.to_owned(),
            child: None,
        };
        if guard.mark().exists() {
            if let Some(mut lid) = backend() {
                guard.clear(lid.as_mut());
            }
        }
        guard
    }

    fn mark(&self) -> PathBuf {
        self.dir.join(MARK_NAME)
    }

    fn clear(&self, lid: &mut dyn Lid) {
        match lid.set(false) {
            Ok(()) => {
                let _ = std::fs::remove_file(self.mark());
            }
            Err(err) => tracing::warn!(%err, "lid not cleared"),
        }
    }

    /// Says what is really held.
    pub(crate) fn hold(&mut self, on: bool) -> bool {
        if backend().is_none() {
            return false;
        }
        if on {
            match self.tell() {
                Ok(()) => return true,
                Err(err) => tracing::warn!(%err, "no lid guard"),
            }
        }
        self.end();
        false
    }

    fn tell(&mut self) -> io::Result<()> {
        // Before it is set, so nothing that is on is without a mark. Each time, as a
        // runtime that hands over clears the mark after the next one wrote it.
        if !self.mark().exists() {
            std::fs::write(self.mark(), "")?;
        }
        if self.child.is_none() {
            self.child = Some(
                Command::new(std::env::current_exe()?)
                    .arg(COMMAND)
                    .stdin(Stdio::piped())
                    .stdout(Stdio::piped())
                    .stderr(Stdio::null())
                    .spawn()?,
            );
        }
        let child = self.child.as_mut().expect("just started");
        let ended = || io::Error::from(io::ErrorKind::BrokenPipe);
        child.stdin.as_mut().ok_or_else(ended)?.write_all(b"1")?;
        let answers = child.stdout.as_mut().ok_or_else(ended)?;
        // A guard that hangs must not hang the runtime.
        if !readable(answers) {
            return Err(io::Error::from(io::ErrorKind::TimedOut));
        }
        let mut said = [0];
        answers.read_exact(&mut said)?;
        (said == *b"1").then_some(()).ok_or_else(ended)
    }

    /// Also when the guard itself was killed.
    fn end(&mut self) {
        let Some(mut child) = self.child.take() else {
            return;
        };
        drop(child.stdin.take());
        let deadline = Instant::now() + ANSWER;
        while matches!(child.try_wait(), Ok(None)) {
            if Instant::now() >= deadline {
                let _ = child.kill();
                let _ = child.wait();
                break;
            }
            std::thread::sleep(Duration::from_millis(5));
        }
        if let Some(mut lid) = backend() {
            self.clear(lid.as_mut());
        }
    }
}

impl Drop for Guard {
    fn drop(&mut self) {
        self.end();
    }
}

#[cfg(unix)]
fn readable(answers: &std::process::ChildStdout) -> bool {
    use std::os::fd::AsRawFd as _;
    let mut poll = libc::pollfd {
        fd: answers.as_raw_fd(),
        events: libc::POLLIN,
        revents: 0,
    };
    unsafe { libc::poll(&mut poll, 1, ANSWER.as_millis() as libc::c_int) == 1 }
}

#[cfg(not(unix))]
fn readable(_answers: &std::process::ChildStdout) -> bool {
    true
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
                on = lid.set(true).is_ok();
                let said: &[u8] = if on { b"1" } else { b"0" };
                if io::stdout().write_all(said).is_err() || io::stdout().flush().is_err() {
                    break;
                }
            }
            _ => break,
        }
    }
    i32::from(lid.set(false).is_err())
}

#[cfg(not(unix))]
pub(crate) fn run() -> i32 {
    1
}
