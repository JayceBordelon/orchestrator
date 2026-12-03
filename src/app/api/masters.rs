//! Who the master is. One rule, here and nowhere else.
//!
//! The first workspace is the home of the one orchestrator. A workspace that was
//! opened on a folder is a project and has a master of its own. Each master is the
//! first pane of the first tab of its workspace. Every other workspace belongs to
//! the home master.

use crate::app::App;
use crate::layout::PaneId;

impl App {
    /// The home master: the pane in the first tab of the first workspace.
    pub(super) fn master_pane(&self) -> Option<(usize, PaneId)> {
        self.first_pane_of(0)
    }

    pub(crate) fn master_public_pane(&self) -> Option<String> {
        let (ws_idx, pane) = self.master_pane()?;
        self.public_pane_id(ws_idx, pane)
    }

    fn first_pane_of(&self, ws_idx: usize) -> Option<(usize, PaneId)> {
        let tab = self.state.workspaces.get(ws_idx)?.tabs.first()?;
        Some((ws_idx, *tab.layout.pane_ids().first()?))
    }

    /// Whether the workspace has a master of its own.
    fn has_own_master(&self, ws_idx: usize) -> bool {
        ws_idx == 0
            || self
                .state
                .workspaces
                .get(ws_idx)
                .is_some_and(|workspace| workspace.project_root.is_some())
    }

    /// The master that answers for what is in this workspace.
    pub(super) fn master_of_workspace(&self, ws_idx: usize) -> Option<(usize, PaneId)> {
        if self.has_own_master(ws_idx) {
            self.first_pane_of(ws_idx)
        } else {
            self.master_pane()
        }
    }

    /// The master that answers for this pane, which is the pane itself for a master.
    pub(crate) fn master_of(&self, public_pane: &str) -> Option<String> {
        let (ws_idx, _) = self.parse_pane_id(public_pane)?;
        let (master_ws, master) = self.master_of_workspace(ws_idx)?;
        self.public_pane_id(master_ws, master)
    }

    /// Whether this pane is the master of its own workspace.
    pub(crate) fn is_master(&self, public_pane: &str) -> bool {
        self.parse_pane_id(public_pane)
            .is_some_and(|(ws_idx, pane)| {
                self.has_own_master(ws_idx) && self.first_pane_of(ws_idx) == Some((ws_idx, pane))
            })
    }

    /// Every master there is, the home master first.
    pub(crate) fn master_public_panes(&self) -> Vec<String> {
        (0..self.state.workspaces.len())
            .filter(|ws_idx| self.has_own_master(*ws_idx))
            .filter_map(|ws_idx| {
                let (ws_idx, pane) = self.first_pane_of(ws_idx)?;
                self.public_pane_id(ws_idx, pane)
            })
            .collect()
    }

    /// The project whose master this pane is, by its workspace id.
    pub(super) fn project_of_master(&self, public_pane: &str) -> Option<String> {
        let (ws_idx, _) = self.parse_pane_id(public_pane)?;
        let workspace = self.state.workspaces.get(ws_idx)?;
        (workspace.project_root.is_some() && self.is_master(public_pane))
            .then(|| workspace.id.clone())
    }

    /// The workspace that was opened on this folder.
    pub(super) fn project_workspace(&self, root: &std::path::Path) -> Option<usize> {
        self.state
            .workspaces
            .iter()
            .position(|workspace| workspace.project_root.as_deref() == Some(root))
    }
}

#[cfg(test)]
mod tests {
    use crate::app::App;
    use crate::workspace::Workspace;
    use std::path::PathBuf;

    /// Home with a master and an agent, an old style extra workspace, and two
    /// projects with a master and an agent each.
    fn app() -> (App, Vec<Vec<String>>) {
        let mut app = super::super::test_support::test_app();
        app.state.active = Some(0);
        let mut workspaces = Vec::new();
        for (name, project) in [
            ("home", None),
            ("extra", None),
            ("alpha", Some("/projects/alpha")),
            ("beta", Some("/projects/beta")),
        ] {
            let mut workspace = Workspace::test_new(name);
            workspace.test_add_tab(Some("agent"));
            workspace.project_root = project.map(PathBuf::from);
            workspaces.push(workspace);
        }
        app.state.workspaces = workspaces;
        app.state.ensure_test_terminals();
        let panes = (0..4)
            .map(|ws_idx| {
                app.state.workspaces[ws_idx]
                    .tabs
                    .iter()
                    .map(|tab| app.public_pane_id(ws_idx, tab.root_pane).unwrap())
                    .collect()
            })
            .collect();
        (app, panes)
    }

    #[test]
    fn the_home_master_is_the_first_pane_of_the_first_tab_of_the_first_workspace() {
        let (app, panes) = app();
        assert_eq!(
            app.master_public_pane().as_ref(),
            Some(&panes[0][0]),
            "home master: expected the first pane of the first workspace"
        );
    }

