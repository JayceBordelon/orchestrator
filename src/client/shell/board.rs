//! The board, Orchestrator's main screen. Master's live terminal takes most of it. A
//! line, the trunk, runs down beside it, and every other agent hangs off the
//! trunk on a wire of its own: what it is doing, for how long, how busy it has
//! been, and any question it is waiting on, sorted by urgency. The wire is the
//! status. Output runs along it toward master, and when an agent needs the
//! user the trunk turns heavy and red from the header down to it.
//!
//! Master never takes the whole screen. The board keeps master focused, so its
//! surface is the one the client streams, and keys and pastes go straight to
//! it. The prefix moves to the rail, where digits answer the selected agent's
//! question and Enter zooms into it. Zooming into an agent shows its raw
//! terminal under a one line header.

use super::*;
use crossterm::event::{KeyCode, MouseButton, MouseEventKind};

mod draw;
mod layout;
mod live;
mod screen;
pub(super) mod theme;

pub(super) use draw::{render_board, render_offline, render_zoom_header};
pub(super) use layout::{board_layout, BoardLayout};
use layout::{column_width, master_content, plan_rail, RailPlan, Wants};
use live::{age, BoardEvent, News, Track, TAIL_LIMIT, TRACE_CELLS};
use screen::{draw_styled_line, wrap_line, StyledLine};
use theme::Tokens;

/// Input typed while master is being focused is kept this long.
const HELD_INPUT_WINDOW: std::time::Duration = std::time::Duration::from_secs(2);
/// How long to wait before asking for master's focus again.
const FOCUS_RETRY: std::time::Duration = std::time::Duration::from_secs(1);

/// Board state. It outlives zooming, so cards keep their clocks and screens.
#[derive(Default)]
pub(super) struct ClientBoardView {
    /// Master first, then every other pane in tab order. Indices into this
    /// list are stable while the rail re-sorts by urgency.
    pub(super) pane_ids: Vec<String>,
    /// The highlighted pane, as an index into `pane_ids`. At 0 keys go to
    /// master. On a card, digits answer its question and Enter zooms into it.
    pub(super) selected: usize,
    tracks: HashMap<String, Track>,
    /// The user zoomed into an agent. The board still shows until the focus
    /// really leaves master's tab.
    zoomed: bool,
    /// The agent a zoom is waiting to see focused.
    zoom_target: Option<String>,
    /// The size last announced for master's terminal.
    sized: Option<ClientSurfaceSize>,
    /// When master's focus was last asked for.
    focus_requested: Option<std::time::Instant>,
    /// Input typed before master's focus arrived. The server only accepts
    /// input for the tab this client views.
    held: Vec<(std::time::Instant, crate::protocol::ClientPaneInputEvent)>,
    /// What happened, newest last.
    events: Vec<BoardEvent>,
    /// When this board first saw anything. All motion counts from here.
    epoch: Option<std::time::Instant>,
    now: Option<std::time::Instant>,
    frame: u64,
    /// A screen that was read changed a card since the last frame.
    dirty: bool,
    /// What the last frame showed of everything that moves by itself.
    painted: Option<u64>,
}

/// The main session lives in the first tab of the first workspace.
fn master_tab_id(snapshot: &ClientShellSnapshot) -> Option<&str> {
    let workspace = snapshot.workspaces.iter().min_by_key(|ws| ws.number)?;
    snapshot
        .tabs
        .iter()
        .filter(|tab| tab.workspace_id == workspace.workspace_id)
        .min_by_key(|tab| tab.number)
        .map(|tab| tab.tab_id.as_str())
}

fn master_pane_id(snapshot: &ClientShellSnapshot) -> Option<&str> {
    let tab_id = master_tab_id(snapshot)?;
    snapshot
        .panes
        .iter()
        .find(|pane| pane.tab_id == tab_id)
        .map(|pane| pane.pane_id.as_str())
}

fn in_master_tab(snapshot: &ClientShellSnapshot, pane_id: &str) -> bool {
    let master = master_tab_id(snapshot);
    master.is_some()
        && snapshot
            .panes
            .iter()
            .any(|pane| pane.pane_id == pane_id && Some(pane.tab_id.as_str()) == master)
}

