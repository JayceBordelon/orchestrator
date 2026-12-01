//! Product identity, kept in one module.

#[cfg(unix)]
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};

/// The name a person reads.
pub(crate) const PRODUCT_NAME: &str = "Orchestrator";

/// The command.
pub(crate) const COMMAND_NAME: &str = "orchestrator";

/// Config and state directory name.
pub(crate) const APP_DIR_NAME: &str = "orchestrator";

/// Config and state directory name before the product was renamed.
pub(crate) const LEGACY_APP_DIR_NAME: &str = "vcer";

/// The old product's counterpart of `config_dir`, unless they are the same.
#[cfg(unix)]
pub(crate) fn legacy_config_dir(config_dir: &Path) -> Option<PathBuf> {
    let name = if cfg!(debug_assertions) {
        format!("{LEGACY_APP_DIR_NAME}-dev")
    } else {
        LEGACY_APP_DIR_NAME.to_string()
    };
    let legacy = config_dir.with_file_name(name);
    (legacy != config_dir).then_some(legacy)
}

/// Orchestrator has no release channel yet. The release URLs in the updater use the
/// reserved `.invalid` domain so they can never reach another party.
pub(crate) const DISTRIBUTION_ENABLED: bool = false;

pub(crate) const UPDATES_DISABLED_MESSAGE: &str =
    "Orchestrator does not self-update yet: pull the repository and rebuild it from source";

pub(crate) const REMOTE_INSTALL_DISABLED_MESSAGE: &str =
    "Orchestrator cannot install itself on remote hosts yet";

/// Runtime variables that panes of the previous product, and of the herdr
/// project it came from, hand to every process they start.
const LEGACY_RUNTIME_ENV_VARS: &[&str] = &[
    LEGACY_ENV_VAR,
    "HERDR_SOCKET_PATH",
    "HERDR_CLIENT_SOCKET_PATH",
    "HERDR_PANE_ID",
    "HERDR_TAB_ID",
    "HERDR_WORKSPACE_ID",
    "HERDR_BIN_PATH",
    "HERDR_SESSION",
];

/// Marks panes of a runtime from before the rename, which may still be up.
const LEGACY_ENV_VAR: &str = "HERDR_ENV";

static STARTED_INSIDE_LEGACY_RUNTIME: AtomicBool = AtomicBool::new(false);

/// Drops the runtime variables of an older product's pane, so hooks inside
/// Orchestrator's own panes cannot report to that server. Must run at the start of
/// `main`, before any thread spawns.
pub(crate) fn detach_from_legacy_runtime_env() {
    if std::env::var_os(LEGACY_ENV_VAR).is_some_and(|value| value == "1") {
        STARTED_INSIDE_LEGACY_RUNTIME.store(true, Ordering::Relaxed);
    }
    for name in LEGACY_RUNTIME_ENV_VARS {
        std::env::remove_var(name);
    }
}

/// Whether this process was started from a pane of an older product. Recorded
/// before the variables are dropped, for guards that must not kill their host.
#[cfg_attr(not(unix), allow(dead_code))]
pub(crate) fn started_inside_legacy_runtime() -> bool {
    STARTED_INSIDE_LEGACY_RUNTIME.load(Ordering::Relaxed)
}
