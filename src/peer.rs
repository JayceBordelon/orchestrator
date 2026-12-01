//! Who is at the other end of a connection, as it was seen when the connection
//! opened. Every decision is about what was seen then, and no pid is looked up
//! later, because a process can have ended by then and its pid be another's.
//!
//! The kernel names the process that used the other end last. One rule for every
//! request: who opened the connection and who sent the request must each be allowed
//! what it asks. A sender that is gone when it is looked at counts for nothing, and
//! the opener counts alone. An opener that is gone before the connection was accepted
//! is nobody, because the kernel names no process then.

use std::sync::Arc;

/// A process, as it was seen.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Seen {
    pub(crate) pid: u32,
    /// Two processes of one pid differ in this.
    pub(crate) start: u64,
    /// Itself and what it descends from, nearest first.
    pub(crate) parents: Vec<u32>,
    /// The sessions of those, which stay when a parent is lost.
    pub(crate) sessions: Vec<u32>,
    /// The kernel says that a person started it.
    pub(crate) by_person: bool,
    /// For a person to read.
    pub(crate) line: String,
}

impl Seen {
    pub(crate) fn kin(&self) -> impl Iterator<Item = &u32> {
        self.parents.iter().chain(&self.sessions)
    }

    /// Nothing for a process that ended meanwhile.
    #[cfg(unix)]
    pub(crate) fn now(pid: u32) -> Option<Self> {
        let start = kernel::start(pid)?;
        let parents = crate::platform::process_ancestry(pid);
        let sessions = parents
            .iter()
            .filter_map(|pid| crate::platform::process_session(*pid))
            .collect();
        let seen = Self {
            pid,
            start,
            sessions,
            by_person: crate::platform::started_by_a_person(pid),
            line: crate::platform::process_line(pid),
            parents,
        };
        (kernel::start(pid) == Some(start)).then_some(seen)
    }

    #[cfg(not(unix))]
    pub(crate) fn now(_pid: u32) -> Option<Self> {
        None
    }

    /// Who has the other end, taken before anything is read.
    #[cfg(unix)]
    pub(crate) fn opener(stream: &crate::ipc::LocalStream) -> Option<Self> {
        Self::now(kernel::peer(stream)?)
    }

    #[cfg(not(unix))]
    pub(crate) fn opener(_stream: &crate::ipc::LocalStream) -> Option<Self> {
        None
    }
}

/// Who asks: the opener, and who sent the request when that is another.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Peer(Arc<(Seen, Option<Seen>)>);

impl Peer {
    pub(crate) fn new(opener: Seen, sender: Option<Seen>) -> Self {
        Self(Arc::new((opener, sender)))
    }

    /// A process the runtime itself names.
    pub(crate) fn of(pid: u32) -> Option<Self> {
        Some(Self::new(Seen::now(pid)?, None))
    }

    /// With who sent what was just read.
    pub(crate) fn heard(opener: Option<Seen>, stream: &crate::ipc::LocalStream) -> Option<Self> {
        let opener = opener?;
        #[cfg(unix)]
        let sender = kernel::peer(stream)
            .filter(|pid| *pid != opener.pid || kernel::start(*pid) != Some(opener.start))
            .and_then(Seen::now);
        #[cfg(not(unix))]
        let sender = {
            let _ = stream;
            None
        };
        Some(Self::new(opener, sender))
    }

    /// Each of them must be allowed.
    pub(crate) fn each(&self) -> impl Iterator<Item = &Seen> {
        std::iter::once(&self.0 .0).chain(&self.0 .1)
    }
}

#[cfg(unix)]
mod kernel {
    pub(super) fn peer(stream: &crate::ipc::LocalStream) -> Option<u32> {
        crate::platform::local_stream_peer_pid(stream)
    }

    pub(super) fn start(pid: u32) -> Option<u64> {
        #[cfg(test)]
        if let Some(start) = super::tests::faked_start(pid) {
            return start;
        }
        crate::platform::process_start_token(pid)
    }
}

#[cfg(test)]
impl Seen {
    pub(crate) fn test(pid: u32) -> Self {
        Self {
            pid,
            start: 1,
            parents: vec![pid],
            sessions: Vec::new(),
            by_person: false,
            line: format!("test {pid}"),
        }
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use std::cell::RefCell;
    use std::collections::{HashMap, VecDeque};

    std::thread_local! {
        static STARTS: RefCell<HashMap<u32, VecDeque<Option<u64>>>> = RefCell::default();
    }

    pub(super) fn faked_start(pid: u32) -> Option<Option<u64>> {
        STARTS.with(|starts| starts.borrow_mut().get_mut(&pid)?.pop_front())
    }

    /// What this thread sees of that pid at its next looks: the start of a process,
    /// another start for a pid that was given anew, or that nobody has it.
    pub(crate) fn fake_starts(pid: u32, looks: &[Option<u64>]) {
        STARTS.with(|starts| {
            starts
                .borrow_mut()
                .insert(pid, looks.iter().copied().collect())
        });
    }

    #[cfg(unix)]
    #[test]
    fn a_process_that_ended_while_it_was_looked_at_is_not_seen() {
        let me = std::process::id();
        let seen = Seen::now(me).unwrap();
        assert!(seen.parents.first() == Some(&me) && seen.kin().count() > 1);
        for looks in [&[None][..], &[Some(1), None], &[Some(1), Some(2)]] {
            fake_starts(me, looks);
            assert_eq!(Seen::now(me), None, "{looks:?}");
        }
        assert_eq!(Seen::now(99_999_999), None);
    }
}
