//! The product's previous name, for programs from before the rename.
//!
//! Remove after the first month: nothing here is for anything but the time in
//! which a runtime, a hook, a script or a shell from before may still be in use.

use portable_pty::CommandBuilder;

/// Prefix of the runtime variables now and before.
const ENV_PREFIX: &str = "ORCHESTRATOR_RT";
const OLD_ENV_PREFIX: &str = "BUILD_RT";

/// The old name of a runtime variable. `None` when it is not one.
pub(crate) fn old_env_name(name: &str) -> Option<String> {
    let rest = name.strip_prefix(ENV_PREFIX)?;
    (rest.is_empty() || rest.starts_with('_')).then(|| format!("{OLD_ENV_PREFIX}{rest}"))
}

fn new_env_name(old: &str) -> Option<String> {
    let rest = old.strip_prefix(OLD_ENV_PREFIX)?;
    (rest.is_empty() || rest.starts_with('_')).then(|| format!("{ENV_PREFIX}{rest}"))
}

/// Takes the variables of an old pane or script under their new names. The old
/// ones go, so what a child must not see stays removed under either name. Must
/// run at the start of `main`, before any thread spawns.
pub(crate) fn adopt_env() {
    let old: Vec<_> = std::env::vars_os()
        .filter_map(|(name, value)| {
            let name = name.into_string().ok()?;
            Some((new_env_name(&name)?, name, value))
        })
        .collect();
    for (new, old, value) in old {
        // A pane of a current runtime sets both. The new one is its own.
        if std::env::var_os(&new).is_none() {
            std::env::set_var(&new, value);
        }
        std::env::remove_var(old);
    }
}

/// Gives the program of a pane the variables under both names, so hooks and
/// agents from before the rename still find their runtime.
pub(crate) fn mirror_pane_env(command: &mut CommandBuilder) {
    let both: Vec<_> = command
        .iter_extra_env_as_str()
        .filter_map(|(name, value)| Some((old_env_name(name)?, value.to_owned())))
        .collect();
    for (name, value) in both {
        command.env(name, value);
    }
}

/// The same for the variables of a plugin or a custom command.
pub(crate) fn mirror_env_pairs(pairs: &mut Vec<(String, String)>) {
    let both: Vec<_> = pairs
        .iter()
        .filter_map(|(name, value)| Some((old_env_name(name)?, value.clone())))
        .collect();
    pairs.extend(both);
}

/// Whether a line of an installed hook is the marker `name`, under either name.
pub(crate) fn marker_value<'a>(line: &'a str, name: &str) -> Option<&'a str> {
    [ENV_PREFIX, OLD_ENV_PREFIX]
        .iter()
        .find_map(|prefix| line.strip_prefix(&format!("{prefix}_{name}=")))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_pair_up_and_other_names_do_not() {
        assert_eq!(
            old_env_name("ORCHESTRATOR_RT_PANE_ID").as_deref(),
            Some("BUILD_RT_PANE_ID")
        );
        assert_eq!(
            new_env_name("BUILD_RT_ENV").as_deref(),
            Some("ORCHESTRATOR_RT_ENV")
        );
        // Names that build tools own.
        for other in ["BUILD_ID", "BUILD_RTX", "BUILD", "PATH", "CARGO_BUILD_RT"] {
            assert_eq!(new_env_name(other), None, "{other}");
        }
    }

    #[test]
    fn a_pane_gets_both_names() {
        let mut command = CommandBuilder::new("sh");
        command.env("ORCHESTRATOR_RT_PANE_ID", "w1:p2");
        command.env("OTHER", "x");
        mirror_pane_env(&mut command);
        assert_eq!(command.get_env("BUILD_RT_PANE_ID").unwrap(), "w1:p2");
        assert_eq!(command.get_env("ORCHESTRATOR_RT_PANE_ID").unwrap(), "w1:p2");
    }

    #[test]
    fn plugin_pairs_get_both_names() {
        let mut pairs = vec![("ORCHESTRATOR_RT_TAB_ID".to_owned(), "t".to_owned())];
        mirror_env_pairs(&mut pairs);
        assert_eq!(pairs[1], ("BUILD_RT_TAB_ID".to_owned(), "t".to_owned()));
    }

    #[test]
    fn a_marker_is_read_under_either_name() {
        for line in [
            "ORCHESTRATOR_RT_INTEGRATION_VERSION=4",
            "BUILD_RT_INTEGRATION_VERSION=4",
        ] {
            assert_eq!(marker_value(line, "INTEGRATION_VERSION"), Some("4"));
        }
        assert_eq!(marker_value("INTEGRATION_VERSION=4", "INTEGRATION_VERSION"), None);
    }
}
