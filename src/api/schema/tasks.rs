use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, schemars::JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum AssignmentState {
    Open,
    Current,
    Blocked,
    Done,
    /// A state from a newer version.
    #[serde(other)]
    Unknown,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, schemars::JsonSchema)]
pub struct Assignment {
    pub text: String,
    pub state: AssignmentState,
}

/// How far an agent says it is. Never a guess.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, schemars::JsonSchema)]
pub struct AgentProgress {
    pub done: u32,
    pub total: u32,
    /// What it does now, in its words.
    pub now: String,
    pub at_ms: u64,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub assignments: Vec<Assignment>,
}

/// An agent says how far it is. It is the agent in whose pane the caller runs, so
/// no agent speaks for another.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, schemars::JsonSchema)]
pub struct AgentProgressParams {
    pub done: u32,
    pub total: u32,
    #[serde(default)]
    pub now: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub assignments: Vec<Assignment>,
    /// The process that asks, as the kernel names it. Never from the wire.
    #[serde(skip)]
    pub caller_pid: Option<crate::peer::Peer>,
}

/// An agent asks the app for its window on a directory, or to close it. Without
/// `agent` it is the agent in whose pane the caller runs. The orchestrator, the person
/// and an agent's parent may name another.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize, schemars::JsonSchema)]
pub struct AgentIdeParams {
    /// The directory to show. Without it, where the agent stands.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub dir: Option<String>,
    /// Close the window instead.
    #[serde(default)]
    pub close: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub agent: Option<String>,
    /// The process that asks, as the kernel names it. Never from the wire.
    #[serde(skip)]
    pub caller_pid: Option<crate::peer::Peer>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, schemars::JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum Role {
    Orchestrator,
    Agent,
    /// In no pane of this runtime.
    Outside,
}

/// What the caller is in this runtime, by the pane it runs in. The app asks with the
/// `pid` that the kernel gave it for a caller of its own.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize, schemars::JsonSchema)]
pub struct AgentRoleParams {
    /// It is being given the rules for it.
    #[serde(default, skip_serializing_if = "super::is_false")]
    pub rules: bool,
    /// Another process than the caller. It only answers, rules are never given this way.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pid: Option<u32>,
    #[serde(skip)]
    pub caller_pid: Option<crate::peer::Peer>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, schemars::JsonSchema)]
pub struct TaskNote {
    pub at_ms: u64,
    pub text: String,
}

/// A wait for a job that runs by itself.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, schemars::JsonSchema)]
pub struct TaskWait {
    pub until_ms: u64,
    /// When it was declared.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub since_ms: Option<u64>,
    pub what: String,
}

/// What an agent was asked to do, and where it stands. One without a goal was
/// never opened: its agent only said how far it is.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, schemars::JsonSchema)]
pub struct TaskInfo {
    /// The agent's name, or its pane while it has none.
    pub agent: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub goal: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub done_when: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub brief: Option<String>,
    /// The agent that opened it. None is the orchestrator.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub parent: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pane_id: Option<String>,
    pub opened_ms: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub progress: Option<AgentProgress>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub notes: Vec<TaskNote>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub wait: Option<TaskWait>,
    /// What the agent needs from the orchestrator.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub question: Option<String>,
    /// What the orchestrator asked the user.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub waiting_for_user: Option<String>,
    /// How often it was woken since its number last moved.
    #[serde(default, skip_serializing_if = "is_zero")]
    pub wakes: u32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_wake_ms: Option<u64>,
    #[serde(default, skip_serializing_if = "super::is_false")]
    pub notified: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub closed_ms: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub result: Option<String>,
}

fn is_zero(value: &u32) -> bool {
    *value == 0
}

impl TaskInfo {
    pub(crate) fn reported(agent: &str, now: u64) -> Self {
        Self {
            agent: agent.to_owned(),
            goal: String::new(),
            done_when: None,
            brief: None,
            parent: None,
            pane_id: None,
            opened_ms: now,
            progress: None,
            notes: Vec::new(),
            wait: None,
            question: None,
            waiting_for_user: None,
            wakes: 0,
            last_wake_ms: None,
            notified: false,
            closed_ms: None,
            result: None,
        }
    }

    /// Its agent only said how far it is, no one opened a task.
    pub(crate) fn reported_only(&self) -> bool {
        self.goal.is_empty()
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, schemars::JsonSchema)]
pub struct TaskOpenParams {
    pub agent: String,
    pub goal: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub done_when: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub brief: Option<String>,
    /// Without it, the agent that asks.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub parent: Option<String>,
    /// The app opens the agent's window at once, on this directory (`.` for where the
    /// agent stands). Without it the window opens with the agent's first write.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ide: Option<String>,
    #[serde(skip)]
    pub caller_pid: Option<crate::peer::Peer>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, schemars::JsonSchema)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum TaskChange {
    Note { text: String },
    Wait { minutes: u32, what: String },
    Ask { question: String },
    WaitUser { question: String },
    Resume,
}

/// An agent changes its own task, its parent and the orchestrator any of theirs.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, schemars::JsonSchema)]
pub struct TaskUpdateParams {
    pub agent: String,
    pub change: TaskChange,
    #[serde(skip)]
    pub caller_pid: Option<crate::peer::Peer>,
}

/// Closes the agent's pane too when it is finished, and refuses when it is not.
/// `drop` only files the task away.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, schemars::JsonSchema)]
pub struct TaskCloseParams {
    pub agent: String,
    pub result: String,
    #[serde(default, skip_serializing_if = "super::is_false")]
    pub drop: bool,
    #[serde(skip)]
    pub caller_pid: Option<crate::peer::Peer>,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_state_of_a_newer_version_is_read() {
        let state: AssignmentState = serde_json::from_str("\"paused\"").unwrap();
        assert_eq!(state, AssignmentState::Unknown);
    }

    #[test]
    fn the_caller_is_never_from_the_wire() {
        let params: AgentProgressParams =
            serde_json::from_str(r#"{"done":1,"total":2,"caller_pid":7}"#).unwrap();
        assert_eq!(params.caller_pid, None);
    }
}
