//! Agents that a sleep of the Mac cut off in the middle of their work go on by
//! themselves. A request that was under way then fails, and its agent stands idle.
//! Whoever ended its turn, was stopped, or is the orchestrator is never told to.

use std::collections::HashMap;

use crate::api::schema::AgentStatus;

/// A shorter sleep does not cut a request off.
const SLEEP_MS: u64 = 60_000;
/// Idle for this long before each try. The network may take a while to come back.
const IDLE_MS: [u64; 3] = [20_000, 60_000, 180_000];
/// Idle for this long without the error on its screen: it ended by itself.
const ENDED_MS: u64 = 20_000;
/// Who still works after this long went on by itself.
const WATCH_MS: u64 = 15 * 60_000;

/// How the error of a cut off turn begins, where Claude puts it.
const ERRORS: [&str; 4] = [
    "API Error: Your computer went to sleep",
    "API Error: Connection error",
    "API Error: Unable to connect",
    "API Error: Request timed out",
];
const PROMPT: &str = "[Orchestrator] The Mac slept for";

fn idle_ms(tries: usize) -> u64 {
    let idle = IDLE_MS[tries.min(IDLE_MS.len() - 1)];
    // For tests on a real runtime.
    #[cfg(debug_assertions)]
    if std::env::var_os("ORCHESTRATOR_RT_TEST_SLEPT").is_some() {
        return idle / 20;
    }
    idle
}

/// How long this computer slept since it started, in milliseconds. A process or a
/// loop that stood still is not in it.
pub(crate) fn slept_ms() -> u64 {
    #[cfg(debug_assertions)]
    if let Some(path) = std::env::var_os("ORCHESTRATOR_RT_TEST_SLEPT") {
        let text = std::fs::read_to_string(path).unwrap_or_default();
        return text.trim().parse().unwrap_or(0);
    }
    #[cfg(target_os = "macos")]
    return clock(libc::CLOCK_MONOTONIC).saturating_sub(clock(libc::CLOCK_UPTIME_RAW));
    #[cfg(target_os = "linux")]
    return clock(libc::CLOCK_BOOTTIME).saturating_sub(clock(libc::CLOCK_MONOTONIC));
    #[cfg(not(any(target_os = "macos", target_os = "linux")))]
    0
}

#[cfg(any(target_os = "macos", target_os = "linux"))]
fn clock(id: libc::clockid_t) -> u64 {
    let mut time = libc::timespec {
        tv_sec: 0,
        tv_nsec: 0,
    };
    // SAFETY: the kernel fills the struct.
    unsafe { libc::clock_gettime(id, &mut time) };
    time.tv_sec as u64 * 1_000 + time.tv_nsec as u64 / 1_000_000
}

/// What the last thing on an agent's screen says of its turn.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Last {
    /// An answer, the person's or our own words, or a stop by the person.
    Ended,
    /// An error of a cut off turn.
    Cut,
    /// A prompt would not help.
    NotLoggedIn,
    /// Something where such an error stands, that is none we know.
    Unknown,
}