/// "master" for the main session, otherwise the task the agent reports in
/// its title, then the name it was started with. Titles that only name the
/// agent say nothing about the task.
fn agent_headline(
    snapshot: &ClientShellSnapshot,
    agent: &crate::protocol::ClientShellAgent,
) -> String {
    if master_pane_id(snapshot) == Some(agent.pane_id.as_str()) {
        return "master".into();
    }
    let names_only_the_agent = |title: &str| {
        let title = title.to_ascii_lowercase();
        title.is_empty()
            || agent.agent.as_deref().is_some_and(|name| title == name)
            || matches!(title.as_str(), "claude code" | "codex")
    };
    [
        agent.title.as_deref(),
        agent.terminal_title_stripped.as_deref(),
        agent.terminal_title.as_deref(),
    ]
    .into_iter()
    .flatten()
    .map(clean_title)
    .find(|title| !names_only_the_agent(title))
    .or_else(|| {
        agent
            .name
            .as_deref()
            .map(clean_title)
            .filter(|name| !name.is_empty())
    })
    .unwrap_or_else(|| "subagent".into())
}

/// Agents prefix their terminal title with status glyphs such as `◐`, `⠋`
/// or `✳`, which the board already shows as the agent's icon.
fn clean_title(title: &str) -> String {
    crate::ui::sanitize_line(title)
        .trim_start_matches(|ch: char| !ch.is_alphanumeric() && !"([{\"'`#@~/.".contains(ch))
        .trim()
        .to_owned()
}

/// Lower sorts first: agents that need the user, then busy ones, then the
/// rest, which the rail collapses.
fn urgency(status: Option<crate::api::schema::AgentStatus>) -> u8 {
    use crate::api::schema::AgentStatus;
    match status {
        Some(AgentStatus::Blocked) => 0,
        Some(AgentStatus::Working) => 1,
        Some(AgentStatus::Unknown) | None => 2,
        Some(AgentStatus::Idle | AgentStatus::Done) => 3,
    }
}

/// The name the user knows an agent by: the name master started it with,
/// else its task, else what runs there.
fn display_name(snapshot: &ClientShellSnapshot, pane_id: &str) -> String {
    if master_pane_id(snapshot) == Some(pane_id) {
        return "master".into();
    }
    match snapshot
        .agents
        .iter()
        .find(|agent| agent.pane_id == pane_id)
    {
        Some(agent) => agent
            .name
            .as_deref()
            .map(|name| crate::ui::sanitize_line(name).trim().to_owned())
            .filter(|name| !name.is_empty())
            .unwrap_or_else(|| agent_headline(snapshot, agent)),
        None => "shell".into(),
    }
}

/// Subagent indices in rail order: most urgent first, then tab order.
fn rail_order(board: &ClientBoardView, snapshot: &ClientShellSnapshot) -> Vec<usize> {
    let mut order = (1..board.pane_ids.len()).collect::<Vec<_>>();
    let status = |index: usize| {
        snapshot
            .agents
            .iter()
            .find(|agent| agent.pane_id == board.pane_ids[index])
            .map(|agent| agent.agent_status)
    };
    order.sort_by_key(|index| (urgency(status(*index)), *index));
    order
}

impl ClientShellState {
    /// Master first, then every other pane by workspace and tab order.
    fn board_pane_ids(&self) -> Vec<String> {
        let Some(snapshot) = self.snapshot.as_deref() else {
            return Vec::new();
        };
        let master = master_pane_id(snapshot).map(str::to_owned);
        let order = |pane: &crate::protocol::ClientShellPane| {
            let workspace = snapshot
                .workspaces
                .iter()
                .position(|workspace| workspace.workspace_id == pane.workspace_id)
                .unwrap_or(usize::MAX);
            let tab = snapshot
                .tabs
                .iter()
                .find(|tab| tab.tab_id == pane.tab_id)
                .map_or(usize::MAX, |tab| tab.number);
            (Some(&pane.pane_id) != master.as_ref(), workspace, tab)
        };
        let mut panes = snapshot.panes.iter().collect::<Vec<_>>();
        panes.sort_by_key(|pane| order(pane));
        panes.into_iter().map(|pane| pane.pane_id.clone()).collect()
    }

