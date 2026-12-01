use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, schemars::JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum AwakeMode {
    Off,
    WhileWorking,
    Always,
    /// Until `until_ms`, then while agents work.
    Until,
}

/// What is left out stays as it is.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize, schemars::JsonSchema)]
pub struct AwakeSetParams {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mode: Option<AwakeMode>,
    /// In milliseconds since 1970, at most seven days from now. Only with `until`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub until_ms: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub display: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub lid: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub lid_on_battery: Option<bool>,
    /// The process that asks, as the kernel names it. Never from the wire.
    #[serde(skip)]
    pub caller_pid: Option<crate::peer::Peer>,
}

/// What is set, and what is really held now.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, schemars::JsonSchema)]
pub struct AwakeInfo {
    pub mode: AwakeMode,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub until_ms: Option<u64>,
    pub display: bool,
    pub lid: bool,
    pub lid_on_battery: bool,
    pub awake_now: bool,
    pub display_now: bool,
    pub lid_now: bool,
    /// Who works or waits for its own job.
    #[serde(default)]
    pub holders: Vec<String>,
    /// Why what is chosen is not held: low_battery, on_battery, hot, no_work, not_yet.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub awake_why: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub lid_why: Option<String>,
    /// The lid may still be held though it should not be.
    #[serde(default)]
    pub lid_not_released: bool,
    /// Whether this runtime can hold a closed lid at all.
    pub lid_available: bool,
}
