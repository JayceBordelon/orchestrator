//! `ui show`, which asks the running app to open a page. The app listens on a
//! socket of its own beside the runtime's, so the runtime is not needed for it.

use std::io::{BufRead as _, BufReader, Read as _, Write as _};
use std::path::{Path, PathBuf};
use std::time::Duration;

use clap::{Arg, Command};
use interprocess::local_socket::traits::Stream as _;

use crate::fork_identity::PRODUCT_NAME;

const TIMEOUT: Duration = Duration::from_secs(2);
const MAX_ANSWER_BYTES: u64 = 64 * 1024;
const MAX_WORD_BYTES: usize = 256;

pub(super) fn command() -> Command {
    Command::new("ui").about("Ask the app").subcommand(
        Command::new("show")
            .about("Open a page in the app, nothing is changed")
            .arg(
                Arg::new("view")
                    .value_name("VIEW")
                    .required(true)
                    .value_parser(["settings"]),
            )
            .arg(Arg::new("page").value_name("PAGE"))
            .arg(Arg::new("name").value_name("NAME")),
    )
}

pub(super) fn run_ui_command(args: &[String]) -> std::io::Result<i32> {
    let found = command()
        .bin_name(format!("{} ui", crate::fork_identity::COMMAND_NAME))
        .no_binary_name(true)
        .subcommand_required(true)
        .try_get_matches_from(args);
    let found = match found {
        Ok(found) => found,
        Err(error) => return super::print_clap_error(&error),
    };
    let Some((_, found)) = found.subcommand() else {
        return Ok(2);
    };
    let word = |name: &str| found.get_one::<String>(name).cloned();
    for word in [word("page"), word("name")].into_iter().flatten() {
        if word.is_empty() || word.len() > MAX_WORD_BYTES || word.chars().any(char::is_control) {
            eprintln!(
                "a page and a name are 1 to {MAX_WORD_BYTES} bytes without control characters"
            );
            return Ok(2);
        }
    }
    let mut params = serde_json::json!({ "view": word("view") });
    for name in ["page", "name"] {
        if let Some(word) = word(name) {
            params[name] = word.into();
        }
    }
    let request = serde_json::json!({ "id": "cli:ui:show", "method": "ui.show", "params": params });
    let path = app_socket(&crate::session::active_api_socket_path());
    match ask(&path, &request) {
        Ok(answer) => super::print_response(&answer),
        Err(why) => {
            eprintln!("{why}");
            Ok(1)
        }
    }
}

/// `orchestrator.sock` and `orchestrator-app.sock` stand side by side, and so do
/// those of the name of before and of a socket a person chose.
fn app_socket(api: &Path) -> PathBuf {
    let stem = api
        .file_stem()
        .and_then(|stem| stem.to_str())
        .unwrap_or("orchestrator");
    api.with_file_name(format!("{stem}-app.sock"))
}

fn ask(path: &Path, request: &serde_json::Value) -> Result<serde_json::Value, String> {
    let not_running = || format!("the {PRODUCT_NAME} app is not running");
    own_socket(path).map_err(|why| why.unwrap_or_else(not_running))?;
    let mut stream = crate::ipc::connect_local_stream(path).map_err(|_| not_running())?;
    let failed = |err: std::io::Error| format!("the app did not answer: {err}");
    stream.set_recv_timeout(Some(TIMEOUT)).map_err(failed)?;
    stream
        .write_all(format!("{request}\n").as_bytes())
        .map_err(failed)?;
    let mut line = String::new();
    BufReader::new(stream.take(MAX_ANSWER_BYTES))
        .read_line(&mut line)
        .map_err(failed)?;
    let answer: serde_json::Value =
        serde_json::from_str(&line).map_err(|_| "the app did not answer".to_owned())?;
    Ok(answer)
}

/// Only a socket of this user that nobody else may use. `Err(None)` is that there is
/// none.
#[cfg(unix)]
fn own_socket(path: &Path) -> Result<(), Option<String>> {
    use std::os::unix::fs::{FileTypeExt as _, MetadataExt as _};

    let Ok(meta) = std::fs::symlink_metadata(path) else {
        return Err(None);
    };
    // SAFETY: getuid has no preconditions.
    let mine = meta.uid() == unsafe { libc::getuid() };
    if meta.file_type().is_socket() && mine && meta.mode() & 0o077 == 0 {
        return Ok(());
    }
    Err(Some(format!(
        "{} is not the app's own socket",
        path.display()
    )))
}

#[cfg(not(unix))]
fn own_socket(_path: &Path) -> Result<(), Option<String>> {
    Err(None)
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt as _;
    use std::os::unix::net::UnixListener;

    fn dir(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("orch-ui-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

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
    fn the_apps_socket_stands_beside_the_runtimes() {
        for (api, app) in [
            ("/c/orchestrator.sock", "/c/orchestrator-app.sock"),
            ("/c/build.sock", "/c/build-app.sock"),
            ("/t/mine.sock", "/t/mine-app.sock"),
        ] {
            assert_eq!(app_socket(Path::new(api)), Path::new(app));
        }
    }

    #[test]
    fn the_app_gets_one_line_and_answers_one() {
        let dir = dir("ask");
        let path = dir.join("a.sock");
        let app = app(
            &path,
            "{\"id\":\"cli:ui:show\",\"result\":{\"type\":\"ui_shown\"}}\n",
        );
        let request = serde_json::json!({ "method": "ui.show" });
        let answer = ask(&path, &request).unwrap();
        assert_eq!(answer["result"]["type"], "ui_shown");
        assert_eq!(app.join().unwrap(), "{\"method\":\"ui.show\"}\n");
        // It is gone, its file stays.
        assert!(ask(&path, &request).unwrap_err().contains("not running"));
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn half_an_answer_is_none() {
        for answer in ["", "{\"id\"", "words\n"] {
            let dir = dir("half");
            let path = dir.join("a.sock");
            let app = app(&path, answer);
            assert!(ask(&path, &serde_json::json!({}))
                .unwrap_err()
                .contains("did not answer"));
            app.join().unwrap();
            std::fs::remove_dir_all(dir).unwrap();
        }
    }

    #[test]
    fn a_socket_open_to_others_or_a_file_gets_nothing() {
        let dir = dir("open");
        let path = dir.join("a.sock");
        assert_eq!(own_socket(&path), Err(None));
        let _listener = UnixListener::bind(&path).unwrap();
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o666)).unwrap();
        assert!(ask(&path, &serde_json::json!({}))
            .unwrap_err()
            .contains("not the app's own"));
        let file = dir.join("b.sock");
        std::fs::write(&file, "").unwrap();
        std::fs::set_permissions(&file, std::fs::Permissions::from_mode(0o600)).unwrap();
        assert!(ask(&file, &serde_json::json!({}))
            .unwrap_err()
            .contains("not the app's own"));
        std::fs::remove_dir_all(dir).unwrap();
    }
}
