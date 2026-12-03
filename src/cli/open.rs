//! `open [<dir>]`: the folder becomes a project of the runtime, and the app shows
//! a window for it. The runtime is started if none serves, and nothing is ended.

use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use clap::{Arg, ArgAction, Command};

use crate::fork_identity::{COMMAND_NAME, PRODUCT_NAME};

/// As long as the app may take from its start to its socket.
const APP_WAIT: Duration = Duration::from_secs(10);
const APP_ASK_EVERY: Duration = Duration::from_millis(200);

pub(super) fn command() -> Command {
    Command::new("open")
        .about("Open a folder as a project, with an orchestrator of its own")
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
                .help("Open the project in the runtime only, show no window"),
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
    let shown = if found.get_flag("no-app") || !shows_windows() {
        Ok(false)
    } else {
        show(&super::ui::app_socket(&api), &root)
    };
    if found.get_flag("json") {
        println!("{opened}");
    } else {
        let what = match opened["created"].as_bool() {
            Some(true) => "opened",
            _ => "already open",
        };
        println!("{what}: {}", root.display());
    }
    match shown {
        Ok(_) => Ok(0),
        Err(why) => {
            eprintln!("{PRODUCT_NAME}: the project is open in the runtime, but {why}");
            Ok(1)
        }
    }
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

/// The app runs on macOS only. A test of a debug build never opens the person's app.
fn shows_windows() -> bool {
    cfg!(target_os = "macos")
        && !(cfg!(debug_assertions) && std::env::var_os("ORCHESTRATOR_RT_TEST_OWNER").is_some())
}

/// Asks the app for a window. An app that does not run is opened and asked again.
/// `Ok(true)` when the app answered that it shows the project.
fn show(socket: &Path, root: &Path) -> Result<bool, String> {
    let request = serde_json::json!({
        "id": "cli:open",
        "method": "project.open",
        "params": { "path": root },
    });
    let answer = match super::ui::ask(socket, &request) {
        Ok(answer) => answer,
        Err(_) => {
            open_app()?;
            ask_until(socket, &request, Instant::now() + APP_WAIT)?
        }
    };
    match answer.get("error") {
        None => Ok(true),
        Some(error) => Err(format!(
            "the app did not show it: {}",
            error["message"].as_str().unwrap_or("no reason given")
        )),
    }
}

fn ask_until(
    socket: &Path,
    request: &serde_json::Value,
    deadline: Instant,
) -> Result<serde_json::Value, String> {
    loop {
        match super::ui::ask(socket, request) {
            Ok(answer) => return Ok(answer),
            Err(why) if Instant::now() >= deadline => {
                return Err(format!(
                    "the app did not come up within {} seconds ({why})",
                    APP_WAIT.as_secs()
                ))
            }
            Err(_) => std::thread::sleep(APP_ASK_EVERY),
        }
    }
}

#[cfg(target_os = "macos")]
fn open_app() -> Result<(), String> {
    let opened = std::process::Command::new("/usr/bin/open")
        .args(["-b", crate::fork_identity::APP_BUNDLE_ID])
        .status();
    match opened {
        Ok(status) if status.success() => Ok(()),
        _ => Err(
            "the app could not be opened. Install it with desktop/scripts/install-desktop"
                .to_string(),
        ),
    }
}

#[cfg(not(target_os = "macos"))]
fn open_app() -> Result<(), String> {
    Err("the app runs on macOS only".to_string())
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use std::io::{BufRead as _, BufReader, Write as _};
    use std::os::unix::fs::PermissionsExt as _;
    use std::os::unix::net::UnixListener;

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

    /// An app that answers one request with `answer`, and gives back what it read.
    fn app(path: &Path, answer: &'static str) -> std::thread::JoinHandle<String> {
        let listener = UnixListener::bind(path).unwrap();
        std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600)).unwrap();
        std::thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            let mut line = String::new();
            BufReader::new(stream.try_clone().unwrap())
                .read_line(&mut line)
                .unwrap();
            stream.write_all(answer.as_bytes()).unwrap();
            line
        })
    }

    #[test]
    fn the_app_is_asked_for_the_folder_and_its_refusal_is_said() {
        let dir = dir("show");
        let socket = dir.join("a.sock");
        let listening = app(
            &socket,
            "{\"id\":\"cli:open\",\"result\":{\"type\":\"project_opened\"}}\n",
        );
        assert_eq!(show(&socket, Path::new("/projects/alpha")), Ok(true));
        let asked: serde_json::Value = serde_json::from_str(&listening.join().unwrap()).unwrap();
        assert_eq!(
            asked,
            serde_json::json!({
                "id": "cli:open",
                "method": "project.open",
                "params": { "path": "/projects/alpha" },
            }),
            "what the app is asked"
        );
        std::fs::remove_file(&socket).unwrap();
        let listening = app(
            &socket,
            "{\"id\":\"cli:open\",\"error\":{\"code\":\"not_a_folder\",\"message\":\"It is no folder.\"}}\n",
        );
        assert_eq!(
            show(&socket, Path::new("/projects/alpha")),
            Err("the app did not show it: It is no folder.".to_string())
        );
        listening.join().unwrap();
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn an_app_that_never_comes_up_is_said_after_the_deadline() {
        let dir = dir("late");
        let socket = dir.join("a.sock");
        let began = Instant::now();
        let got = ask_until(
            &socket,
            &serde_json::json!({}),
            began + Duration::from_millis(300),
        );
        let why = got.unwrap_err();
        assert!(
            why.contains("did not come up") && why.contains("not running"),
            "expected the deadline and the reason, got {why:?}"
        );
        assert!(
            began.elapsed() >= Duration::from_millis(300),
            "it must ask until the deadline, gave up after {:?}",
            began.elapsed()
        );
        std::fs::remove_dir_all(dir).unwrap();
    }
}
