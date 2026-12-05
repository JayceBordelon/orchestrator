use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, schemars::JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum OrchestrationKind {
    Spawned,
    Started,
    Prompted,
    Working,
    Asked,
    Answered,
    /// One pane read the screen of another. Kept in memory only.
    Read,
    Finished,
    Closed,
    /// A client other than our app came to a terminal, or took it over. Since 0.9.6.
    Attached,
    /// The agent did not go on after all wakes. The person is told of each once, so a
    /// client that is an app shows it. Since 0.9.6.
    Stands,
    /// The agent said how far it is. Since 0.9.6.
    Progress,
    /// Something about staying awake was set, held or released. Since 0.9.6.
    Awake,
    /// Something of the server itself that the person should know. Since 0.9.6.
    Server,
    /// An agent edited a file with Edit, Write, MultiEdit or NotebookEdit. `text` is the
    /// absolute path and `at_ms` the time the server took the report. Kept in memory
    /// only. Since 0.9.6.
    Edited,
    /// An agent asks for its window in the app, or to close it. `text` is the directory
    /// the window shows, as the agent named it (a path, or `.` for where it stands),
    /// and is left out to close the window. Kept in memory only. Since 0.9.6.
    Ide,
    /// A kind from a newer version.
    #[serde(other)]
    Other,
}

/// Where an answer to an agent's question came from.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, schemars::JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum AnswerSource {
    /// Passed on by the orchestrator.
    Orchestrator,
    /// Typed by the person at a client that shows the agent's terminal.
    Terminal,
    /// The app's Stop.
    AppStop,
    /// Typed at a client that nothing says a person started.
    Unknown,
    /// From a newer version.
    #[serde(other)]
    Other,
}

/// One step in the history of a session's agents.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, schemars::JsonSchema)]
pub struct OrchestrationEntry {
    /// Grows, and is never given twice, also not after a restart.
    pub seq: u64,
    pub at_ms: u64,
    pub kind: OrchestrationKind,
    pub pane_id: String,
    /// The pane the new pane was split from. Only on `spawned`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub parent_pane_id: Option<String>,
    /// Where it came from. On `answered` and `attached`, since 0.9.6.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub source: Option<AnswerSource>,
    /// The process of that source and what it descends from, or both ends of a
    /// connection that are not in one pane. Since 0.9.6.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub by: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
    /// The pane this came from, when the sender said so. Since 0.9.6.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub from_pane_id: Option<String>,
    /// The prompt, or the kind of agent that was started.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text: Option<String>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize, schemars::JsonSchema)]
pub struct OrchestrationHistoryParams {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub after_seq: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub limit: Option<u32>,
}