/// The error stands behind a ⎿ of its own. The words of an answer, of a person or of a
/// list that happen to begin like it are none.
pub(crate) fn last_on_screen(screen: &str) -> Last {
    for line in screen.lines().rev() {
        let line = line.trim_start();
        if let Some(said) = line.strip_prefix('⎿') {
            let said = said.trim_start();
            let begins = |known: &str| said.starts_with(known);
            return if ERRORS.iter().any(|error| begins(error)) {
                Last::Cut
            } else if begins("Not logged in") || begins("API Error: Not logged in") {
                Last::NotLoggedIn
            } else if begins("Interrupted") {
                Last::Ended
            } else {
                Last::Unknown
            };
        }
        let typed = line.trim_start_matches(['❯', '>']).trim_start();
        if let Some(said) = line.strip_prefix(['⏺', '●']) {
            let said = said.trim_start();
            // It may be an answer that begins so, and an error that stands there.
            let error = said.starts_with("API Error:")
                || said.starts_with("API Error (")
                || said.starts_with("Not logged in");
            return if error { Last::Unknown } else { Last::Ended };
        }
        if typed.starts_with(PROMPT) {
            return Last::Ended;
        }
    }
    Last::Ended
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Seen {
    pub(crate) pane_id: String,
    pub(crate) name: String,
    pub(crate) status: AgentStatus,
    /// It waits for a job or an answer, or reported that it is finished.
    pub(crate) rests: bool,
    /// It has an open task with n below m.
    pub(crate) unfinished: bool,
    pub(crate) master: bool,
    pub(crate) last: Last,
    /// Since anyone typed there, on a clock that stands still in a sleep.
    pub(crate) typed_ago_ms: Option<u64>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum Act {
    Prompt {
        pane_id: String,
        name: String,
        text: String,
    },
    /// A notification.
    Person(String),
}

#[derive(Debug)]
struct Cut {
    tries: usize,
    idle_since: Option<u64>,
    ended_since: Option<u64>,
    woke: u64,
    slept_ms: u64,
}

#[derive(Default)]
pub(crate) struct AfterSleep {
    slept_before: Option<u64>,
    working: Vec<String>,
    cut: HashMap<String, Cut>,
    /// What the person was not told yet.
    continued: Vec<String>,
}

impl AfterSleep {
    /// Someone was cut off and is not through with it, or was last seen at work, which
    /// would look like a sleep later.
    pub(crate) fn is_pending(&self) -> bool {
        !self.cut.is_empty() || !self.continued.is_empty() || !self.working.is_empty()
    }

    /// It gets its prompt from here, and no other one of the runtime's own meanwhile.
    pub(crate) fn has_in_hand(&self, pane_id: &str) -> bool {
        self.cut.contains_key(pane_id)
    }

    pub(crate) fn reads_screens(&self) -> bool {
        !self.cut.is_empty()
    }

    /// `slept` is the sum of all sleeps, see `slept_ms`.
    pub(crate) fn look(&mut self, seen: &[Seen], now: u64, slept: u64) -> Vec<Act> {
        let before = self.slept_before.replace(slept).unwrap_or(slept);
        let sleep = slept.saturating_sub(before);
        if sleep >= SLEEP_MS {
            for pane_id in self.working.drain(..) {
                tracing::info!(pane_id, sleep, "worked when the computer slept");
                self.cut.insert(
                    pane_id,
                    Cut {
                        tries: 0,
                        idle_since: None,
                        ended_since: None,
                        woke: now,
                        slept_ms: sleep,
                    },
                );
            }
        }
        self.working = seen
            .iter()
            .filter(|agent| agent.status == AgentStatus::Working)
            .map(|agent| agent.pane_id.clone())
            .collect();
        // Not in a pane whose agent is gone, and not for ever.
        self.cut.retain(|pane_id, cut| {
            now < cut.woke + WATCH_MS && seen.iter().any(|agent| agent.pane_id == *pane_id)
        });
        let mut acts = Vec::new();
        for agent in seen {
            let Some(cut) = self.cut.get_mut(&agent.pane_id) else {
                continue;
            };
            // Whoever types there has it in hand.
            let typed = agent
                .typed_ago_ms
                .is_some_and(|ago| ago < now.saturating_sub(cut.woke));
            if typed {
                tracing::info!(agent.pane_id, "typed to after the sleep, left alone");
                self.cut.remove(&agent.pane_id);
                continue;
            }
            if agent.rests || !matches!(agent.status, AgentStatus::Idle | AgentStatus::Done) {
                cut.idle_since = None;
                cut.ended_since = None;
                continue;
            }
            if agent.last == Last::Ended {
                cut.idle_since = None;
                let since = *cut.ended_since.get_or_insert(now);
                // A prompt that was just sent may not be on the screen as an answer yet.
                if now.saturating_sub(since) >= ENDED_MS {
                    tracing::info!(agent.pane_id, "its turn ended, not cut off by the sleep");
                    self.cut.remove(&agent.pane_id);
                }
                continue;
            }
            cut.ended_since = None;
            let name = if agent.master {
                "The orchestrator"
            } else {
                &agent.name
            };
            let word = match agent.last {
                Last::NotLoggedIn => Some(format!("{name} is not logged in after the sleep.")),
                // A moment, as it may be the output of a command that it goes on from.
                Last::Unknown => {
                    let since = *cut.idle_since.get_or_insert(now);
                    if now.saturating_sub(since) < idle_ms(0) {
                        continue;
                    }
                    Some(format!("{name} may be cut off by the sleep."))
                }
                Last::Cut if agent.master => Some(format!("{name} was cut off by the sleep.")),
                Last::Cut | Last::Ended => None,
            };
            if let Some(word) = word {
                acts.push(Act::Person(word));
                self.cut.remove(&agent.pane_id);
                continue;
            }
            let since = *cut.idle_since.get_or_insert(now);
            if now.saturating_sub(since) < idle_ms(cut.tries) {
                continue;
            }
            if cut.tries == 0 || (agent.unfinished && cut.tries < IDLE_MS.len()) {
                acts.push(Act::Prompt {
                    pane_id: agent.pane_id.clone(),
                    name: agent.name.clone(),
                    text: format!(
                        "{PROMPT} {} and your work was cut off. Go on where you were. If you \
                         were finished, report it with `orchestrator progress`.",
                        length(cut.slept_ms)
                    ),
                });
            } else {
                acts.push(Act::Person(format!(
                    "{} was cut off by the sleep and still stands.",
                    agent.name
                )));
                self.cut.remove(&agent.pane_id);
            }
        }
        if !self.continued.is_empty() {
            let names = std::mem::take(&mut self.continued).join(", ");
            acts.push(Act::Person(format!(
                "Cut off by the sleep and told to go on: {names}."
            )));
        }
        acts
    }

    /// It was delivered, so it counts.
    pub(crate) fn did(&mut self, act: &Act) {
        let Act::Prompt { pane_id, name, .. } = act else {
            return;
        };
        if let Some(cut) = self.cut.get_mut(pane_id) {
            if cut.tries == 0 {
                self.continued.push(name.clone());
            }
            cut.tries += 1;
            cut.idle_since = None;
        }
    }
}

fn length(ms: u64) -> String {
    let minutes = ms / 60_000;
    match (minutes / 60, minutes % 60) {
        (0, 0) => format!("{} s", ms / 1000),
        (0, minutes) => format!("{minutes} min"),
        (hours, minutes) => format!("{hours} h {minutes} min"),
    }
}

#[cfg(test)]
mod tests;
