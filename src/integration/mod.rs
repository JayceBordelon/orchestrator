mod actions;
mod claude_settings;
mod command;
mod config_edit;
mod config_file;
mod env;
mod file_ops;
mod registry;
mod targets;
mod types;

pub(crate) use actions::{install_target, uninstall_target};
#[cfg(test)]
pub(crate) use env::integration_env_lock;
pub(crate) use env::{
    apply_pane_base_env, ORCHESTRATOR_RT_PANE_ID_ENV_VAR, ORCHESTRATOR_RT_TAB_ID_ENV_VAR,
    ORCHESTRATOR_RT_WORKSPACE_ID_ENV_VAR,
};
pub(crate) use registry::{
    installed_integration_statuses, integration_recommendations, integration_target_label,
    print_outdated_update_notice,
};
pub(crate) use types::{IntegrationRecommendation, IntegrationStatus, IntegrationStatusKind};


const CLAUDE_HOOK_INSTALL_NAME: &str = if cfg!(windows) {
    "orchestrator-agent-state.ps1"
} else {
    "orchestrator-agent-state.sh"
};
const CLAUDE_HOOK_ASSET: &str = if cfg!(windows) {
    include_str!("assets/claude/orchestrator-agent-state.ps1")
} else {
    include_str!("assets/claude/orchestrator-agent-state.sh")
};
const CLAUDE_INTEGRATION_VERSION: u32 = 13;


#[cfg(test)]
mod rename_tests;
#[cfg(test)]
mod test_support;
#[cfg(test)]
mod tests;
