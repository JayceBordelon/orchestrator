//! Agents that a sleep of the Mac cut off in the middle of their work go on by
//! themselves. A request that was under way then fails, and its agent stands idle.

use std::collections::HashMap;

use crate::api::schema::AgentStatus;

/// The runtime looks every few seconds, so a longer gap was a sleep.
fn gap_ms() -> u64 {
    // For tests on a real runtime.
    #[cfg(debug_assertions)]
    if let Ok(Ok(gap)) = std::env::var("ORCHESTRATOR_RT_SLEEP_GAP_MS").map(|text| text.parse()) {
        return gap;
    }
    60_000
}

/// Idle for this long before each try. The network may take a while to come back.
const IDLE_MS: [u64; 3] = [20_000, 60_000, 180_000];
/// Who still works after this long went on by itself.
const WATCH_MS: u64 = 15 * 60_000;

fn idle_ms(tries: usize) -> Option<u64> {
    let idle = *IDLE_MS.get(tries)?;
    #[cfg(debug_assertions)]
    if std::env::var_os("ORCHESTRATOR_RT_SLEEP_GAP_MS").is_some() {
        return Some(idle / 20);
    }
    Some(idle)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Seen {
    pub(crate) pane_id: String,
    pub(crate) name: String,
    pub(crate) status: AgentStatus,
    /// It waits for a job or an answer, or reported that it is finished.
    pub(crate) rests: bool,
    pub(crate) master: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Prompt {
    pub(crate) pane_id: String,
    pub(crate) text: String,
}

#[derive(Debug)]
struct Cut {
    tries: usize,
    idle_since: Option<u64>,
    until: u64,
    slept_ms: u64,
}

#[derive(Default)]
pub(crate) struct AfterSleep {
    last_look: Option<u64>,
    working: Vec<String>,
    cut: HashMap<String, Cut>,
    /// What master was not told yet.
    continued: Vec<String>,
    slept_ms: u64,
}

impl AfterSleep {
    /// Someone was cut off and is not through with it, or was last seen at work, which
    /// would look like a sleep later.
    pub(crate) fn is_pending(&self) -> bool {
        !self.cut.is_empty() || !self.continued.is_empty() || !self.working.is_empty()
    }

    /// `now` is the clock on the wall, which goes on during a sleep.
    pub(crate) fn look(&mut self, seen: &[Seen], now: u64) -> Vec<Prompt> {
        let slept = self.last_look.map_or(0, |last| now.saturating_sub(last));
        self.last_look = Some(now);
        if slept >= gap_ms() {
            self.slept_ms = slept;
            for pane_id in self.working.drain(..) {
                self.cut.insert(
                    pane_id,
                    Cut {
                        tries: 0,
                        idle_since: None,
                        until: now + WATCH_MS,
                        slept_ms: slept,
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
            now < cut.until && seen.iter().any(|agent| agent.pane_id == *pane_id)
        });
        let mut prompts = Vec::new();
        for agent in seen {
            let Some(cut) = self.cut.get_mut(&agent.pane_id) else {
                continue;
            };
            if agent.rests || !matches!(agent.status, AgentStatus::Idle | AgentStatus::Done) {
                cut.idle_since = None;
                continue;
            }
            let since = *cut.idle_since.get_or_insert(now);
            let Some(idle) = idle_ms(cut.tries) else {
                continue;
            };
            if now.saturating_sub(since) >= idle {
                prompts.push(Prompt {
                    pane_id: agent.pane_id.clone(),
                    text: format!(
                        "[Orchestrator] The Mac slept for {} and your work was cut off. Go on \
                         where you were. If you were finished, report it with `orchestrator progress`.",
                        length(cut.slept_ms)
                    ),
                });
            }
        }
        if !self.continued.is_empty() {
            if let Some(master) = seen.iter().find(|agent| agent.master) {
                let rests = matches!(master.status, AgentStatus::Idle | AgentStatus::Done);
                if rests
                    && !prompts
                        .iter()
                        .any(|prompt| prompt.pane_id == master.pane_id)
                {
                    prompts.push(Prompt {
                        pane_id: master.pane_id.clone(),
                        text: format!(
                            "[Orchestrator] The Mac slept for {}. Cut off and continued: {}. Tell the \
                             person in a few words.",
                            length(self.slept_ms),
                            self.continued.join(", ")
                        ),
                    });
                }
            }
        }
        prompts
    }

    /// It was delivered, so it counts.
    pub(crate) fn did(&mut self, prompt: &Prompt, seen: &[Seen]) {
        let Some(agent) = seen.iter().find(|agent| agent.pane_id == prompt.pane_id) else {
            return;
        };
        if let Some(cut) = self.cut.get_mut(&prompt.pane_id) {
            if prompt.text.contains("your work was cut off") {
                cut.tries += 1;
                cut.idle_since = None;
                if !agent.master && !self.continued.contains(&agent.name) {
                    self.continued.push(agent.name.clone());
                }
                return;
            }
        }
        self.continued.clear();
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