    /// Whether master's tab is the one this client views.
    pub(super) fn board_on_master(&self) -> bool {
        self.snapshot.as_deref().is_some_and(|snapshot| {
            snapshot.focused_tab_id.is_some()
                && snapshot.focused_tab_id.as_deref() == master_tab_id(snapshot)
        })
    }

    /// The board is on screen unless the user zoomed into an agent and that
    /// agent really has the focus. With master focused it always is, whatever
    /// moved the focus there, so no route can show master full screen.
    pub(super) fn board_shown(&self) -> bool {
        self.board
            && self.snapshot.as_deref().is_some_and(|snapshot| {
                !self.board_view.zoomed
                    || snapshot.focused_tab_id.is_none()
                    || self.board_on_master()
            })
    }

    /// Keys drive the rail rather than master.
    pub(super) fn board_rail_active(&self) -> bool {
        self.board_shown() && self.board_view.selected > 0
    }

    /// Hands the keys back to master. True when the rail had them.
    pub(super) fn leave_board_rail(&mut self) -> bool {
        self.board_shown() && std::mem::take(&mut self.board_view.selected) > 0
    }

    pub(super) fn board_layout_in(&self, cols: u16, rows: u16) -> Option<BoardLayout> {
        let snapshot = self.snapshot.as_deref().filter(|_| self.board_shown())?;
        Some(board_layout(
            Rect::new(0, 0, cols, rows),
            snapshot.panes.len().saturating_sub(1),
        ))
    }

    /// While the board is up, the streamed surface is master's box.
    pub(super) fn board_shell_layout(&self, cols: u16, rows: u16) -> Option<ClientShellLayout> {
        let layout = self.board_layout_in(cols, rows)?;
        Some(ClientShellLayout {
            sidebar: Rect::default(),
            tab_bar: Rect::default(),
            mobile_header: Rect::default(),
            pane_surface: master_content(layout.master),
        })
    }

    /// Whether the streamed surface is master's, rather than one left over
    /// from an agent while the focus moves.
    pub(super) fn board_surface_live(&self) -> bool {
        match (self.snapshot.as_deref(), self.pane_surface.as_ref()) {
            (Some(snapshot), Some(surface)) => surface
                .panes
                .iter()
                .any(|pane| in_master_tab(snapshot, &pane.pane_id)),
            _ => false,
        }
    }

    /// Row patches skip composition, so they must not draw past master's box
    /// or bring back the cursor while the rail has the keys.
    pub(super) fn board_blocks_surface_patch(&self) -> bool {
        if !self.board_shown() {
            return false;
        }
        let (cols, rows) = self.last_composed_size.unwrap_or_default();
        let area = self.layout(cols, rows).pane_surface;
        self.board_view.selected > 0
            || !self.board_surface_live()
            || self.pane_surface.as_ref().is_some_and(|surface| {
                surface.frame.width > area.width || surface.frame.height > area.height
            })
    }

    /// Master is never zoomed, whichever control asks for it.
    pub(super) fn board_blocks_method(&self, method: &crate::api::schema::Method) -> bool {
        let crate::api::schema::Method::PaneZoom(params) = method else {
            return false;
        };
        self.board
            && match (params.pane_id.as_deref(), self.snapshot.as_deref()) {
                (Some(pane_id), Some(snapshot)) => in_master_tab(snapshot, pane_id),
                _ => self.board_on_master(),
            }
    }

    /// Master's focus is still on its way, so input cannot reach it yet.
    pub(super) fn board_holds_input(&self) -> bool {
        self.board_shown() && !self.board_on_master()
    }

    pub(super) fn hold_board_input(&mut self, event: crate::protocol::ClientPaneInputEvent) {
        self.board_view
            .held
            .push((std::time::Instant::now(), event));
    }

    /// Delivers held input once master has the focus, and drops what waited
    /// too long.
    pub(super) fn flush_board_input(&mut self, outcome: &mut ClientShellInput) {
        if self.board_view.held.is_empty() {
            return;
        }
        if self.board_on_master() {
            let Some(pane_id) = self.focused_pane_id() else {
                return;
            };
            for (_, event) in std::mem::take(&mut self.board_view.held) {
                super::push_target_event(ClientInputTarget::Pane(pane_id.clone()), event, outcome);
            }
            return;
        }
        self.board_view
            .held
            .retain(|(at, _)| at.elapsed() < HELD_INPUT_WINDOW);
    }