    #[test]
    fn each_project_has_a_master_of_its_own_and_an_old_workspace_has_the_home_master() {
        let (app, panes) = app();
        let masters = app.master_public_panes();
        assert_eq!(
            masters,
            vec![
                panes[0][0].clone(),
                panes[2][0].clone(),
                panes[3][0].clone()
            ],
            "the masters: expected home, alpha and beta in that order, got {masters:?}"
        );
        for (ws_idx, expected) in [(0, 0), (1, 0), (2, 2), (3, 3)] {
            for pane in &panes[ws_idx] {
                let got = app.master_of(pane);
                assert_eq!(
                    got.as_ref(),
                    Some(&panes[expected][0]),
                    "master of {pane} in workspace {ws_idx}: expected the first pane of \
                     workspace {expected}, got {got:?}"
                );
            }
        }
    }

    #[test]
    fn only_the_first_pane_of_a_home_or_project_workspace_is_a_master() {
        let (app, panes) = app();
        let expected = [[true, false], [false, false], [true, false], [true, false]];
        for (ws_idx, row) in expected.iter().enumerate() {
            for (tab, is_master) in row.iter().enumerate() {
                let pane = &panes[ws_idx][tab];
                assert_eq!(
                    app.is_master(pane),
                    *is_master,
                    "is_master({pane}) in workspace {ws_idx}, tab {tab}: expected {is_master}"
                );
            }
        }
        assert!(
            !app.is_master("nothing"),
            "a pane that is not there is no master"
        );
    }

    /// The home master asks something itself, so it can not be told. The need of a
    /// project's agent still reaches that project's master, and only that one.
    #[cfg(unix)]
    #[tokio::test]
    async fn a_need_goes_to_the_master_of_the_agents_own_project_even_while_home_is_busy() {
        use crate::detect::{Agent, AgentState};
        let (mut app, panes) = app();
        let pane = |ws_idx: usize, tab: usize| app.state.workspaces[ws_idx].tabs[tab].root_pane;
        let (home, home_agent, alpha, alpha_agent, beta) =
            (pane(0, 0), pane(0, 1), pane(2, 0), pane(2, 1), pane(3, 0));
        let mut set = |ws_idx: usize, pane, state| {
            let id = app.state.workspaces[ws_idx]
                .terminal_id(pane)
                .cloned()
                .unwrap();
            let terminal = app.state.terminals.get_mut(&id).unwrap();
            terminal.set_detected_state(Some(Agent::Claude), state);
        };
        set(0, home, AgentState::Blocked);
        set(0, home_agent, AgentState::Blocked);
        set(2, alpha, AgentState::Idle);
        set(2, alpha_agent, AgentState::Blocked);
        set(3, beta, AgentState::Idle);
        let mut heard = Vec::new();
        for pane in [home, home_agent, alpha, alpha_agent, beta] {
            let (runtime, channel) = crate::terminal::TerminalRuntime::test_with_channel(80, 24);
            app.state.insert_test_runtime(pane, runtime);
            heard.push(channel);
        }
        // The home agent's need is first in line and its master can not take it.
        app.note_need(&panes[0][1], true);
        app.note_need(&panes[2][1], true);
        app.note_need(&panes[2][0], true);
        assert_eq!(
            app.orchestration.needs,
            vec![panes[0][1].clone(), panes[2][1].clone()],
            "a master that asks is never a need of anyone"
        );

        app.tell_master_of_needs(std::time::Instant::now());

        let told = tokio::time::timeout(std::time::Duration::from_secs(5), heard[2].recv())
            .await
            .expect("alpha's master was not told of its agent's need within 5 s")
            .unwrap();
        let told = String::from_utf8_lossy(&told).into_owned();
        assert!(
            told.contains("asks for a decision") && told.contains(&panes[2][1]),
            "alpha's master: expected the need of {}, got {told:?}",
            panes[2][1]
        );
        assert_eq!(
            app.orchestration.needs,
            vec![panes[0][1].clone()],
            "the need that was told is done, the one of the busy home master stays"
        );
        for (index, name) in [(0, "the home master"), (4, "beta's master")] {
            assert!(
                heard[index].try_recv().is_err(),
                "{name} must hear nothing of alpha's agent"
            );
        }
    }

    #[test]
    fn a_project_is_named_only_for_its_own_master() {
        let (app, panes) = app();
        let alpha = app.state.workspaces[2].id.clone();
        assert_eq!(app.project_of_master(&panes[2][0]), Some(alpha));
        assert_eq!(
            app.project_of_master(&panes[2][1]),
            None,
            "an agent of a project is not its master"
        );
        assert_eq!(
            app.project_of_master(&panes[0][0]),
            None,
            "the home master has no project"
        );
        assert_eq!(
            app.project_workspace(std::path::Path::new("/projects/beta")),
            Some(3)
        );
        assert_eq!(
            app.project_workspace(std::path::Path::new("/projects/gamma")),
            None
        );
    }
}
