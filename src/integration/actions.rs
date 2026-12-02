use std::io;

use super::registry::{integration_target_label, integration_target_supported};
use super::targets::{install_claude, uninstall_claude};

pub(crate) fn install_target(
    target: crate::api::schema::IntegrationTarget,
) -> io::Result<Vec<String>> {
    let result = install_target_inner(target);
    let outcome = if result.is_ok() { "ok" } else { "error" };
    crate::logging::integration_action("install", integration_target_label(target), outcome);
    result
}

/// The targets other than Claude Code stay in the frozen client endpoint enum,
/// so a request for one is answered here instead of being rejected as unknown.
fn unsupported(target: crate::api::schema::IntegrationTarget) -> io::Error {
    io::Error::new(
        io::ErrorKind::Unsupported,
        format!(
            "{} integration is not supported. {} works with Claude Code only",
            integration_target_label(target),
            crate::fork_identity::PRODUCT_NAME
        ),
    )
}

fn install_target_inner(target: crate::api::schema::IntegrationTarget) -> io::Result<Vec<String>> {
    if !integration_target_supported(target) {
        return Err(unsupported(target));
    }
    let installed = install_claude()?;
    Ok(vec![
        format!(
            "installed claude integration hook to {}",
            installed.hook_path.display()
        ),
        format!(
            "ensured claude settings at {}",
            installed.settings_path.display()
        ),
    ])
}

pub(crate) fn uninstall_target(
    target: crate::api::schema::IntegrationTarget,
) -> io::Result<Vec<String>> {
    if !integration_target_supported(target) {
        crate::logging::integration_action(
            "uninstall",
            integration_target_label(target),
            "error",
        );
        return Err(unsupported(target));
    }
    let result = uninstall_claude()?;
    let mut messages = Vec::new();
    if result.removed_hook_file {
        messages.push(format!(
            "removed claude hook at {}",
            result.hook_path.display()
        ));
    } else {
        messages.push(format!(
            "no claude hook found at {}",
            result.hook_path.display()
        ));
    }
    if result.updated_settings {
        messages.push(format!(
            "removed Orchestrator claude hook entries from {}",
            result.settings_path.display()
        ));
    } else {
        messages.push(format!(
            "no Orchestrator claude hook entries found in {}",
            result.settings_path.display()
        ));
    }
    crate::logging::integration_action("uninstall", integration_target_label(target), "ok");
    Ok(messages)
}