    /// Follows panes coming and going, keeping the selection on its pane.
    fn sync_board_panes(&mut self) {
        let pane_ids = self.board_pane_ids();
        let board = &mut self.board_view;
        if board.pane_ids == pane_ids {
            return;
        }
        let selected = board.pane_ids.get(board.selected).cloned();
        board.selected = selected
            .and_then(|selected| pane_ids.iter().position(|pane_id| *pane_id == selected))
            .unwrap_or(0);
        board.pane_ids = pane_ids;
    }

    /// Follows the focus after a snapshot. A zoom ends when the focus comes
    /// back to master, or when its agent goes away before it arrived.
    pub(super) fn sync_board_focus(&mut self, was_on_master: bool) {
        if self.board {
            if let Some(snapshot) = self.snapshot.as_deref() {
                self.board_view.observe(snapshot, std::time::Instant::now());
            }
            self.sync_board_panes();
        }
        let Some(snapshot) = self.snapshot.as_deref().filter(|_| self.board) else {
            return;
        };
        let view = &mut self.board_view;
        if let Some(target) = view.zoom_target.as_deref() {
            if snapshot.focused_pane_id.as_deref() == Some(target) {
                view.zoom_target = None;
            } else if !snapshot.panes.iter().any(|pane| pane.pane_id == target) {
                view.zoom_target = None;
                view.zoomed = false;
            }
        }
        if self.board_on_master()
            && !was_on_master
            && self.board_view.zoomed
            && self.board_view.zoom_target.is_none()
        {
            self.board_view.zoomed = false;
            self.board_view.selected = 0;
        }
    }

    /// Asks for master's focus when something else took it.
    fn focus_master(&mut self, now: std::time::Instant, outcome: &mut ClientShellInput) {
        if self.board_view.zoomed || self.board_on_master() {
            self.board_view.focus_requested = None;
            return;
        }
        let waiting = self
            .board_view
            .focus_requested
            .is_some_and(|at| now.saturating_duration_since(at) < FOCUS_RETRY);
        if waiting
            || self.popup_pending
            || self.popup_terminal_id.is_some()
            || !self.endpoint_is_online(&self.active_endpoint_id)
        {
            return;
        }
        let Some(pane_id) = self
            .snapshot
            .as_deref()
            .and_then(master_pane_id)
            .map(str::to_owned)
        else {
            return;
        };
        self.board_view.focus_requested = Some(now);
        self.push_endpoint_method(
            crate::api::schema::Method::PaneFocus(crate::api::schema::PaneTarget { pane_id }),
            outcome,
        );
    }

    /// Back to the board from a zoomed agent, with the keys on master.
    pub(super) fn open_board(&mut self, outcome: &mut ClientShellInput) {
        let now = std::time::Instant::now();
        self.board_view.zoomed = false;
        self.board_view.zoom_target = None;
        self.board_view.focus_requested = None;
        self.board_view.selected = 0;
        self.focus_master(now, outcome);
        self.read_board(now, outcome);
        outcome.repaint = true;
        outcome.resize = true;
    }

    /// Announces master's box to the server whenever it changes, so master's
    /// terminal has exactly the columns and rows on screen and the program in
    /// it wraps its own text. Covers the board appearing, the rail coming and
    /// going, and switching machines, whatever brought them about.
    fn announce_master_size(&mut self, outcome: &mut ClientShellInput) {
        let Some((cols, rows)) = self.last_composed_size else {
            return;
        };
        let size = self.surface_size(cols, rows);
        if self.board_view.sized != Some(size) {
            self.board_view.sized = Some(size);
            outcome.resize = true;
        }
    }

    /// Keeps master focused and the cards fresh while the board is up, and
    /// repaints only when a frame would look different.
    pub(crate) fn tick_board(&mut self, now: std::time::Instant, outcome: &mut ClientShellInput) {
        if !self.board {
            return;
        }
        self.flush_board_input(outcome);
        outcome.repaint |= self.board_view.advance(now);
        if !self.board_shown() {
            self.board_view.sized = None;
            return;
        }
        self.announce_master_size(outcome);
        self.focus_master(now, outcome);
        self.read_board(now, outcome);
    }

