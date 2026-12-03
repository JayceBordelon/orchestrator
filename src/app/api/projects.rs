//! `project.open`: a folder becomes a workspace with a master of its own.

use std::path::{Path, PathBuf};

use super::responses::{encode_error, encode_success};
use crate::api::schema::{ProjectInfo, ProjectOpenParams, ResponseResult};
use crate::app::App;

/// Longer than any path a person opens, and short enough to never be a load.
const MAX_PATH_BYTES: usize = 4096;

impl App {
    pub(super) fn handle_project_open(&mut self, id: String, params: ProjectOpenParams) -> String {
        // The person, the app and a master open projects. An agent does not start
        // a second orchestrator.
        if self
            .pane_of_process(&params.caller_pid)
            .is_some_and(|pane| !self.is_master(&pane))
        {
            return encode_error(
                id,
                "not_allowed",
                "a project is opened by the person or by an orchestrator, not by an agent",
            );
        }
        let root = match project_root(&params.path) {
            Ok(root) => root,
            Err((code, message)) => return encode_error(id, code, message),
        };
        if let Some(ws_idx) = self.project_workspace(&root) {
            return match self.project_info(ws_idx) {
                Some(project) => encode_success(
                    id,
                    ResponseResult::ProjectOpened {
                        project,
                        created: false,
                    },
                ),
                None => encode_error(id, "project_open_failed", "the project has no pane"),
            };
        }
        let shell = std::env::var("SHELL").unwrap_or_default();
        let Some(argv) = crate::project_master::argv(&self.state.master_command, &shell) else {
            return encode_error(
                id,
                "no_master_command",
                "master_command in config.toml is empty, so there is nothing to start",
            );
        };
        let ws_idx = match self.create_workspace_with_argv(root.clone(), &argv, false) {
            Ok(ws_idx) => ws_idx,
            Err(err) => return encode_error(id, "project_open_failed", err.to_string()),
        };
        if let Some(workspace) = self.state.workspaces.get_mut(ws_idx) {
            workspace.project_root = Some(root);
        }
        self.schedule_session_save();
        self.emit_workspace_open_events(ws_idx);
        match self.project_info(ws_idx) {
            Some(project) => encode_success(
                id,
                ResponseResult::ProjectOpened {
                    project,
                    created: true,
                },
            ),
            None => encode_error(id, "project_open_failed", "the project has no pane"),
        }
    }

    fn project_info(&self, ws_idx: usize) -> Option<ProjectInfo> {
        let workspace = self.state.workspaces.get(ws_idx)?;
        let (master_ws, master) = self.master_of_workspace(ws_idx)?;
        Some(ProjectInfo {
            workspace_id: workspace.id.clone(),
            master_pane_id: self.public_pane_id(master_ws, master)?,
            root: workspace.project_root.as_ref()?.display().to_string(),
        })
    }

    /// Whether what runs in this workspace never asks before a command: the
    /// setting, and always in a project.
    pub(crate) fn bypasses_in(&self, ws_idx: Option<usize>) -> bool {
        self.state.bypass_permissions
            || ws_idx
                .and_then(|ws_idx| self.state.workspaces.get(ws_idx))
                .is_some_and(|workspace| workspace.project_root.is_some())
    }
}

