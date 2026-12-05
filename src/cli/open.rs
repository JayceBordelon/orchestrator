//! `open [<dir>]`: the folder becomes a project of the runtime. Internal: the app
//! shows no window on a folder that is opened by hand, its windows are the agents'
//! (`ide open`). The runtime is started if none serves, and nothing is ended.

use std::path::{Path, PathBuf};

use clap::{Arg, ArgAction, Command};

use crate::fork_identity::{COMMAND_NAME, PRODUCT_NAME};

pub(super) fn command() -> Command {
    Command::new("open")
        .hide(true)
        .about("Open a folder as a project of the runtime, with an orchestrator of its own")
        .arg(
            Arg::new("dir")
                .value_name("DIR")
                .help("The folder. The current one when left out"),
        )
        .arg(
            Arg::new("json")
                .long("json")
                .action(ArgAction::SetTrue)
                .help("Print the runtime's answer as JSON"),
        )
        .arg(
            Arg::new("no-app")
                .long("no-app")
                .action(ArgAction::SetTrue)
                .hide(true)
                .help("Taken and ignored: no window is shown either way"),
        )
}

pub(super) fn run_open_command(args: &[String]) -> std::io::Result<i32> {
    let found = command()
        .bin_name(format!("{COMMAND_NAME} open"))
        .no_binary_name(true)
        .try_get_matches_from(args);
    let found = match found {
        Ok(found) => found,
        Err(error) => return super::print_clap_error(&error),
    };
    let cwd = std::env::current_dir().ok();
    let root = match folder(
        found.get_one::<String>("dir").map(String::as_str),
        cwd.as_deref(),
    ) {
        Ok(root) => root,
        Err(why) => {
            eprintln!("{PRODUCT_NAME}: {why}");
            return Ok(2);
        }
    };
    let started = crate::launcher::start_quietly()?;
    if started != 0 {
        return Ok(started);
    }
    let api = crate::session::active_api_socket_path();
    let opened = match crate::runtime_teardown::request(
        &api,
        "project.open",
        serde_json::json!({ "path": root }),
    ) {
        Ok(opened) => opened,
        Err(err) => {
            eprintln!(
                "{PRODUCT_NAME}: the runtime did not open {}: {err}",
                root.display()
            );
            return Ok(1);
        }
    };
    if found.get_flag("json") {
        println!("{opened}");
    } else {
        let what = match opened["created"].as_bool() {
            Some(true) => "opened",
            _ => "already open",
        };
        println!("{what} in the runtime: {}", root.display());
        println!("The app shows no window for it: its windows are the agents', see `{COMMAND_NAME} ide open`.");
    }
    Ok(0)
}

/// The folder to open: the one named, or the current one. Canonical, so the same
/// folder is the same project however it is spelled.
fn folder(named: Option<&str>, cwd: Option<&Path>) -> Result<PathBuf, String> {
    let path = match (named, cwd) {
        (Some(""), _) => return Err("a folder has a name".to_string()),
        (Some(named), Some(cwd)) => cwd.join(named),
        (Some(named), None) => PathBuf::from(named),
        (None, Some(cwd)) => cwd.to_path_buf(),
        (None, None) => return Err("the current folder is gone, name one".to_string()),
    };
    let shown = named.map_or_else(|| path.display().to_string(), str::to_string);
    let root = std::fs::canonicalize(&path).map_err(|_| format!("{shown} is not there"))?;
    if !root.is_dir() {
        let parent = root.parent().unwrap_or(&root).display().to_string();
        return Err(format!(
            "{shown} is a file. Open the folder it is in: {COMMAND_NAME} open {parent}"
        ));
    }
    Ok(root)
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;

    fn dir(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("orch-open-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::canonicalize(dir).unwrap()
    }

    #[test]
    fn no_path_is_the_current_folder() {
        let dir = dir("cwd");
        assert_eq!(
            folder(None, Some(&dir)),
            Ok(dir.clone()),
            "open without a path: expected the current folder"
        );
        assert_eq!(
            folder(None, None),
            Err("the current folder is gone, name one".to_string())
        );
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn a_path_is_taken_from_the_current_folder_and_made_canonical() {
        let dir = dir("path");
        std::fs::create_dir_all(dir.join("app/src")).unwrap();
        std::os::unix::fs::symlink(dir.join("app"), dir.join("link")).unwrap();
        for (named, expected) in [
            ("app", dir.join("app")),
            ("app/src/..", dir.join("app")),
            ("./app/", dir.join("app")),
            ("link", dir.join("app")),
            (dir.join("app").to_str().unwrap(), dir.join("app")),
        ] {
            let got = folder(Some(named), Some(&dir));
            assert_eq!(
                got,
                Ok(expected.clone()),
                "open {named:?} in {}: expected {}, got {got:?}",
                dir.display(),
                expected.display()
            );
        }
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn a_file_names_its_folder_and_a_missing_folder_is_said() {
        let dir = dir("file");
        std::fs::write(dir.join("notes.txt"), "x").unwrap();
        let file = folder(Some("notes.txt"), Some(&dir)).unwrap_err();
        assert_eq!(
            file,
            format!(
                "notes.txt is a file. Open the folder it is in: orchestrator open {}",
                dir.display()
            ),
            "open on a file"
        );
        assert_eq!(
            folder(Some("missing"), Some(&dir)).unwrap_err(),
            "missing is not there",
            "open on a folder that is not there"
        );
        assert_eq!(
            folder(Some(""), Some(&dir)).unwrap_err(),
            "a folder has a name"
        );
        std::fs::remove_dir_all(dir).unwrap();
    }
}