    /// Asks for the screens that are due. A pane is never asked for twice.
    fn read_board(&mut self, now: std::time::Instant, outcome: &mut ClientShellInput) {
        let live = self.board_surface_live();
        for pane_id in self.board_view.due_reads(now, live) {
            let in_flight = self.pending_requests.values().any(|pending| {
                matches!(&pending.kind, PendingEndpointKind::BoardRead { pane_id: pending } if *pending == pane_id)
            });
            if in_flight {
                continue;
            }
            self.push_endpoint_method_with_kind(
                crate::api::schema::Method::PaneRead(crate::api::schema::PaneReadParams {
                    pane_id: pane_id.clone(),
                    source: crate::api::schema::ReadSource::Visible,
                    lines: None,
                    format: crate::api::schema::ReadFormat::Ansi,
                    strip_ansi: false,
                    intent: crate::api::schema::ReadIntent::Passive,
                }),
                PendingEndpointKind::BoardRead { pane_id },
                outcome,
            );
        }
    }

    /// Screens are best effort: a failed read keeps the last good one. The
    /// next frame shows what changed, so reads never repaint by themselves.
    pub(super) fn receive_board_read(
        &mut self,
        pane_id: &str,
        result: Result<crate::api::schema::ResponseResult, ClientShellEndpointError>,
    ) -> bool {
        if let Ok(crate::api::schema::ResponseResult::PaneRead { read }) = result {
            self.board_view
                .receive(pane_id, read.text, std::time::Instant::now());
        }
        false
    }

    /// Tab walks master, then the rail in its urgency order, so the agent
    /// that needs the user is always one step away.
    fn cycle_board(&mut self, step: isize, outcome: &mut ClientShellInput) {
        let board = &mut self.board_view;
        let mut order = vec![0];
        if let Some(snapshot) = self.snapshot.as_deref() {
            order.extend(rail_order(board, snapshot));
        }
        let at = order
            .iter()
            .position(|index| *index == board.selected)
            .unwrap_or(0);
        board.selected = order[(at as isize + step).rem_euclid(order.len() as isize) as usize];
        outcome.repaint = true;
    }

    fn cycle_step(key: &crate::input::TerminalKey) -> Option<isize> {
        let shift = key
            .modifiers
            .contains(crossterm::event::KeyModifiers::SHIFT);
        match key.code {
            KeyCode::BackTab | KeyCode::Up => Some(-1),
            KeyCode::Tab if shift => Some(-1),
            KeyCode::Tab | KeyCode::Down => Some(1),
            _ => None,
        }
    }

    /// Keys while a rail card is selected: Tab and the arrows move, digits
    /// answer its question, Enter zooms into it and Esc returns to master.
    /// Plain typing goes back to master (false, so the caller forwards it).
    /// Chords are dropped rather than reach a terminal without the cursor.
    pub(super) fn route_board_key(
        &mut self,
        key: &crate::input::TerminalKey,
        outcome: &mut ClientShellInput,
    ) -> bool {
        if !self.board_rail_active() {
            return false;
        }
        outcome.repaint = true;
        if let Some(step) = Self::cycle_step(key) {
            self.cycle_board(step, outcome);
            return true;
        }
        let selected = self.board_view.selected;
        match key.code {
            KeyCode::Enter => {
                self.zoom_board(selected, outcome);
                return true;
            }
            KeyCode::Esc => {
                self.board_view.selected = 0;
                return true;
            }
            KeyCode::Char(_)
                if key
                    .modifiers
                    .difference(crossterm::event::KeyModifiers::SHIFT)
                    .is_empty() => {}
            _ => return true,
        }
        if let KeyCode::Char(digit @ '1'..='9') = key.code {
            let answerable = self.board_view.pane_ids.get(selected).and_then(|pane_id| {
                let question = self.board_view.track(pane_id)?.question.as_ref()?;
                Some((pane_id.clone(), question.options.len()))
            });
            if let Some((pane_id, options)) = answerable {
                // A number past the last option is a slip, not text for master.
                if (digit as usize - '0' as usize) <= options {
                    self.board_view.poke(&pane_id, std::time::Instant::now());
                    self.push_endpoint_method_with_kind(
                        crate::api::schema::Method::PaneSendText(
                            crate::api::schema::PaneSendTextParams {
                                sender: Default::default(),
                                pane_id,
                                text: digit.to_string(),
                            },
                        ),
                        PendingEndpointKind::Generic,
                        outcome,
                    );
                }
                return true;
            }
        }
        self.board_view.selected = 0;
        false
    }