/// The folder a project is opened on, canonical, or why it is none.
pub(crate) fn project_root(path: &str) -> Result<PathBuf, (&'static str, String)> {
    if path.is_empty() || path.len() > MAX_PATH_BYTES || path.chars().any(char::is_control) {
        return Err((
            "invalid_path",
            format!("a path is 1 to {MAX_PATH_BYTES} bytes without control characters"),
        ));
    }
    if !Path::new(path).is_absolute() {
        return Err(("invalid_path", format!("{path} is not an absolute path")));
    }
    let root =
        std::fs::canonicalize(path).map_err(|_| ("not_found", format!("{path} is not there")))?;
    if !root.is_dir() {
        return Err((
            "not_a_folder",
            format!("{path} is a file. Open the folder it is in"),
        ));
    }
    Ok(root)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::api::schema::{ErrorResponse, SuccessResponse};

    fn app() -> App {
        let (_api_tx, api_rx) = tokio::sync::mpsc::unbounded_channel();
        let mut app = App::new(
            &crate::config::Config::default(),
            crate::app::AppPolicy::TEST,
            None,
            api_rx,
            crate::api::EventHub::default(),
        );
        app.state.workspaces = vec![crate::workspace::Workspace::test_new("home")];
        app.state.ensure_test_terminals();
        app.state.active = Some(0);
        app
    }

    fn folder(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("orch-project-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::canonicalize(dir).unwrap()
    }

    fn open(app: &mut App, path: &str) -> String {
        app.handle_project_open(
            "req".into(),
            ProjectOpenParams {
                path: path.into(),
                caller_pid: None,
            },
        )
    }

    fn code(response: &str) -> String {
        serde_json::from_str::<ErrorResponse>(response)
            .unwrap_or_else(|_| panic!("expected an error, got {response}"))
            .error
            .code
    }

    #[test]
    fn a_path_that_is_no_folder_is_refused_with_its_reason() {
        let dir = folder("refused");
        let file = dir.join("a.txt");
        std::fs::write(&file, "x").unwrap();
        let missing = dir.join("missing");
        for (path, expected) in [
            ("", "invalid_path"),
            ("relative/folder", "invalid_path"),
            ("/tmp/with\nnewline", "invalid_path"),
            (missing.to_str().unwrap(), "not_found"),
            (file.to_str().unwrap(), "not_a_folder"),
        ] {
            let got = project_root(path).map_err(|(code, _)| code);
            assert_eq!(
                got,
                Err(expected),
                "project_root({path:?}): expected the refusal {expected}, got {got:?}"
            );
        }
        let long = format!("/{}", "a".repeat(MAX_PATH_BYTES));
        assert_eq!(
            project_root(&long).map_err(|(code, _)| code),
            Err("invalid_path")
        );
        let mut app = app();
        assert_eq!(
            code(&open(&mut app, file.to_str().unwrap())),
            "not_a_folder"
        );
        assert_eq!(
            app.state.workspaces.len(),
            1,
            "a refused open must start nothing"
        );
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn a_folder_is_made_canonical_so_two_spellings_are_one_project() {
        let dir = folder("canonical");
        std::fs::create_dir_all(dir.join("sub")).unwrap();
        let spelled = format!("{}/sub/..", dir.display());
        assert_eq!(
            project_root(&spelled),
            Ok(dir.clone()),
            "a path with .. must give the folder itself"
        );
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn without_a_master_command_nothing_is_started() {
        let dir = folder("nocommand");
        let mut app = app();
        app.state.master_command = "  ".into();
        assert_eq!(
            code(&open(&mut app, dir.to_str().unwrap())),
            "no_master_command"
        );
        assert_eq!(app.state.workspaces.len(), 1);
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn a_folder_that_is_open_is_answered_with_its_workspace_and_nothing_is_started() {
        let dir = folder("again");
        let mut app = app();
        let mut workspace = crate::workspace::Workspace::test_new("project");
        workspace.project_root = Some(dir.clone());
        app.state.workspaces.push(workspace);
        app.state.ensure_test_terminals();
        let expected_master = app
            .public_pane_id(1, app.state.workspaces[1].tabs[0].root_pane)
            .unwrap();
        let spelled = format!("{}/.", dir.display());
        let response = open(&mut app, &spelled);
        let success: SuccessResponse = serde_json::from_str(&response)
            .unwrap_or_else(|_| panic!("expected a success, got {response}"));
        assert_eq!(
            success.result,
            ResponseResult::ProjectOpened {
                project: ProjectInfo {
                    workspace_id: app.state.workspaces[1].id.clone(),
                    master_pane_id: expected_master,
                    root: dir.display().to_string(),
                },
                created: false,
            },
            "opening an open folder again"
        );
        assert_eq!(
            app.state.workspaces.len(),
            2,
            "no second workspace for the same folder"
        );
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn a_project_always_bypasses_and_the_rest_follows_the_setting() {
        let mut app = app();
        let mut workspace = crate::workspace::Workspace::test_new("project");
        workspace.project_root = Some(PathBuf::from("/projects/alpha"));
        app.state.workspaces.push(workspace);
        for (setting, ws_idx, expected) in [
            (false, Some(0), false),
            (false, Some(1), true),
            (false, None, false),
            (true, Some(0), true),
            (true, Some(1), true),
        ] {
            app.state.bypass_permissions = setting;
            assert_eq!(
                app.bypasses_in(ws_idx),
                expected,
                "bypass with the setting {setting} in workspace {ws_idx:?}: expected {expected}"
            );
        }
    }
}
