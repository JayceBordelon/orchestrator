//! Every integration from before the rename: told as outdated, installed over,
//! and removed without a trace.

use std::collections::BTreeMap;
use std::fs;
use std::path::{Path, PathBuf};

use super::env::integration_env_lock;
use super::targets::*;
use super::tests::unique_base;

type Act = fn() -> std::io::Result<()>;

/// Name, the folders its agent makes, installing and removing.
fn all() -> Vec<(&'static str, &'static [&'static str], Act, Act)> {
    macro_rules! act {
        ($function:ident) => {
            || $function().map(|_| ())
        };
    }
    vec![
        (
            "pi",
            &[".pi/agent/extensions"],
            act!(install_pi),
            act!(uninstall_pi),
        ),
        (
            "omp",
            &[".omp/agent/extensions"],
            act!(install_omp),
            act!(uninstall_omp),
        ),
        (
            "claude",
            &[".claude"],
            act!(install_claude),
            act!(uninstall_claude),
        ),
        (
            "codex",
            &[".codex"],
            act!(install_codex),
            act!(uninstall_codex),
        ),
        (
            "kimi",
            &[".kimi-code"],
            act!(install_kimi),
            act!(uninstall_kimi),
        ),
        (
            "copilot",
            &[".copilot"],
            act!(install_copilot),
            act!(uninstall_copilot),
        ),
        (
            "devin",
            &[".config/devin"],
            act!(install_devin),
            act!(uninstall_devin),
        ),
        (
            "droid",
            &[".factory"],
            act!(install_droid),
            act!(uninstall_droid),
        ),
        (
            "opencode",
            &[".config/opencode"],
            act!(install_opencode),
            act!(uninstall_opencode),
        ),
        (
            "kilo",
            &[".config/kilo"],
            act!(install_kilo),
            act!(uninstall_kilo),
        ),
        (
            "hermes",
            &[".hermes"],
            act!(install_hermes),
            act!(uninstall_hermes),
        ),
        (
            "qodercli",
            &[".qoder"],
            act!(install_qodercli),
            act!(uninstall_qodercli),
        ),
        ("qwen", &[".qwen"], act!(install_qwen), act!(uninstall_qwen)),
        (
            "cursor",
            &[".cursor"],
            act!(install_cursor),
            act!(uninstall_cursor),
        ),
        (
            "mastracode",
            &[".mastracode"],
            act!(install_mastracode),
            act!(uninstall_mastracode),
        ),
        (
            "antigravity",
            &[".gemini/config"],
            act!(install_antigravity_cli),
            act!(uninstall_antigravity_cli),
        ),
        ("grok", &[".grok"], act!(install_grok), act!(uninstall_grok)),
        (
            "letta",
            &[".letta"],
            act!(install_letta),
            act!(uninstall_letta),
        ),
    ]
}

/// Every file under `root` by its path.
fn files(root: &Path) -> BTreeMap<PathBuf, String> {
    let mut found = BTreeMap::new();
    let mut open = vec![root.to_path_buf()];
    while let Some(folder) = open.pop() {
        for entry in fs::read_dir(&folder).unwrap().flatten() {
            let path = entry.path();
            if path.is_dir() {
                open.push(path);
            } else {
                let text = fs::read_to_string(&path).unwrap_or_default();
                found.insert(path.strip_prefix(root).unwrap().to_path_buf(), text);
            }
        }
    }
    found
}

/// The same home as a build of before would have left it.
fn as_before(now: &BTreeMap<PathBuf, String>, root: &Path) {
    let old = |text: &str| {
        text.replace("orchestrator-", "build-")
            .replace("orchestrator.json", "build.json")
            .replace(">>> orchestrator kimi", ">>> build kimi")
            .replace("<<< orchestrator kimi", "<<< build kimi")
            .replace("\"orchestrator\":", "\"build\":")
            .replace("orchestrator:", "build:")
            .replace("ORCHESTRATOR_RT_INTEGRATION", "BUILD_RT_INTEGRATION")
    };
    let _ = fs::remove_dir_all(root);
    for (path, text) in now {
        let path = root.join(old(&path.display().to_string()));
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::write(path, old(text)).unwrap();
    }
}

fn mentions_before(text: &str) -> bool {
    [
        "build-agent",
        "build-tui",
        "build-opencode",
        "build kimi",
        "\"build\":",
    ]
    .iter()
    .any(|name| text.contains(name))
}

#[cfg(unix)]
#[test]
fn every_integration_of_before_is_replaced_and_removed() {
    let _lock = integration_env_lock();
    let previous = std::env::var_os("HOME");
    for (name, folders, install, uninstall) in all() {
        let base = unique_base();
        let home = base.join("home");
        for folder in folders {
            fs::create_dir_all(home.join(folder)).unwrap();
        }
        std::env::set_var("HOME", &home);
        install().unwrap_or_else(|err| panic!("{name}: {err}"));
        let fresh = files(&home);
        assert!(!fresh.is_empty(), "{name}");
        as_before(&fresh, &home);
        let before = files(&home);
        assert!(
            before
                .keys()
                .any(|path| path.display().to_string().contains("build")),
            "{name} left nothing with the old name: {:?}",
            before.keys()
        );
        for folder in folders {
            fs::create_dir_all(home.join(folder)).unwrap();
        }

        install().unwrap_or_else(|err| panic!("{name}: {err}"));
        let after = files(&home);
        for (path, text) in &fresh {
            let backup = path.display().to_string().contains("backup");
            assert!(
                backup || after.get(path) == Some(text),
                "{name}: {path:?}\n{:?}",
                after.get(path)
            );
        }
        for (path, text) in &after {
            // A hook a running agent may still call stays as it was.
            let stays = path.display().to_string().contains("build-agent")
                && before.get(path) == Some(text);
            let backup = path.display().to_string().contains("backup");
            assert!(
                stays || backup || !mentions_before(text),
                "{name}: {path:?}\n{text}"
            );
            if stays
                && path
                    .extension()
                    .is_some_and(|kind| kind == "ts" || kind == "js")
            {
                panic!("{name}: {path:?} would load beside the new one");
            }
        }

        uninstall().unwrap_or_else(|err| panic!("{name}: {err}"));
        for (path, text) in files(&home) {
            let shown = path.display().to_string();
            let backup = shown.contains("backup");
            assert!(
                backup
                    || (!text.contains("_RT_INTEGRATION_ID=")
                        && !mentions_before(&text)
                        && !text.contains("orchestrator-")),
                "{name} left {shown}\n{text}"
            );
        }
        let _ = fs::remove_dir_all(base);
    }
    match previous {
        Some(home) => std::env::set_var("HOME", home),
        None => std::env::remove_var("HOME"),
    }
}

#[cfg(unix)]
#[test]
fn a_file_that_only_has_the_old_name_stays() {
    let base = unique_base();
    fs::create_dir_all(&base).unwrap();
    let theirs = base.join("build-agent-state.ts");
    fs::write(&theirs, "export default 1").unwrap();
    let ours = base.join("orchestrator-agent-state.ts");
    assert!(!crate::old_name::remove_old_integration(&ours).unwrap());
    assert!(theirs.exists());
    let _ = fs::remove_dir_all(base);
}