    /// Keys after the prefix on the board: Tab and the arrows move between
    /// master and the rail, and digits zoom into an agent by its number.
    pub(super) fn route_board_prefix_key(
        &mut self,
        key: &crate::input::TerminalKey,
        outcome: &mut ClientShellInput,
    ) -> bool {
        if !self.board_shown() {
            return false;
        }
        if let Some(step) = Self::cycle_step(key) {
            self.cycle_board(step, outcome);
            return true;
        }
        if let KeyCode::Char(digit @ '1'..='9') = key.code {
            self.zoom_board(digit as usize - '1' as usize, outcome);
            return true;
        }
        false
    }

    /// Bindings that would move the focus move the board's selection instead.
    pub(super) fn route_board_action(
        &mut self,
        action: crate::input::KeybindAction,
        outcome: &mut ClientShellInput,
    ) -> bool {
        use crate::input::KeybindAction;
        if !self.board_shown() {
            return false;
        }
        match action {
            KeybindAction::Board if self.board_view.selected > 0 => {
                self.board_view.selected = 0;
                outcome.repaint = true;
            }
            KeybindAction::Board
            | KeybindAction::NextTab
            | KeybindAction::NextAgent
            | KeybindAction::CyclePaneNext => self.cycle_board(1, outcome),
            KeybindAction::PreviousTab
            | KeybindAction::PreviousAgent
            | KeybindAction::CyclePanePrevious => self.cycle_board(-1, outcome),
            KeybindAction::SwitchTab(index) => self.zoom_board(index, outcome),
            KeybindAction::Zoom | KeybindAction::LastPane => {}
            _ => return false,
        }
        true
    }

    /// Zooms into an agent from the rail. Master only takes the keys.
    pub(super) fn zoom_board(&mut self, index: usize, outcome: &mut ClientShellInput) {
        let Some(pane_id) = self.board_view.pane_ids.get(index).cloned() else {
            return;
        };
        outcome.repaint = true;
        let Some(snapshot) = self.snapshot.as_deref() else {
            return;
        };
        if index == 0 || in_master_tab(snapshot, &pane_id) {
            self.board_view.selected = 0;
            return;
        }
        let endpoint_id = self.active_endpoint_id.clone();
        if !self.focus_or_activate(
            endpoint_id,
            ClientEndpointFocusTarget::Pane(pane_id.clone()),
            outcome,
        ) {
            return;
        }
        self.board_view.zoomed = true;
        self.board_view.zoom_target =
            (self.focused_pane_id().as_deref() != Some(pane_id.as_str())).then_some(pane_id);
        outcome.resize |= !self.board_shown();
    }

    /// A click on a card selects it and a second one zooms into it. A click
    /// on master gives it the keys and goes on to its terminal. True when the
    /// event was the board's alone.
    pub(super) fn handle_board_mouse(
        &mut self,
        mouse: crossterm::event::MouseEvent,
        outcome: &mut ClientShellInput,
    ) -> bool {
        if !self.board_shown()
            || self.overlay.is_some()
            || matches!(
                mouse.kind,
                MouseEventKind::Up(_) | MouseEventKind::Drag(_) | MouseEventKind::Moved
            )
        {
            return false;
        }
        let point = (mouse.column, mouse.row);
        // Cards before master, which is the first box.
        let hit = self
            .hits
            .board_boxes
            .iter()
            .rev()
            .find(|(rect, _)| super::contains(*rect, point))
            .map(|(_, index)| *index);
        let clicked = mouse.kind == MouseEventKind::Down(MouseButton::Left);
        match hit {
            Some(0) => {
                if clicked {
                    outcome.repaint |= self.leave_board_rail();
                }
                false
            }
            Some(index) if clicked && self.board_view.selected == index => {
                self.zoom_board(index, outcome);
                true
            }
            Some(index) if clicked => {
                self.board_view.selected = index;
                outcome.repaint = true;
                true
            }
            _ => true,
        }
    }
}

#[cfg(test)]
mod tests;
