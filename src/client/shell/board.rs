//! The board, build's main screen. Master's live terminal takes most of it and
//! always has a rail beside it: one compact status card per subagent, with
//! what it is doing, how long, and any question it is waiting on, sorted by
//! urgency. Master never takes the whole screen. The board keeps master
//! focused, so its surface is the one the client streams, and keys and pastes
//! go straight to it. The prefix moves to the rail, where digits answer the
//! selected agent's question and Enter zooms into it. Cards poll each pane's
//! visible screen with `pane.read`. Zooming into an agent shows its raw
//! terminal under a one line header.

use super::*;
use crossterm::event::{KeyCode, MouseButton, MouseEventKind};

const POLL_INTERVAL: std::time::Duration = std::time::Duration::from_millis(350);
/// Borders plus the name and status rows. Shorter boxes are not drawn.
const MIN_BOX_HEIGHT: u16 = 2 + 2;
/// The rail sits beside master at this width, below it otherwise.
const SIDE_BY_SIDE_WIDTH: u16 = 90;
/// How long a status change stays in the ticker.
const TICKER_WINDOW: std::time::Duration = std::time::Duration::from_secs(90);
/// Options shown for a pending question. Digits 1 to 9 answer them.
const MAX_OPTIONS: usize = 9;
/// Input typed while master is being focused is kept this long.
const HELD_INPUT_WINDOW: std::time::Duration = std::time::Duration::from_secs(2);
/// How long to wait before asking for master's focus again.
const FOCUS_RETRY: std::time::Duration = std::time::Duration::from_secs(1);
/// Screen lines shown under the selected card.
const SELECTED_PREVIEW_ROWS: usize = 6;

/// Board state. It outlives zooming, so cards keep their clocks and screens.
#[derive(Default)]
pub(super) struct ClientBoardView {
    /// Master first, then every other pane in tab order. Indices into this
    /// list are stable while the rail re-sorts by urgency.
    pub(super) pane_ids: Vec<String>,
    /// The highlighted pane, as an index into `pane_ids`. At 0 keys go to
    /// master. On a card, digits answer its question and Enter zooms into it.
    pub(super) selected: usize,
    pub(super) previews: HashMap<String, String>,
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
    next_poll: Option<std::time::Instant>,
    /// When each agent entered its current status, for the elapsed clock.
    since: HashMap<String, (crate::api::schema::AgentStatus, std::time::Instant)>,
    /// Recent status changes for the ticker, newest last.
    events: Vec<BoardEvent>,
    /// Spinner frame and render clock, advanced by the client timer.
    frame: usize,
    now: Option<std::time::Instant>,
}

#[derive(Debug, Clone)]
struct BoardEvent {
    name: String,
    status: crate::api::schema::AgentStatus,
    at: std::time::Instant,
}

pub(super) struct BoardLayout {
    header: Rect,
    ticker: Rect,
    master: Rect,
    /// Empty while master is alone.
    rail: Rect,
}

/// Header on top, then master down to the last row. With a rail, master
/// shares one border with it: beside it on wide screens, below it otherwise.
/// The ticker sits on the rail's bottom border, so news takes no row of its
/// own and never resizes master's terminal.
pub(super) fn board_layout(area: Rect, subagents: usize) -> BoardLayout {
    let has_rail = subagents > 0;
    let header = Rect::new(area.x, area.y, area.width, u16::from(area.height > 0));
    let body = Rect::new(
        area.x,
        area.y + 1,
        area.width,
        area.height.saturating_sub(1),
    );
    if !has_rail {
        return BoardLayout {
            header,
            ticker: Rect::default(),
            master: body,
            rail: Rect::default(),
        };
    }
    let (master, rail) = if body.width >= SIDE_BY_SIDE_WIDTH {
        let width = (body.width * 3 / 10).clamp(34, 60);
        (
            Rect::new(body.x, body.y, body.width - width + 1, body.height),
            Rect::new(body.right() - width, body.y, width, body.height),
        )
    } else {
        // Tall enough for a row per agent, while master keeps two fifths.
        let wanted = (body.height * 2 / 5)
            .max((subagents.min(u16::MAX as usize - 2) as u16 + 2).min(body.height * 3 / 5));
        let height = wanted.clamp(6, body.height.saturating_sub(MIN_BOX_HEIGHT).max(6));
        let height = height.min(body.height);
        (
            Rect::new(body.x, body.y, body.width, body.height - height + 1),
            Rect::new(body.x, body.bottom() - height, body.width, height),
        )
    };
    let ticker = if rail.width > 4 && rail.height > 2 {
        Rect::new(rail.x + 1, rail.bottom() - 1, rail.width - 2, 1)
    } else {
        Rect::default()
    };
    BoardLayout {
        header,
        ticker,
        master,
        rail,
    }
}

/// Master's terminal inside its box: no border, one padding column each side.
fn master_content(master: Rect) -> Rect {
    if master.width < 2 || master.height < 2 {
        return Rect::default();
    }
    Rect::new(
        master.x + 2,
        master.y + 1,
        master.width.saturating_sub(4),
        master.height - 2,
    )
}

fn agent_icon(agent: &crate::protocol::ClientShellAgent) -> Option<&'static str> {
    match agent.agent.as_deref()? {
        "claude" => Some("✳"),
        "codex" => Some("⬢"),
        _ => None,
    }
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

/// What the rail knows about one agent.
#[derive(Debug)]
struct Card {
    index: usize,
    pane_id: String,
    icon: &'static str,
    /// The name the agent was started with, else its task.
    name: String,
    /// The task it reports, when that says more than the name.
    task: Option<String>,
    status: Option<crate::api::schema::AgentStatus>,
    activity: Option<String>,
    question: Option<Question>,
}

#[derive(Debug, PartialEq)]
struct Question {
    prompt: Option<String>,
    options: Vec<String>,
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

fn card_for(board: &ClientBoardView, snapshot: &ClientShellSnapshot, index: usize) -> Card {
    let pane_id = board.pane_ids[index].clone();
    let agent = snapshot
        .agents
        .iter()
        .find(|agent| agent.pane_id == pane_id);
    let name = display_name(snapshot, &pane_id);
    let task = agent
        .map(|agent| agent_headline(snapshot, agent))
        .filter(|task| *task != name && task != "subagent");
    let status = agent.map(|agent| agent.agent_status);
    let lines = board
        .previews
        .get(&pane_id)
        .map(|text| preview_lines(text))
        .unwrap_or_default();
    let plain = lines
        .iter()
        .map(|line| line.plain.as_str())
        .collect::<Vec<_>>();
    let question = (status == Some(crate::api::schema::AgentStatus::Blocked))
        .then(|| detect_question(&plain))
        .flatten();
    Card {
        index,
        icon: agent
            .and_then(agent_icon)
            .unwrap_or(if agent.is_some() { "●" } else { "▸" }),
        activity: activity_line(&plain, status),
        pane_id,
        name,
        task,
        status,
        question,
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

const ACTION_GLYPHS: [char; 3] = ['⏺', '●', '•'];
const SPINNER_GLYPHS: [char; 8] = ['✻', '✳', '✶', '✢', '✽', '✺', '·', '*'];

/// One line saying what the agent is doing. While it works, Claude Code's
/// live status line (`✻ Refactoring… (48s · ↓ 2k tokens)`) says it best.
/// Otherwise the newest action or answer line, marked `⏺`, `●` or `•`.
/// Falls back to the last non-empty line.
fn activity_line(
    lines: &[&str],
    status: Option<crate::api::schema::AgentStatus>,
) -> Option<String> {
    let strip =
        |line: &str, glyphs: &[char]| line.trim().trim_start_matches(glyphs).trim().to_owned();
    if status == Some(crate::api::schema::AgentStatus::Working) {
        let live = lines.iter().rev().find(|line| {
            let line = line.trim();
            line.starts_with(SPINNER_GLYPHS) && line.contains('…')
        });
        if let Some(line) = live {
            let text = strip(line, &SPINNER_GLYPHS);
            return Some(text.split(" (").next().unwrap_or(&text).to_owned());
        }
    }
    lines
        .iter()
        .rev()
        .find(|line| line.trim().starts_with(ACTION_GLYPHS))
        .map(|line| strip(line, &ACTION_GLYPHS))
        .filter(|text| !text.is_empty())
        .or_else(|| {
            lines
                .iter()
                .rev()
                .map(|line| line.trim())
                .find(|line| !line.is_empty() && !line.starts_with(SPINNER_GLYPHS))
                .map(str::to_owned)
        })
}

/// Finds a numbered menu (`❯ 1. board.rs`, `2. Peek history`, …) near the
/// bottom of the screen and the question above it. The options must count
/// up from 1. Lines between options, such as descriptions, are skipped.
fn detect_question(lines: &[&str]) -> Option<Question> {
    let option = |line: &str| -> Option<(usize, String)> {
        let line = line
            .trim_start()
            .trim_start_matches(['❯', '>', '›'])
            .trim_start();
        let (number, rest) = line.split_once(". ")?;
        let number = number.parse::<usize>().ok()?;
        (1..=MAX_OPTIONS)
            .contains(&number)
            .then(|| (number, rest.trim().to_owned()))
    };
    let found = lines
        .iter()
        .enumerate()
        .filter_map(|(row, line)| option(line).map(|(number, text)| (row, number, text)))
        .collect::<Vec<_>>();
    let mut run = Vec::new();
    for (row, number, text) in found.iter().rev() {
        let expected = run
            .last()
            .map(|(_, last, _): &(usize, usize, String)| last - 1);
        match expected {
            None => run.push((*row, *number, text.clone())),
            Some(expected) if *number == expected => run.push((*row, *number, text.clone())),
            Some(_) => break,
        }
        if *number == 1 {
            break;
        }
    }
    run.reverse();
    if run.len() < 2 || run.first().map(|(_, number, _)| *number) != Some(1) {
        return None;
    }
    let first_row = run[0].0;
    let prompt = lines[..first_row]
        .iter()
        .rev()
        .map(|line| line.trim())
        .find(|line| !line.is_empty() && !line.chars().all(|ch| ch == '─' || ch == '━'))
        .map(|line| {
            line.trim_start_matches(['☐', '☑', '□', '■', '?'])
                .trim()
                .to_owned()
        })
        .filter(|line| !line.is_empty());
    Some(Question {
        prompt,
        options: run.into_iter().map(|(_, _, text)| text).collect(),
    })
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
        board
            .previews
            .retain(|pane_id, _| pane_ids.contains(pane_id));
        board.selected = selected
            .and_then(|selected| pane_ids.iter().position(|pane_id| *pane_id == selected))
            .unwrap_or(0);
        board.pane_ids = pane_ids;
    }

    /// Follows the focus after a snapshot. A zoom ends when the focus comes
    /// back to master, or when its agent goes away before it arrived.
    pub(super) fn sync_board_focus(&mut self, was_on_master: bool) {
        if self.board {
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
        self.poll_board(now, outcome);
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

    /// Keeps master focused and the cards fresh while the board is up.
    pub(crate) fn tick_board(&mut self, now: std::time::Instant, outcome: &mut ClientShellInput) {
        self.flush_board_input(outcome);
        if !self.board_shown() {
            self.board_view.sized = None;
            return;
        }
        self.announce_master_size(outcome);
        let working = self.snapshot.as_deref().is_some_and(|snapshot| {
            snapshot
                .agents
                .iter()
                .any(|agent| agent.agent_status == crate::api::schema::AgentStatus::Working)
        });
        let view = &mut self.board_view;
        view.now = Some(now);
        if working {
            view.frame = view.frame.wrapping_add(1);
            outcome.repaint = true;
        }
        let due = view.next_poll.is_none_or(|at| at <= now);
        self.focus_master(now, outcome);
        if due {
            self.poll_board(now, outcome);
        }
    }

    fn poll_board(&mut self, now: std::time::Instant, outcome: &mut ClientShellInput) {
        let pane_ids = self.board_view.pane_ids.clone();
        let statuses = self.snapshot.as_deref().map_or_else(Vec::new, |snapshot| {
            snapshot
                .agents
                .iter()
                .map(|agent| {
                    (
                        agent.pane_id.clone(),
                        agent.agent_status,
                        display_name(snapshot, &agent.pane_id),
                    )
                })
                .collect::<Vec<_>>()
        });
        let board = &mut self.board_view;
        board.next_poll = Some(now + POLL_INTERVAL);
        board.now = Some(now);
        board
            .since
            .retain(|pane_id, _| statuses.iter().any(|(id, _, _)| id == pane_id));
        for (pane_id, status, name) in statuses {
            let previous = board.since.get(&pane_id).map(|(seen, _)| *seen);
            if previous == Some(status) {
                continue;
            }
            board.since.insert(pane_id, (status, now));
            // First sight is not news. Only real transitions reach the ticker.
            // The client reports a seen completion as idle, so working to idle
            // is a finish too.
            use crate::api::schema::AgentStatus;
            let event = match (previous, status) {
                (None, _) => None,
                (_, AgentStatus::Blocked) => Some(AgentStatus::Blocked),
                (_, AgentStatus::Done) | (Some(AgentStatus::Working), AgentStatus::Idle) => {
                    Some(AgentStatus::Done)
                }
                (Some(AgentStatus::Idle | AgentStatus::Done), AgentStatus::Working) => {
                    Some(AgentStatus::Working)
                }
                _ => None,
            };
            if let Some(status) = event {
                board.events.push(BoardEvent {
                    name,
                    status,
                    at: now,
                });
            }
        }
        board
            .events
            .retain(|event| now.saturating_duration_since(event.at) < TICKER_WINDOW);
        for pane_id in pane_ids {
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

    /// Previews are best effort: a failed read keeps the last good frame.
    pub(super) fn receive_board_read(
        &mut self,
        pane_id: &str,
        result: Result<crate::api::schema::ResponseResult, ClientShellEndpointError>,
    ) -> bool {
        let board = &mut self.board_view;
        let Ok(crate::api::schema::ResponseResult::PaneRead { read }) = result else {
            return false;
        };
        if board.previews.get(pane_id) == Some(&read.text) {
            return false;
        }
        board.previews.insert(pane_id.to_owned(), read.text);
        true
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
            let question = self
                .snapshot
                .as_deref()
                .filter(|_| selected < self.board_view.pane_ids.len())
                .map(|snapshot| card_for(&self.board_view, snapshot, selected))
                .and_then(|card| card.question.map(|question| (card.pane_id, question)));
            if let Some((pane_id, question)) = question {
                // A number past the last option is a slip, not text for master.
                if (digit as usize - '0' as usize) <= question.options.len() {
                    self.push_endpoint_method_with_kind(
                        crate::api::schema::Method::PaneSendText(
                            crate::api::schema::PaneSendTextParams {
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

/// Draws the board and returns what can be clicked, master's box first. With
/// `live`, master's content is left for its streamed surface.
pub(super) fn render_board(
    buffer: &mut Buffer,
    layout: &BoardLayout,
    board: &ClientBoardView,
    snapshot: &ClientShellSnapshot,
    palette: &Palette,
    prefix: bool,
    live: bool,
) -> Vec<(Rect, usize)> {
    let area = buffer.area;
    let mut boxes = Vec::new();
    if area.is_empty() {
        return boxes;
    }
    for y in area.y..area.bottom() {
        for x in area.x..area.right() {
            // Reset, not patch: a patched style keeps attributes such as dim
            // from whatever was drawn underneath.
            let cell = &mut buffer[(x, y)];
            cell.reset();
            cell.set_style(Style::default().fg(palette.text));
        }
    }
    let now = board.now.unwrap_or_else(std::time::Instant::now);
    let recent = board
        .events
        .iter()
        .filter(|event| now.saturating_duration_since(event.at) < TICKER_WINDOW)
        .collect::<Vec<_>>();
    render_board_header(buffer, layout.header, snapshot, board, palette, prefix);

    // Frames first, the selected one last so its accent outline stays whole
    // where the two share a border. Titles and content go on top afterwards.
    let master_selected = board.selected == 0;
    let blocked = snapshot
        .agents
        .iter()
        .any(|agent| agent.agent_status == crate::api::schema::AgentStatus::Blocked);
    let master_color = if master_selected {
        palette.accent
    } else {
        palette.surface1
    };
    let rail_color = if !master_selected {
        palette.accent
    } else if blocked {
        palette.red
    } else {
        palette.surface1
    };
    let mut frames = [(layout.master, master_color), (layout.rail, rail_color)];
    if master_selected {
        frames.reverse();
    }
    for (rect, color) in frames {
        if !rect.is_empty() {
            rounded_box(
                buffer,
                rect,
                Style::default().fg(color),
                ratatui::style::Color::Reset,
            );
        }
    }
    if let Some(master) = board.pane_ids.first() {
        render_box(
            buffer,
            layout.master,
            0,
            board,
            snapshot,
            master,
            palette,
            live,
        );
        boxes.push((layout.master, 0));
    }
    if !layout.rail.is_empty() {
        render_rail(buffer, layout.rail, board, snapshot, palette, &mut boxes);
    }
    render_ticker(buffer, layout.ticker, &recent, board.frame, palette);
    boxes
}

/// Draws one row of untrusted text, never past `max_width` columns.
fn put(buffer: &mut Buffer, x: u16, y: u16, max_width: u16, text: &str, style: Style) -> u16 {
    let area = buffer.area;
    if max_width == 0 || y < area.y || y >= area.bottom() || x >= area.right() {
        return x;
    }
    let max_width = max_width.min(area.right() - x) as usize;
    let text = crate::ui::truncate_end(&crate::ui::sanitize_line(text), max_width);
    let (end, _) = buffer.set_stringn(x, y, &text, max_width, style);
    end
}

fn width_of(text: &str) -> usize {
    unicode_width::UnicodeWidthStr::width(text)
}

/// Icon, headline and status for a box, whether or not an agent runs there.
fn box_identity(
    snapshot: &ClientShellSnapshot,
    pane_id: &str,
) -> (
    &'static str,
    String,
    Option<crate::api::schema::AgentStatus>,
) {
    let master = master_pane_id(snapshot) == Some(pane_id);
    match snapshot
        .agents
        .iter()
        .find(|agent| agent.pane_id == pane_id)
    {
        Some(agent) => (
            agent_icon(agent).unwrap_or("●"),
            agent_headline(snapshot, agent),
            Some(agent.agent_status),
        ),
        None => (
            "▸",
            if master {
                "master".into()
            } else {
                "shell".into()
            },
            None,
        ),
    }
}

const SPINNER: [&str; 10] = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"];

fn elapsed_label(since: std::time::Duration) -> String {
    let seconds = since.as_secs();
    match seconds {
        0..60 => format!("{seconds}s"),
        60..3600 => format!("{}m", seconds / 60),
        _ => format!("{}h {}m", seconds / 3600, seconds % 3600 / 60),
    }
}

/// Status pill text and color: a spinner and clock while working, a loud
/// marker when the agent needs the user, quiet words otherwise.
fn status_pill(
    board: &ClientBoardView,
    pane_id: &str,
    status: Option<crate::api::schema::AgentStatus>,
    palette: &Palette,
) -> (String, Style) {
    use crate::api::schema::AgentStatus;
    let elapsed = board
        .since
        .get(pane_id)
        .zip(board.now)
        .map(|((_, since), now)| elapsed_label(now.saturating_duration_since(*since)));
    let with_clock = |text: String| match &elapsed {
        Some(elapsed) => format!("{text} {elapsed}"),
        None => text,
    };
    match status {
        Some(AgentStatus::Working) => (
            with_clock(format!("{} working", SPINNER[board.frame % SPINNER.len()])),
            Style::default().fg(palette.yellow),
        ),
        Some(AgentStatus::Blocked) => (
            with_clock("● needs you".into()),
            Style::default()
                .fg(palette.red)
                .add_modifier(Modifier::BOLD),
        ),
        Some(AgentStatus::Done) => ("✓ done".into(), Style::default().fg(palette.teal)),
        Some(AgentStatus::Idle) => ("idle".into(), Style::default().fg(palette.overlay0)),
        Some(AgentStatus::Unknown) => ("…".into(), Style::default().fg(palette.overlay0)),
        None => ("shell".into(), Style::default().fg(palette.overlay0)),
    }
}

/// `⠹ working 2m` becomes `⠹ 2m`, `● needs you 7s` becomes `● 7s`, and a
/// pill without a clock keeps its first word.
fn compact_pill(pill: &str) -> String {
    let words = pill.split_whitespace().collect::<Vec<_>>();
    match words.as_slice() {
        [glyph, .., clock] if words.len() > 2 && clock.chars().any(|ch| ch.is_ascii_digit()) => {
            format!("{glyph} {clock}")
        }
        [first, ..] => (*first).to_owned(),
        [] => String::new(),
    }
}

/// The top bar: wordmark, how many agents, live counts, and the key hint.
/// The hint shortens, then drops, then counts drop from the right.
fn render_board_header(
    buffer: &mut Buffer,
    row: Rect,
    snapshot: &ClientShellSnapshot,
    board: &ClientBoardView,
    palette: &Palette,
    prefix: bool,
) {
    use crate::api::schema::AgentStatus;
    if row.is_empty() {
        return;
    }
    // The terminal's own background, so build reads as part of it.
    let bg = ratatui::style::Color::Reset;
    for x in row.x..row.right() {
        buffer[(x, row.y)]
            .set_symbol(" ")
            .set_style(Style::default().bg(bg));
    }
    let subagents = board.pane_ids.len().saturating_sub(1);
    let summary = match subagents {
        0 => "master".to_owned(),
        1 => "master + 1 subagent".to_owned(),
        n => format!("master + {n} subagents"),
    };
    let count = |wanted: AgentStatus| {
        snapshot
            .agents
            .iter()
            .filter(|agent| agent.agent_status == wanted)
            .count()
    };
    let mut right: Vec<(String, Style)> = Vec::new();
    for (status, label, color) in [
        (AgentStatus::Working, "working", palette.yellow),
        (AgentStatus::Blocked, "need you", palette.red),
        (AgentStatus::Done, "done", palette.teal),
    ] {
        let n = count(status);
        if n > 0 {
            right.push((format!("● {n} {label}"), Style::default().fg(color).bg(bg)));
        }
    }
    // The last hint is the short form for narrow screens.
    let hints: &[&str] = if subagents == 0 {
        &["typing to master"]
    } else if prefix {
        &["⇥ agents  ·  2-9 zoom  ·  1 master", "⇥ agents"]
    } else if board.selected > 0 {
        &[
            "⇥ switch  ·  ⏎ zoom in  ·  esc master",
            "⏎ zoom  ·  esc master",
        ]
    } else {
        &[
            "typing to master  ·  ⌃b ⇥ agents  ·  ⌃b 2-9 zoom",
            "⌃b ⇥ agents  ·  ⌃b 2-9 zoom",
            "⌃b ⇥ agents",
        ]
    };
    let hint_style = Style::default().fg(palette.overlay0).bg(bg);

    let brand = " ◆ build ";
    let brand_style = Style::default()
        .fg(palette.accent)
        .bg(bg)
        .add_modifier(Modifier::BOLD);
    let mut x = put(buffer, row.x, row.y, row.width, brand, brand_style);
    x = put(
        buffer,
        x,
        row.y,
        row.right().saturating_sub(x),
        "│ ",
        Style::default().fg(palette.surface1).bg(bg),
    );
    let left_end = put(
        buffer,
        x,
        row.y,
        row.right().saturating_sub(x),
        &summary,
        Style::default().fg(palette.text).bg(bg),
    );

    // Right side, built from the edge inward with two spaces between parts.
    let fits = |parts: &[(String, Style)]| {
        let total = parts
            .iter()
            .map(|(text, _)| width_of(text) + 3)
            .sum::<usize>()
            + 1;
        parts.is_empty() || (left_end as usize) + 2 + total <= row.right() as usize
    };
    let mut parts = right;
    for hint in hints {
        parts.push(((*hint).to_owned(), hint_style));
        if fits(&parts) {
            break;
        }
        parts.pop();
    }
    while !fits(&parts) {
        parts.pop();
    }
    let total: usize = parts
        .iter()
        .map(|(text, _)| width_of(text) + 3)
        .sum::<usize>();
    let mut x = row.right().saturating_sub(total as u16 + 1);
    for (text, style) in parts {
        x = put(
            buffer,
            x,
            row.y,
            row.right().saturating_sub(x),
            "   ",
            Style::default().bg(bg),
        );
        x = put(
            buffer,
            x,
            row.y,
            row.right().saturating_sub(x),
            &text,
            style,
        );
    }
}

/// A rounded box filled with `bg`. Returns the area inside the border.
fn rounded_box(
    buffer: &mut Buffer,
    rect: Rect,
    border: Style,
    bg: ratatui::style::Color,
) -> Option<Rect> {
    let rect = rect.intersection(buffer.area);
    if rect.width < 2 || rect.height < 2 {
        return None;
    }
    for y in rect.y + 1..rect.bottom() - 1 {
        for x in rect.x + 1..rect.right() - 1 {
            buffer[(x, y)]
                .set_symbol(" ")
                .set_style(Style::default().bg(bg));
        }
    }
    let border = border.bg(ratatui::style::Color::Reset);
    let (right, bottom) = (rect.right() - 1, rect.bottom() - 1);
    for x in rect.x..=right {
        let ends = if x == rect.x {
            RIGHT
        } else if x == right {
            LEFT
        } else {
            LEFT | RIGHT
        };
        let top_arms = ends | if x == rect.x || x == right { DOWN } else { 0 };
        let bottom_arms = ends | if x == rect.x || x == right { UP } else { 0 };
        draw_edge(buffer, x, rect.y, top_arms, border);
        draw_edge(buffer, x, bottom, bottom_arms, border);
    }
    for y in rect.y + 1..bottom {
        draw_edge(buffer, rect.x, y, UP | DOWN, border);
        draw_edge(buffer, right, y, UP | DOWN, border);
    }
    Some(Rect::new(
        rect.x + 1,
        rect.y + 1,
        rect.width - 2,
        rect.height - 2,
    ))
}

const UP: u8 = 1;
const DOWN: u8 = 2;
const LEFT: u8 = 4;
const RIGHT: u8 = 8;

/// The directions a box drawing character reaches, as `UP | DOWN | ...`.
fn edge_arms(symbol: &str) -> u8 {
    match symbol {
        "─" => LEFT | RIGHT,
        "│" => UP | DOWN,
        "╭" | "┌" => DOWN | RIGHT,
        "╮" | "┐" => DOWN | LEFT,
        "╰" | "└" => UP | RIGHT,
        "╯" | "┘" => UP | LEFT,
        "├" => UP | DOWN | RIGHT,
        "┤" => UP | DOWN | LEFT,
        "┬" => DOWN | LEFT | RIGHT,
        "┴" => UP | LEFT | RIGHT,
        "┼" => UP | DOWN | LEFT | RIGHT,
        _ => 0,
    }
}

fn edge_symbol(arms: u8) -> &'static str {
    match arms {
        a if a == LEFT | RIGHT || a == LEFT || a == RIGHT => "─",
        a if a == UP | DOWN || a == UP || a == DOWN => "│",
        a if a == DOWN | RIGHT => "╭",
        a if a == DOWN | LEFT => "╮",
        a if a == UP | RIGHT => "╰",
        a if a == UP | LEFT => "╯",
        a if a == UP | DOWN | RIGHT => "├",
        a if a == UP | DOWN | LEFT => "┤",
        a if a == DOWN | LEFT | RIGHT => "┬",
        a if a == UP | LEFT | RIGHT => "┴",
        _ => "┼",
    }
}

/// Draws a border cell, joining any line already there into a junction so
/// boxes that share an edge show one line with proper tees and crosses.
fn draw_edge(buffer: &mut Buffer, x: u16, y: u16, arms: u8, style: Style) {
    let cell = &mut buffer[(x, y)];
    let joined = edge_arms(cell.symbol()) | arms;
    cell.set_symbol(edge_symbol(joined)).set_style(style);
}

/// Rows for each card in the rail. Every agent keeps its title row, and the
/// rest goes to details: the selected card first, as far as it fits, then the
/// others in order when all of theirs fits. Spare rows become gaps. Only with
/// more agents than rows is the list a window, which follows the selection.
/// Returns the first card shown, the rows of each shown card, and whether a
/// blank row separates them.
fn rail_rows(wanted: &[u16], selected: Option<usize>, height: u16) -> (usize, Vec<u16>, bool) {
    let space = height as usize;
    if wanted.len() > space {
        // The last row says how many are out of view.
        let shown = space.saturating_sub(1);
        let start = selected
            .map_or(0, |selected| (selected + 1).saturating_sub(shown))
            .min(wanted.len() - shown);
        return (start, vec![1; shown], false);
    }
    let mut rows = vec![1u16; wanted.len()];
    let mut spare = height - wanted.len() as u16;
    if let Some(selected) = selected {
        let extra = wanted[selected].saturating_sub(1).min(spare);
        rows[selected] += extra;
        spare -= extra;
    }
    for (index, wanted) in wanted.iter().enumerate() {
        let extra = wanted.saturating_sub(rows[index]);
        if extra <= spare {
            rows[index] += extra;
            spare -= extra;
        }
    }
    let gaps = spare as usize + 1 >= wanted.len();
    (0, rows, gaps)
}

/// The agents rail: every subagent, most urgent first, each with its name and
/// status. As room allows a card adds its activity, a blocked one its question
/// and options, and the selected one the tail of its screen.
fn render_rail(
    buffer: &mut Buffer,
    rect: Rect,
    board: &ClientBoardView,
    snapshot: &ClientShellSnapshot,
    palette: &Palette,
    hits: &mut Vec<(Rect, usize)>,
) {
    let edge = ratatui::style::Color::Reset;
    put(
        buffer,
        rect.x + 2,
        rect.y,
        rect.width.saturating_sub(4),
        " agents ",
        Style::default()
            .fg(palette.overlay1)
            .bg(edge)
            .add_modifier(Modifier::BOLD),
    );
    let inner = Rect::new(
        rect.x + 1,
        rect.y + 1,
        rect.width.saturating_sub(2),
        rect.height.saturating_sub(2),
    );
    if inner.width < 6 || inner.height == 0 {
        return;
    }
    let left = inner.x + 1;
    let width = inner.width.saturating_sub(2);
    let bottom = inner.bottom();
    let cards = rail_order(board, snapshot)
        .into_iter()
        .map(|index| card_for(board, snapshot, index))
        .collect::<Vec<_>>();
    // A question already shows what matters, so only other selected cards
    // add the tail of their screen.
    let preview_of = |card: &Card| {
        if card.index == board.selected && card.question.is_none() {
            board
                .previews
                .get(&card.pane_id)
                .map(|text| preview_lines(text))
                .unwrap_or_default()
        } else {
            Vec::new()
        }
    };
    let wanted = cards
        .iter()
        .map(|card| {
            let question = card
                .question
                .as_ref()
                .map_or(0, |question| question.options.len() + 1);
            (2 + question + preview_of(card).len().min(SELECTED_PREVIEW_ROWS)) as u16
        })
        .collect::<Vec<_>>();
    let selected_card = cards.iter().position(|card| card.index == board.selected);
    let (start, heights, gaps) = rail_rows(&wanted, selected_card, inner.height);
    let mut y = inner.y;
    for (card, rows) in cards[start..].iter().zip(&heights) {
        let selected = card.index == board.selected;
        let preview = preview_of(card);
        let end = (y + rows).min(bottom);
        let top = y;
        if selected {
            for row in top..end {
                put(
                    buffer,
                    inner.x,
                    row,
                    1,
                    "▌",
                    Style::default().fg(palette.accent),
                );
            }
        }
        // Title: number, icon, name, task, and the status pill on the right.
        let (pill, pill_style) = status_pill(board, &card.pane_id, card.status, palette);
        // In a narrow rail the name matters more than the pill's words, so
        // the pill falls back to its glyph and clock (`● 7s`).
        let name_room = |pill: &str| width.saturating_sub(width_of(pill) as u16 + 5);
        let pill = if name_room(&pill) < 16 {
            compact_pill(&pill)
        } else {
            pill
        };
        let pill_width = width_of(&pill) as u16;
        let right = left + width;
        let show_pill = width > pill_width + 12;
        let limit = if show_pill {
            right.saturating_sub(pill_width + 1)
        } else {
            right
        };
        let icon_color = card
            .status
            .map_or(palette.overlay0, |status| status_color(status, palette));
        let mut x = put(
            buffer,
            left,
            y,
            limit.saturating_sub(left),
            &format!("{} ", card.index + 1),
            Style::default().fg(palette.overlay0),
        );
        x = put(
            buffer,
            x,
            y,
            limit.saturating_sub(x),
            card.icon,
            Style::default().fg(icon_color),
        );
        x = put(buffer, x, y, limit.saturating_sub(x), " ", Style::default());
        x = put(
            buffer,
            x,
            y,
            limit.saturating_sub(x),
            &card.name,
            Style::default()
                .fg(palette.text)
                .add_modifier(Modifier::BOLD),
        );
        if let Some(task) = &card.task {
            put(
                buffer,
                x,
                y,
                limit.saturating_sub(x),
                &format!(" · {task}"),
                Style::default().fg(palette.overlay0),
            );
        }
        if show_pill {
            put(buffer, right - pill_width, y, pill_width, &pill, pill_style);
        }
        y += 1;
        // Second row: the question, or what the agent is doing.
        if let Some(question) = card.question.as_ref().filter(|_| y < end) {
            let prompt = question
                .prompt
                .as_deref()
                .unwrap_or("Waiting for your answer");
            put(
                buffer,
                left + 2,
                y,
                width.saturating_sub(2),
                prompt,
                Style::default()
                    .fg(palette.text)
                    .add_modifier(Modifier::BOLD),
            );
            y += 1;
            for (number, option) in question.options.iter().enumerate() {
                if y >= end {
                    break;
                }
                let x = put(
                    buffer,
                    left + 4,
                    y,
                    width.saturating_sub(4),
                    &format!("{} ", number + 1),
                    Style::default()
                        .fg(palette.accent)
                        .add_modifier(Modifier::BOLD),
                );
                put(
                    buffer,
                    x,
                    y,
                    right.saturating_sub(x),
                    option,
                    Style::default().fg(palette.subtext0),
                );
                y += 1;
            }
            if y < end {
                let hint = if selected {
                    format!("press 1-{} to answer", question.options.len())
                } else if board.selected > 0 {
                    "⇥ select to answer".to_owned()
                } else {
                    "⌃b ⇥ to answer".to_owned()
                };
                put(
                    buffer,
                    left + 4,
                    y,
                    width.saturating_sub(4),
                    &hint,
                    Style::default().fg(palette.overlay0),
                );
                y += 1;
            }
        } else if y < end {
            let activity = card.activity.as_deref().unwrap_or("starting…");
            put(
                buffer,
                left + 2,
                y,
                width.saturating_sub(2),
                activity,
                Style::default().fg(palette.subtext0),
            );
            y += 1;
        }
        // The selected card also shows the tail of its screen.
        let start = preview
            .len()
            .saturating_sub(SELECTED_PREVIEW_ROWS.min((end - y) as usize));
        for line in &preview[start..] {
            if y >= end {
                break;
            }
            draw_styled_line(
                buffer,
                left + 2,
                y,
                width.saturating_sub(2),
                line,
                Style::default().fg(palette.text),
            );
            y += 1;
        }
        hits.push((Rect::new(inner.x, top, inner.width, y - top), card.index));
        y += u16::from(gaps);
    }
    let hidden = cards.len() - heights.len();
    if hidden > 0 {
        put(
            buffer,
            left,
            bottom - 1,
            width,
            &format!("+{hidden} more · ⇥ to cycle"),
            Style::default().fg(palette.overlay0),
        );
    }
}

/// Recent status changes, newest first: `● asker needs you   ✓ quick-count finished`.
fn render_ticker(
    buffer: &mut Buffer,
    row: Rect,
    events: &[&BoardEvent],
    frame: usize,
    palette: &Palette,
) {
    use crate::api::schema::AgentStatus;
    if row.is_empty() {
        return;
    }
    let mut x = row.x + 1;
    for event in events.iter().rev() {
        let (glyph, verb, color) = match event.status {
            AgentStatus::Blocked => ("●", "needs you", palette.red),
            AgentStatus::Done => ("✓", "finished", palette.teal),
            AgentStatus::Working => (SPINNER[frame % SPINNER.len()], "started", palette.yellow),
            _ => continue,
        };
        let text = format!("{glyph} {} {verb}", event.name);
        // One space each side keeps the text off the border line.
        let end = x as usize + width_of(&text) + 2;
        if end > row.right().saturating_sub(1) as usize {
            break;
        }
        x = put(buffer, x, row.y, 1, " ", Style::default());
        x = put(
            buffer,
            x,
            row.y,
            row.right().saturating_sub(x),
            glyph,
            Style::default().fg(color),
        );
        x = put(
            buffer,
            x,
            row.y,
            row.right().saturating_sub(x),
            &format!(" {} ", event.name),
            Style::default().fg(palette.text),
        );
        x = put(
            buffer,
            x,
            row.y,
            row.right().saturating_sub(x),
            verb,
            Style::default().fg(color),
        );
        x = put(
            buffer,
            x,
            row.y,
            row.right().saturating_sub(x),
            " ",
            Style::default(),
        );
        // A bit of border between events.
        x += 1;
    }
}

/// `╭─ 1  ✳ headline ───────── ⠹ working 2m ─╮` over the agent's own screen,
/// in its own colors, newest line at the bottom. A live box only gets its
/// title, since the streamed surface fills it.
#[allow(clippy::too_many_arguments)]
fn render_box(
    buffer: &mut Buffer,
    rect: Rect,
    index: usize,
    board: &ClientBoardView,
    snapshot: &ClientShellSnapshot,
    pane_id: &str,
    palette: &Palette,
    live: bool,
) {
    let selected = index == board.selected;
    let (icon, headline, status) = box_identity(snapshot, pane_id);
    // The terminal's own background, so build reads as part of it.
    let bg = ratatui::style::Color::Reset;
    let rect = rect.intersection(buffer.area);
    if rect.width < 2 || rect.height < 2 {
        return;
    }

    // Title row inside the top border.
    let (pill, pill_style) = status_pill(board, pane_id, status, palette);
    let pill_width = width_of(&pill) as u16 + 2;
    let title_y = rect.y;
    let edge = ratatui::style::Color::Reset;
    let title_right = rect.right().saturating_sub(2);
    let badge = format!(" {} ", index + 1);
    let badge_style = if selected {
        Style::default()
            .fg(palette.accent_foreground())
            .bg(palette.accent)
            .add_modifier(Modifier::BOLD)
    } else {
        Style::default().fg(palette.overlay1).bg(edge)
    };
    let after_badge = rect.x + 2 + width_of(&badge) as u16;
    let show_pill = title_right.saturating_sub(after_badge) > pill_width + 12;
    let limit = if show_pill {
        title_right.saturating_sub(pill_width + 1)
    } else {
        title_right
    };
    let icon_color = status.map_or(palette.overlay0, |status| status_color(status, palette));
    let name_style = Style::default()
        .fg(if selected {
            palette.text
        } else {
            palette.subtext0
        })
        .bg(edge)
        .add_modifier(Modifier::BOLD);
    let gap = Style::default().bg(edge);
    let mut x = put(
        buffer,
        rect.x + 2,
        title_y,
        limit.saturating_sub(rect.x + 2),
        &badge,
        badge_style,
    );
    x = put(buffer, x, title_y, limit.saturating_sub(x), " ", gap);
    x = put(
        buffer,
        x,
        title_y,
        limit.saturating_sub(x),
        icon,
        Style::default().fg(icon_color).bg(edge),
    );
    x = put(buffer, x, title_y, limit.saturating_sub(x), " ", gap);
    x = put(
        buffer,
        x,
        title_y,
        limit.saturating_sub(x + 1),
        &headline,
        name_style,
    );
    put(buffer, x, title_y, limit.saturating_sub(x), " ", gap);
    if show_pill {
        let x = put(
            buffer,
            title_right.saturating_sub(pill_width),
            title_y,
            1,
            " ",
            gap,
        );
        let x = put(
            buffer,
            x,
            title_y,
            pill_width - 2,
            &pill,
            pill_style.bg(edge),
        );
        put(buffer, x, title_y, 1, " ", gap);
    }

    // Content: the pane's own screen, padded one column each side.
    let content = master_content(rect);
    if live || content.is_empty() {
        return;
    }
    let base = Style::default().fg(palette.text).bg(bg);
    let lines = board
        .previews
        .get(pane_id)
        .map(|text| preview_lines(text))
        .unwrap_or_default();
    if lines.is_empty() {
        let waiting = if board.previews.contains_key(pane_id) {
            "blank screen"
        } else {
            "connecting…"
        };
        let x = content.x + content.width.saturating_sub(width_of(waiting) as u16) / 2;
        let y = content.y + content.height / 2;
        put(
            buffer,
            x,
            y,
            content.right().saturating_sub(x),
            waiting,
            Style::default().fg(palette.overlay0).bg(bg),
        );
        return;
    }
    // A screen polled at another size wraps here until the live one arrives.
    let lines = lines
        .iter()
        .flat_map(|line| wrap_line(line, content.width as usize))
        .collect::<Vec<_>>();
    let rows = content.height as usize;
    let start = lines.len().saturating_sub(rows);
    let shown = &lines[start..];
    let first_row = content.y + (rows - shown.len()) as u16;
    for (row, line) in shown.iter().enumerate() {
        draw_styled_line(
            buffer,
            content.x,
            first_row + row as u16,
            content.width,
            line,
            base,
        );
    }
}

/// One screen row: its plain text, for detection, and its styled runs.
#[derive(Debug, Default)]
struct StyledLine {
    plain: String,
    spans: Vec<(String, Style)>,
}

/// Parses an ANSI screen dump into styled rows. Only SGR styling is kept.
/// Other escape sequences and control characters are dropped, tabs become
/// spaces, and backgrounds are kept so message bubbles still read as such.
fn parse_ansi(text: &str) -> Vec<StyledLine> {
    let mut lines = Vec::new();
    let mut line = StyledLine::default();
    let mut style = Style::default();
    let mut run = String::new();
    let mut width = 0usize;
    let mut chars = text.chars().peekable();
    let flush = |line: &mut StyledLine, run: &mut String, style: Style| {
        if !run.is_empty() {
            line.spans.push((std::mem::take(run), style));
        }
    };
    while let Some(ch) = chars.next() {
        match ch {
            '\n' => {
                flush(&mut line, &mut run, style);
                lines.push(std::mem::take(&mut line));
                width = 0;
            }
            '\u{1b}' => match chars.peek() {
                Some('[') => {
                    chars.next();
                    let mut params = String::new();
                    let mut final_byte = None;
                    for next in chars.by_ref() {
                        if ('\u{40}'..='\u{7e}').contains(&next) {
                            final_byte = Some(next);
                            break;
                        }
                        params.push(next);
                    }
                    if final_byte == Some('m') {
                        flush(&mut line, &mut run, style);
                        style = apply_sgr(style, &params);
                    }
                }
                Some(']') => {
                    chars.next();
                    while let Some(next) = chars.next() {
                        if next == '\u{7}' {
                            break;
                        }
                        if next == '\u{1b}' && chars.peek() == Some(&'\\') {
                            chars.next();
                            break;
                        }
                    }
                }
                Some(_) => {
                    chars.next();
                }
                None => {}
            },
            '\t' => {
                let pad = 4 - width % 4;
                run.extend(std::iter::repeat_n(' ', pad));
                line.plain.extend(std::iter::repeat_n(' ', pad));
                width += pad;
            }
            ch if ch.is_control() => {}
            ch => {
                run.push(ch);
                line.plain.push(ch);
                width += unicode_width::UnicodeWidthChar::width(ch).unwrap_or(0);
            }
        }
    }
    flush(&mut line, &mut run, style);
    if !line.plain.is_empty() || !line.spans.is_empty() {
        lines.push(line);
    }
    lines
}

fn apply_sgr(style: Style, params: &str) -> Style {
    use ratatui::style::Color;
    let codes = params
        .split([';', ':'])
        .map(|code| code.parse::<u16>().ok())
        .collect::<Vec<_>>();
    let mut style = style;
    let mut index = 0;
    if codes.iter().all(Option::is_none) {
        return Style::default();
    }
    let color_at = |index: &mut usize| -> Option<Color> {
        match codes.get(*index + 1).copied().flatten() {
            Some(5) => {
                let color = codes
                    .get(*index + 2)
                    .copied()
                    .flatten()
                    .map(|n| Color::Indexed(n as u8));
                *index += 2;
                color
            }
            Some(2) => {
                // Accept both 38;2;r;g;b and the colon form 38:2::r:g:b.
                let rest = &codes[*index + 2..];
                let values = rest.iter().copied().flatten().take(3).collect::<Vec<_>>();
                let skip = if rest.first().is_some_and(Option::is_none) {
                    4
                } else {
                    3
                };
                *index += 1 + skip;
                (values.len() == 3)
                    .then(|| Color::Rgb(values[0] as u8, values[1] as u8, values[2] as u8))
            }
            _ => None,
        }
    };
    while index < codes.len() {
        match codes[index] {
            Some(0) | None => style = Style::default(),
            Some(1) => style = style.add_modifier(Modifier::BOLD),
            Some(2) => style = style.add_modifier(Modifier::DIM),
            Some(3) => style = style.add_modifier(Modifier::ITALIC),
            Some(4) => style = style.add_modifier(Modifier::UNDERLINED),
            Some(7) => style = style.add_modifier(Modifier::REVERSED),
            Some(9) => style = style.add_modifier(Modifier::CROSSED_OUT),
            Some(22) => style = style.remove_modifier(Modifier::BOLD | Modifier::DIM),
            Some(23) => style = style.remove_modifier(Modifier::ITALIC),
            Some(24) => style = style.remove_modifier(Modifier::UNDERLINED),
            Some(27) => style = style.remove_modifier(Modifier::REVERSED),
            Some(29) => style = style.remove_modifier(Modifier::CROSSED_OUT),
            Some(code @ 30..=37) => style.fg = Some(Color::Indexed((code - 30) as u8)),
            Some(code @ 90..=97) => style.fg = Some(Color::Indexed((code - 90 + 8) as u8)),
            Some(code @ 40..=47) => style.bg = Some(Color::Indexed((code - 40) as u8)),
            Some(code @ 100..=107) => style.bg = Some(Color::Indexed((code - 100 + 8) as u8)),
            Some(38) => style.fg = color_at(&mut index).or(style.fg),
            Some(48) => style.bg = color_at(&mut index).or(style.bg),
            Some(39) => style.fg = None,
            Some(49) => style.bg = None,
            Some(_) => {}
        }
        index += 1;
    }
    style
}

/// The screen as styled rows, minus trailing blank rows and the agent's own
/// input box and footer, so the box shows the work.
fn preview_lines(text: &str) -> Vec<StyledLine> {
    let mut lines = parse_ansi(text);
    let plain = lines
        .iter()
        .map(|line| line.plain.trim_end())
        .collect::<Vec<_>>();
    if let Some(cut) = input_box_start(&plain) {
        lines.truncate(cut);
    }
    while lines
        .last()
        .is_some_and(|line| line.plain.trim().is_empty())
    {
        lines.pop();
    }
    lines
}

/// Breaks one row into rows of at most `width` columns, keeping its styles.
fn wrap_line(line: &StyledLine, width: usize) -> Vec<StyledLine> {
    let mut rows = vec![StyledLine::default()];
    let mut used = 0usize;
    let width = width.max(1);
    // Padding past the last word is not text, so it starts no new row.
    let mut left = line.plain.trim_end().chars().count();
    for (text, style) in &line.spans {
        let mut run = String::new();
        for ch in text.chars() {
            if left == 0 {
                break;
            }
            left -= 1;
            let ch_width = unicode_width::UnicodeWidthChar::width(ch).unwrap_or(0);
            if used + ch_width > width && used > 0 {
                if let Some(row) = rows.last_mut() {
                    if !run.is_empty() {
                        row.spans.push((std::mem::take(&mut run), *style));
                    }
                }
                rows.push(StyledLine::default());
                used = 0;
            }
            if let Some(row) = rows.last_mut() {
                row.plain.push(ch);
            }
            run.push(ch);
            used += ch_width;
        }
        if let Some(row) = rows.last_mut() {
            if !run.is_empty() {
                row.spans.push((run, *style));
            }
        }
    }
    rows
}

/// Draws styled runs over `base`, cut to `max_width` with a trailing `…`.
fn draw_styled_line(
    buffer: &mut Buffer,
    x: u16,
    y: u16,
    max_width: u16,
    line: &StyledLine,
    base: Style,
) {
    let max_width = max_width as usize;
    let total = width_of(&line.plain);
    let budget = if total > max_width {
        max_width.saturating_sub(1)
    } else {
        max_width
    };
    let mut used = 0usize;
    let mut cursor = x;
    'runs: for (text, style) in &line.spans {
        let style = base.patch(*style);
        for ch in text.chars() {
            let ch_width = unicode_width::UnicodeWidthChar::width(ch).unwrap_or(0);
            if used + ch_width > budget {
                break 'runs;
            }
            let mut encoded = [0u8; 4];
            let (end, _) = buffer.set_stringn(
                cursor,
                y,
                ch.encode_utf8(&mut encoded),
                ch_width.max(1),
                style,
            );
            cursor = end;
            used += ch_width;
        }
    }
    if total > max_width && max_width > 0 {
        buffer.set_stringn(cursor, y, "…", 1, base.fg(base.fg.unwrap_or_default()));
    }
}

/// Header shown while zoomed into a pane: the way back, then who this is.
pub(super) fn render_zoom_header(
    buffer: &mut Buffer,
    row: Rect,
    snapshot: &ClientShellSnapshot,
    palette: &Palette,
    hits: &mut ShellHitMap,
) {
    if row.is_empty() {
        return;
    }
    // The terminal's own background, so build reads as part of it.
    let bg = ratatui::style::Color::Reset;
    for x in row.x..row.right() {
        buffer[(x, row.y)]
            .set_symbol(" ")
            .set_style(Style::default().bg(bg));
    }
    let key = Style::default()
        .fg(palette.accent)
        .bg(bg)
        .add_modifier(Modifier::BOLD);
    let end = put(buffer, row.x, row.y, row.width, " ‹ board ", key);
    hits.board_return = Rect::new(row.x, row.y, end - row.x, 1);
    let mut x = put(
        buffer,
        end,
        row.y,
        row.right().saturating_sub(end),
        "│ ",
        Style::default().fg(palette.surface1).bg(bg),
    );
    if let Some(pane_id) = snapshot.focused_pane_id.as_deref() {
        let (icon, headline, status) = box_identity(snapshot, pane_id);
        let icon_color = status.map_or(palette.overlay0, |status| status_color(status, palette));
        x = put(
            buffer,
            x,
            row.y,
            row.right().saturating_sub(x),
            icon,
            Style::default().fg(icon_color).bg(bg),
        );
        x = put(
            buffer,
            x,
            row.y,
            row.right().saturating_sub(x),
            " ",
            Style::default().bg(bg),
        );
        x = put(
            buffer,
            x,
            row.y,
            row.right().saturating_sub(x),
            &headline,
            Style::default()
                .fg(palette.text)
                .bg(bg)
                .add_modifier(Modifier::BOLD),
        );
    }
    let hint = "⌃b space board ";
    if (x as usize) + width_of(hint) + 3 <= row.right() as usize {
        let hint_x = row.right() - width_of(hint) as u16;
        put(
            buffer,
            hint_x,
            row.y,
            width_of(hint) as u16,
            hint,
            Style::default().fg(palette.overlay0).bg(bg),
        );
    }
}

/// Claude Code draws its prompt as a `❯` line under a full width rule, or in
/// older versions as `│ >` inside a `╭─` box. Everything from that rule down
/// is input box and footer. Returns None when no such box is found, or when
/// cutting would leave nothing to show.
fn input_box_start(lines: &[&str]) -> Option<usize> {
    let is_rule = |line: &str| {
        let line = line.trim();
        line.chars().count() >= 10 && line.chars().all(|ch| ch == '─')
    };
    (1..lines.len())
        .rev()
        .find(|&index| {
            let line = lines[index].trim_start();
            let above = lines[index - 1];
            (line.starts_with('❯') && is_rule(above))
                || ((line.starts_with("│ >") || line.starts_with("│ ❯"))
                    && above.trim_start().starts_with("╭─"))
        })
        .map(|index| index - 1)
        .filter(|&cut| lines[..cut].iter().any(|line| !line.trim().is_empty()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::input::TerminalKey;
    use crossterm::event::KeyModifiers;

    const HEADLINES: &[&str] = &[
        "",
        "x",
        "Refactor auth middleware onto the new session API and migrate every caller in one pass so nothing drifts",
        "修复认证中间件的会话令牌轮换问题修复认证中间件的会话令牌轮换问题",
        "🚀 deploy the 🚀 thing",
        "tab\there\u{1b}[31m escape\u{7} bell\nnewline\rreturn",
    ];

    fn previews() -> Vec<Option<String>> {
        vec![
            None,
            Some(String::new()),
            Some("short".into()),
            Some("w".repeat(500)),
            Some("\tindented\twith\ttabs\n\u{1b}[1mbold\u{1b}[0m\r\ncarriage".into()),
            Some("界".repeat(90) + "\n" + &"é".repeat(90)),
            Some((0..200).map(|n| format!("line {n}\n")).collect()),
        ]
    }

    fn subagent(index: usize, headline: &str) -> crate::protocol::ClientShellAgent {
        crate::protocol::ClientShellAgent {
            pane_id: format!("sub_{index}"),
            workspace_id: "ws_1".into(),
            tab_id: format!("tab_sub_{index}"),
            name: None,
            display_agent: None,
            agent: Some(
                if index.is_multiple_of(2) {
                    "claude"
                } else {
                    "codex"
                }
                .into(),
            ),
            title: Some(headline.into()),
            terminal_title: None,
            terminal_title_stripped: None,
            agent_status: [
                crate::api::schema::AgentStatus::Working,
                crate::api::schema::AgentStatus::Blocked,
                crate::api::schema::AgentStatus::Done,
                crate::api::schema::AgentStatus::Idle,
            ][index % 4],
            state_change_seq: index as u64,
            state_labels: Vec::new(),
            tokens: Vec::new(),
            focused: false,
        }
    }

    /// Master plus `count` subagents, each in its own tab, as build lays out.
    fn snapshot_with(count: usize, headline: &str) -> ClientShellSnapshot {
        let mut snapshot = super::super::tests::snapshot();
        for index in 0..count {
            snapshot.tabs.push(crate::protocol::ClientShellTab {
                tab_id: format!("tab_sub_{index}"),
                workspace_id: "ws_1".into(),
                number: index + 2,
                label: format!("{}", index + 2),
                custom_label: false,
                zoomed: false,
                focused: false,
                agent_status: crate::api::schema::AgentStatus::Idle,
            });
            snapshot.panes.push(crate::protocol::ClientShellPane {
                pane_id: format!("sub_{index}"),
                workspace_id: "ws_1".into(),
                tab_id: format!("tab_sub_{index}"),
                label: None,
                cwd: None,
                foreground_cwd: None,
                focused: false,
                right_click_passthrough: false,
            });
        }
        snapshot.agents = (0..count).map(|index| subagent(index, headline)).collect();
        snapshot
    }

    fn board_state(count: usize) -> ClientShellState {
        let mut state = ClientShellState::new(ClientShellConfig::from_config(
            &crate::config::Config::default(),
        ));
        state.board = true;
        state.set_snapshot(Box::new(snapshot_with(count, "task")));
        state.set_pane_surface(super::super::tests::surface());
        state.compose(120, 30).expect("frame");
        let mut outcome = ClientShellInput::default();
        state.tick_board(std::time::Instant::now(), &mut outcome);
        state.compose(120, 30).expect("board frame");
        state
    }

    fn press(state: &mut ClientShellState, code: KeyCode) -> ClientShellInput {
        state.handle_raw_events(vec![RawInputEvent::Key(TerminalKey::new(
            code,
            KeyModifiers::empty(),
        ))])
    }

    fn sent_methods(outcome: &ClientShellInput) -> Vec<&crate::api::schema::Method> {
        outcome
            .actions
            .iter()
            .filter_map(|action| match action {
                ClientShellAction::Endpoint { request, .. } => Some(&request.method),
                _ => None,
            })
            .collect()
    }

    fn board(state: &ClientShellState) -> &ClientBoardView {
        assert!(state.board_shown(), "board should be on screen");
        &state.board_view
    }

    /// Content must never overwrite a box border, spill into the padding
    /// column, leak control characters, or leave the screen.
    fn assert_layout(buffer: &Buffer, boxes: &[Rect], context: &str) {
        let area = buffer.area;
        for y in area.y..area.bottom() {
            for x in area.x..area.right() {
                let symbol = buffer[(x, y)].symbol();
                assert!(
                    !symbol.chars().any(char::is_control),
                    "{context}: control char {symbol:?} at ({x},{y})"
                );
            }
        }
        const CORNERS: &[&str] = &["╭", "╮", "╰", "╯", "├", "┤", "┬", "┴", "┼"];
        const VERTICAL: &[&str] = &["│", "├", "┤", "┼"];
        for (index, rect) in boxes.iter().enumerate() {
            assert!(
                rect.right() <= area.right() && rect.bottom() <= area.bottom(),
                "{context}: box {index} {rect:?} leaves {area:?}"
            );
            for other in &boxes[index + 1..] {
                let shared = rect.intersection(*other);
                assert!(
                    shared.is_empty() || shared.width == 1 || shared.height == 1,
                    "{context}: boxes overlap past a shared border: {shared:?}"
                );
            }
            let (left, right, top, bottom) = (rect.x, rect.right() - 1, rect.y, rect.bottom() - 1);
            for (x, y) in [(left, top), (right, top), (left, bottom), (right, bottom)] {
                let symbol = buffer[(x, y)].symbol();
                assert!(
                    CORNERS.contains(&symbol),
                    "{context}: corner of box {index} at ({x},{y}) is {symbol:?}"
                );
            }
            for y in top + 1..bottom {
                for x in [left, right] {
                    let symbol = buffer[(x, y)].symbol();
                    assert!(
                        VERTICAL.contains(&symbol),
                        "{context}: edge of box {index} at ({x},{y}) is {symbol:?}"
                    );
                }
                assert_eq!(
                    buffer[(right - 1, y)].symbol(),
                    " ",
                    "{context}: padding column of box {index} row {y}"
                );
            }
            assert!(
                matches!(buffer[(right - 1, top)].symbol(), "─" | " "),
                "{context}: title of box {index} ran into its corner"
            );
        }
    }

    #[test]
    fn board_layout_holds_for_every_size_count_and_data_shape() {
        use crate::api::schema::AgentStatus;
        let palette = ClientShellConfig::from_config(&crate::config::Config::default()).palette;
        let sizes = [(10, 4), (30, 10), (60, 20), (80, 24), (130, 34), (220, 60)];
        let previews = previews();
        let now = std::time::Instant::now();
        for (cols, rows) in sizes {
            for count in [0usize, 1, 2, 4, 8, 12] {
                for (variant, headline) in HEADLINES.iter().enumerate() {
                    let snapshot = snapshot_with(count, headline);
                    let mut pane_ids = vec!["pane_1".to_owned()];
                    pane_ids.extend((0..count).map(|index| format!("sub_{index}")));
                    let mut board = ClientBoardView {
                        selected: variant % pane_ids.len(),
                        now: Some(now),
                        ..ClientBoardView::default()
                    };
                    if variant % 2 == 1 {
                        board.events.push(BoardEvent {
                            name: (*headline).to_owned(),
                            status: AgentStatus::Blocked,
                            at: now,
                        });
                    }
                    for (index, pane_id) in pane_ids.iter().enumerate() {
                        if let Some(text) = &previews[(index + variant) % previews.len()] {
                            board.previews.insert(pane_id.clone(), text.clone());
                        }
                    }
                    board.pane_ids = pane_ids;
                    let area = Rect::new(0, 0, cols, rows);
                    let mut buffer = Buffer::empty(area);
                    let layout = board_layout(area, count);
                    let live = variant % 3 == 2;
                    render_board(
                        &mut buffer,
                        &layout,
                        &board,
                        &snapshot,
                        &palette,
                        variant % 2 == 0,
                        live,
                    );
                    let content = master_content(layout.master);
                    assert!(
                        content.is_empty() || content.intersection(layout.master) == content,
                        "master's terminal stays inside its box: {content:?}"
                    );
                    let context = format!("{cols}x{rows} subagents={count} headline={variant}");
                    let boxes = [layout.master, layout.rail]
                        .into_iter()
                        .filter(|rect| rect.width >= 2 && rect.height >= 2)
                        .collect::<Vec<_>>();
                    assert_layout(&buffer, &boxes, &context);
                }
            }
        }
    }

    #[test]
    fn master_takes_the_screen_and_the_rail_shares_its_border() {
        let area = Rect::new(0, 0, 130, 34);
        let alone = board_layout(area, 0);
        assert_eq!(alone.master.width, 130, "flush to both edges");
        assert!(alone.rail.is_empty());
        assert_eq!(
            (alone.master.y, alone.master.bottom()),
            (1, 34),
            "master runs from under the header to the last row"
        );
        let wide = board_layout(area, 3);
        assert_eq!(wide.rail.x + 1, wide.master.right(), "rail beside master");
        assert!(
            wide.master.width > wide.rail.width * 2,
            "master gets most of it"
        );
        let narrow = board_layout(Rect::new(0, 0, 80, 40), 3);
        assert_eq!(
            narrow.rail.y + 1,
            narrow.master.bottom(),
            "rail below master"
        );
        assert_eq!(
            (
                wide.master.bottom(),
                wide.rail.bottom(),
                narrow.rail.bottom()
            ),
            (34, 34, 40),
            "nothing is left empty under the boxes"
        );
        assert_eq!(
            (wide.ticker.y, wide.ticker.x > wide.rail.x),
            (33, true),
            "the ticker sits on the rail's bottom border"
        );
    }

    /// The screens from a real run: Claude Code working, done, and waiting
    /// on a question, plus a Codex permission prompt.
    #[test]
    fn activity_and_questions_come_from_the_agent_screen() {
        use crate::api::schema::AgentStatus;
        let working = [
            "⏺ Update(src/auth/session_guard.rs)",
            "  ⎿  +42 -17 across 3 files",
            "",
            "✻ Refactoring… (48s · ↓ 2.1k tokens)",
        ];
        assert_eq!(
            activity_line(&working, Some(AgentStatus::Working)).as_deref(),
            Some("Refactoring…")
        );
        let done = [
            "❯ Read-only task in ~/Personal/build: count lines",
            "  Read 1 file",
            "● src/client/shell/board.rs has 1,894 lines.",
            "",
            "✻ Cogitated for 4s · done 6:49 PM",
        ];
        assert_eq!(
            activity_line(&done, Some(AgentStatus::Done)).as_deref(),
            Some("src/client/shell/board.rs has 1,894 lines.")
        );
        let asker = [
            "☐ File",
            "",
            "Which file should I summarize?",
            "",
            "❯ 1. Board.rs",
            "     src/client/shell/board.rs, the board main screen",
            "  2. Peek history",
            "     The peek history file or feature",
            "  3. Agent skill",
            "     skills/build/SKILL.md, the skill agents read via build --skill",
            "  4. Type something.",
            "────────────────────────",
            "  5. Chat about this",
            "",
            "Enter to select · ↑/↓ to navigate · Esc to cancel",
        ];
        let question = detect_question(&asker).expect("question");
        assert_eq!(
            question.prompt.as_deref(),
            Some("Which file should I summarize?")
        );
        assert_eq!(
            question.options,
            vec![
                "Board.rs",
                "Peek history",
                "Agent skill",
                "Type something.",
                "Chat about this"
            ]
        );
        let codex = [
            "• Running cleanup step",
            "",
            "  Allow command?",
            "  rm -rf build/",
            "  1. Yes",
            "  2. No",
        ];
        let question = detect_question(&codex).expect("codex question");
        assert_eq!(question.prompt.as_deref(), Some("rm -rf build/"));
        assert_eq!(question.options, vec!["Yes", "No"]);
        assert_eq!(detect_question(&["1. only one option"]), None);
        assert_eq!(
            detect_question(&["2. Peek", "3. Skill"]),
            None,
            "must count from 1"
        );
    }

    #[test]
    fn rail_puts_blocked_agents_first_and_keeps_finished_ones_in_view() {
        use crate::api::schema::AgentStatus;
        let mut snapshot = snapshot_with(4, "task");
        let statuses = [
            AgentStatus::Done,
            AgentStatus::Working,
            AgentStatus::Blocked,
            AgentStatus::Idle,
        ];
        for (agent, status) in snapshot.agents.iter_mut().zip(statuses) {
            agent.agent_status = status;
        }
        let board = ClientBoardView {
            pane_ids: ["pane_1", "sub_0", "sub_1", "sub_2", "sub_3"]
                .map(String::from)
                .to_vec(),
            ..ClientBoardView::default()
        };
        assert_eq!(rail_order(&board, &snapshot), vec![3, 2, 1, 4]);

        let palette = ClientShellConfig::from_config(&crate::config::Config::default()).palette;
        let mut buffer = Buffer::empty(Rect::new(0, 0, 130, 34));
        let layout = board_layout(buffer.area, 4);
        render_board(
            &mut buffer,
            &layout,
            &board,
            &snapshot,
            &palette,
            false,
            false,
        );
        let text = (0..34)
            .map(|y| {
                (0..130)
                    .map(|x| buffer[(x, y)].symbol().to_owned())
                    .collect::<String>()
            })
            .collect::<Vec<_>>()
            .join("\n");
        for name in ["2 ✳", "3 ⬢", "4 ✳", "5 ⬢"] {
            assert!(text.contains(name), "{name} is missing:\n{text}");
        }
        assert!(text.contains("✓ done") && text.contains("idle"), "{text}");
        assert!(!text.contains("finished"), "nothing folds: {text}");
    }

    /// Every agent has a row and can be clicked, whatever it is doing,
    /// whichever card is selected and however much the others have to say.
    #[test]
    fn every_agent_is_on_screen_at_all_times() {
        let palette = ClientShellConfig::from_config(&crate::config::Config::default()).palette;
        let question = "Pick one\n❯ 1. A\n  2. B\n  3. C\n  4. D\n  5. E\n";
        let long = (0..50).map(|n| format!("line {n}\n")).collect::<String>();
        for (cols, rows) in [(80, 24), (90, 24), (120, 30), (200, 60)] {
            for count in [1usize, 3, 6, 9] {
                let snapshot = snapshot_with(count, "task");
                for selected in 0..=count {
                    let mut board = ClientBoardView {
                        selected,
                        pane_ids: std::iter::once("pane_1".to_owned())
                            .chain((0..count).map(|index| format!("sub_{index}")))
                            .collect(),
                        ..ClientBoardView::default()
                    };
                    for index in 0..count {
                        let text = if index % 4 == 1 { question } else { &long };
                        board.previews.insert(format!("sub_{index}"), text.into());
                    }
                    let area = Rect::new(0, 0, cols, rows);
                    let layout = board_layout(area, count);
                    let mut buffer = Buffer::empty(area);
                    let boxes = render_board(
                        &mut buffer,
                        &layout,
                        &board,
                        &snapshot,
                        &palette,
                        false,
                        true,
                    );
                    let context = format!("{cols}x{rows} {count} agents, {selected} selected");
                    for index in 1..=count {
                        let (rect, _) = boxes
                            .iter()
                            .find(|(_, hit)| *hit == index)
                            .unwrap_or_else(|| panic!("{context}: agent {index} is missing"));
                        let title = (rect.x..rect.right())
                            .map(|x| buffer[(x, rect.y)].symbol())
                            .collect::<String>();
                        assert!(
                            title.contains(&format!("{} ", index + 1)),
                            "{context}: {title:?}"
                        );
                    }
                    for (at, (rect, _)) in boxes.iter().enumerate().skip(1) {
                        assert!(
                            rect.bottom() < layout.rail.bottom(),
                            "{context}: card {at} leaves the rail"
                        );
                        for (other, _) in &boxes[at + 1..] {
                            assert!(
                                rect.intersection(*other).is_empty(),
                                "{context}: cards overlap"
                            );
                        }
                    }
                }
            }
        }
    }

    #[test]
    fn rail_rows_keep_every_agent_and_only_then_add_details() {
        assert_eq!(
            rail_rows(&[8, 2, 2], None, 20),
            (0, vec![8, 2, 2], true),
            "room for all"
        );
        assert_eq!(
            rail_rows(&[8, 2, 2], None, 6),
            (0, vec![1, 2, 2], false),
            "a question that does not fit whole waits"
        );
        assert_eq!(
            rail_rows(&[8, 2, 2], Some(0), 6),
            (0, vec![4, 1, 1], false),
            "the selected card comes first"
        );
        assert_eq!(rail_rows(&[2; 4], None, 4), (0, vec![1; 4], false));
        // More agents than rows: the window follows the selection.
        assert_eq!(rail_rows(&[2; 9], None, 4), (0, vec![1; 3], false));
        assert_eq!(rail_rows(&[2; 9], Some(5), 4), (3, vec![1; 3], false));
        assert_eq!(rail_rows(&[2; 9], Some(8), 4), (6, vec![1; 3], false));
        assert_eq!(rail_rows(&[2; 2], None, 1), (0, vec![], false));
    }

    #[test]
    fn numbers_answer_the_selected_agents_question() {
        use crate::api::schema::AgentStatus;
        let mut state = board_state(1);
        if let Some(snapshot) = state.snapshot.as_deref() {
            let mut snapshot = snapshot.clone();
            snapshot.agents[0].agent_status = AgentStatus::Blocked;
            state.set_snapshot(Box::new(snapshot));
        }
        state.board_view.previews.insert(
            "sub_0".into(),
            "Which file?\n❯ 1. Board.rs\n  2. Peek history\n  3. Agent skill\n".into(),
        );
        let outcome = press(&mut state, KeyCode::Char('2'));
        assert!(sent_methods(&outcome).is_empty());
        assert_eq!(
            typed_into(&outcome),
            vec!["pane_1"],
            "with the keys on master a digit is typing"
        );
        press_prefix(&mut state, KeyCode::Tab);
        assert_eq!(
            board(&state).selected,
            1,
            "the blocked agent is one tab away"
        );
        let outcome = press(&mut state, KeyCode::Char('2'));
        assert!(matches!(
            sent_methods(&outcome)[..],
            [crate::api::schema::Method::PaneSendText(params)]
                if params.pane_id == "sub_0" && params.text == "2"
        ));
        let outcome = press(&mut state, KeyCode::Char('7'));
        assert!(sent_methods(&outcome).is_empty(), "no option 7");
        assert!(typed_into(&outcome).is_empty(), "and no stray 7 in master");
    }

    #[test]
    fn ticker_reports_transitions_but_not_first_sightings() {
        use crate::api::schema::AgentStatus;
        let mut state = board_state(1);
        assert!(board(&state).events.is_empty(), "first sight is not news");
        let mut snapshot = state.snapshot.as_deref().expect("snapshot").clone();
        // The client reports a seen completion as idle.
        snapshot.agents[0].agent_status = AgentStatus::Idle;
        snapshot.agents[0].name = Some("quick-count".into());
        state.set_snapshot(Box::new(snapshot));
        let mut outcome = ClientShellInput::default();
        let later = std::time::Instant::now() + POLL_INTERVAL * 2;
        state.tick_board(later, &mut outcome);
        let events = &board(&state).events;
        assert_eq!(events.len(), 1);
        assert_eq!(events[0].name, "quick-count");
        assert_eq!(events[0].status, AgentStatus::Done);
    }

    #[test]
    fn ticker_news_sits_on_the_rails_border_without_resizing_master() {
        let mut state = board_state(2);
        let size = state.surface_size(120, 30);
        state.board_view.events.push(BoardEvent {
            name: "asker".into(),
            status: crate::api::schema::AgentStatus::Blocked,
            at: std::time::Instant::now(),
        });
        assert_eq!(state.surface_size(120, 30), size);
        let frame = state.compose(120, 30).expect("frame");
        let buffer = frame.to_ratatui_buffer().expect("buffer");
        let last = (0..120)
            .map(|x| buffer[(x, 29)].symbol())
            .collect::<String>();
        assert!(last.contains("─ ● asker needs you ─"), "{last:?}");
        assert!(last.starts_with('╰') && last.ends_with('╯'), "{last:?}");
    }

    /// Overlays dim the screen behind them, which once grayed out the whole
    /// board. Nothing the board draws itself may carry that dim.
    #[test]
    fn the_composed_board_is_never_dimmed() {
        let mut state = board_state(3);
        let frame = state.compose(120, 30).expect("board frame");
        let buffer = frame.to_ratatui_buffer().expect("board buffer");
        for y in 0..30 {
            for x in 0..120 {
                let cell = &buffer[(x, y)];
                assert!(
                    !cell.modifier.contains(Modifier::DIM),
                    "cell ({x},{y}) {:?} is dimmed",
                    cell.symbol()
                );
            }
        }
    }

    /// Every pane that got terminal input, in order.
    fn typed_into(outcome: &ClientShellInput) -> Vec<&str> {
        outcome
            .requests
            .iter()
            .filter_map(|request| match request {
                ClientMessage::ClientShellPaneInput { pane_id, .. } => Some(pane_id.as_str()),
                _ => None,
            })
            .collect()
    }

    fn press_prefix(state: &mut ClientShellState, code: KeyCode) -> ClientShellInput {
        state.handle_raw_events(crate::raw_input::parse_framed_input(b"\x02"));
        press(state, code)
    }

    /// The server moves this client's focus.
    fn focus(state: &mut ClientShellState, pane_id: &str) {
        let mut snapshot = state.snapshot.as_deref().expect("snapshot").clone();
        let tab_id = snapshot
            .panes
            .iter()
            .find(|pane| pane.pane_id == pane_id)
            .map(|pane| pane.tab_id.clone());
        snapshot.focused_pane_id = Some(pane_id.to_owned());
        snapshot.focused_tab_id = tab_id;
        snapshot.revision += 1;
        let mut surface = super::super::tests::surface();
        surface.projection_revision = snapshot.revision;
        surface.panes[0].pane_id = pane_id.to_owned();
        state.set_snapshot(Box::new(snapshot));
        state.set_pane_surface(surface);
    }

    fn focused_by(outcome: &ClientShellInput) -> Vec<&str> {
        sent_methods(outcome)
            .into_iter()
            .filter_map(|method| match method {
                crate::api::schema::Method::PaneFocus(target) => Some(target.pane_id.as_str()),
                _ => None,
            })
            .collect()
    }

    fn click(state: &mut ClientShellState, column: u16, row: u16) -> ClientShellInput {
        let mouse = |kind| {
            RawInputEvent::Mouse(crossterm::event::MouseEvent {
                kind,
                column,
                row,
                modifiers: KeyModifiers::empty(),
            })
        };
        state.handle_raw_events(vec![
            mouse(MouseEventKind::Down(MouseButton::Left)),
            mouse(MouseEventKind::Up(MouseButton::Left)),
        ])
    }

    /// The rail is on screen and master's terminal sits in the left box.
    fn assert_master_in_place(state: &mut ClientShellState, context: &str) {
        let mut outcome = ClientShellInput::default();
        state.tick_board(std::time::Instant::now(), &mut outcome);
        assert!(state.board_shown(), "{context}: board on screen");
        let layout = state.board_layout_in(120, 30).expect("board layout");
        assert!(!layout.rail.is_empty(), "{context}: rail visible");
        let surface = state.layout(120, 30).pane_surface;
        assert!(
            surface.right() <= layout.rail.x + 1 && surface.width < 90,
            "{context}: master stops at the rail, not {surface:?}"
        );
        state.compose(120, 30).expect("board frame");
        assert!(
            state.hits.board_return.is_empty(),
            "{context}: no zoom header"
        );
        assert!(
            state.hits.board_boxes.iter().any(|(_, index)| *index > 0),
            "{context}: cards are drawn"
        );
    }

    #[test]
    fn no_key_click_or_command_takes_master_full_screen() {
        use crate::input::{KeybindAction, KeybindMatch};
        let keys: &[(&str, &[u8])] = &[
            ("enter", b"\r"),
            ("prefix space", b"\x02 "),
            ("prefix space twice", b"\x02 \x02 "),
            ("prefix 1", b"\x021"),
            ("prefix z", b"\x02z"),
            ("prefix tab then back", b"\x02\t\x1b[Z\r"),
        ];
        for (label, bytes) in keys {
            let mut state = board_state(2);
            let outcome = state.handle_raw_events(crate::raw_input::parse_framed_input(bytes));
            assert!(focused_by(&outcome).is_empty(), "{label}: no focus change");
            assert!(
                !sent_methods(&outcome)
                    .iter()
                    .any(|method| matches!(method, crate::api::schema::Method::PaneZoom(_))),
                "{label}: no pane zoom"
            );
            assert!(!state.board_view.zoomed, "{label}: not zoomed");
            assert_master_in_place(&mut state, label);
        }

        let mut state = board_state(2);
        let master = state.layout(120, 30).pane_surface;
        for (column, row) in [
            (master.x, master.y),
            (master.x, master.y),
            (master.x + 1, master.y - 1),
            (master.x + 20, master.y + 10),
            (master.x + 20, master.y + 10),
        ] {
            click(&mut state, column, row);
            assert_master_in_place(&mut state, "clicking master, again and again");
        }

        for action in [
            KeybindAction::Zoom,
            KeybindAction::SwitchTab(0),
            KeybindAction::LastPane,
            KeybindAction::Board,
            KeybindAction::Board,
        ] {
            let mut state = board_state(2);
            let mut outcome = ClientShellInput::default();
            state.record_binding(KeybindMatch::Action(action), &mut outcome);
            assert!(
                sent_methods(&outcome).is_empty(),
                "{action:?} sends nothing"
            );
            assert_master_in_place(&mut state, "a binding");
        }

        // The pane menu's zoom, with or without naming the pane.
        for pane_id in [Some("pane_1".to_owned()), None] {
            let mut state = board_state(2);
            let mut outcome = ClientShellInput::default();
            state.push_endpoint_method(
                crate::api::schema::Method::PaneZoom(crate::api::schema::PaneZoomParams {
                    pane_id,
                    mode: crate::api::schema::PaneZoomMode::Toggle,
                }),
                &mut outcome,
            );
            assert!(sent_methods(&outcome).is_empty(), "master is never zoomed");
        }
    }

    /// Other clients, the CLI, prefix 1 in a zoomed agent and closing that
    /// agent all end with the server focusing master.
    #[test]
    fn focus_landing_on_master_brings_the_board_back() {
        let mut state = board_state(2);
        press_prefix(&mut state, KeyCode::Char('2'));
        focus(&mut state, "sub_0");
        assert!(!state.board_shown(), "zoomed into the agent");
        focus(&mut state, "pane_1");
        assert_master_in_place(&mut state, "focus moved to master");
        assert!(!state.board_view.zoomed);

        // A later focus change is not a zoom, so master is asked for again.
        focus(&mut state, "sub_1");
        assert!(state.board_shown(), "the board stays");
        let mut outcome = ClientShellInput::default();
        state.tick_board(std::time::Instant::now(), &mut outcome);
        assert_eq!(focused_by(&outcome), vec!["pane_1"]);
        state.tick_board(std::time::Instant::now(), &mut outcome);
        assert_eq!(focused_by(&outcome), vec!["pane_1"], "asked once");
        let frame = state.compose(120, 30).expect("frame");
        assert!(frame.cursor.is_none(), "no cursor on a leftover surface");
        assert!(state.hits.panes.is_empty(), "nor any mouse target");
    }

    #[test]
    fn a_zoom_that_never_arrives_leaves_the_board_up() {
        let mut state = board_state(2);
        let outcome = press_prefix(&mut state, KeyCode::Char('3'));
        assert_eq!(focused_by(&outcome), vec!["sub_1"]);
        assert_master_in_place(&mut state, "zoom still in flight");
        let mut snapshot = state.snapshot.as_deref().expect("snapshot").clone();
        snapshot.panes.retain(|pane| pane.pane_id != "sub_1");
        state.set_snapshot(Box::new(snapshot));
        assert!(!state.board_view.zoomed, "the agent closed first");
    }

    #[test]
    fn typing_and_pasting_on_the_board_reach_master_in_place() {
        let mut state = board_state(1);
        for code in [
            KeyCode::Char('h'),
            KeyCode::Char('1'),
            KeyCode::Char(' '),
            KeyCode::Enter,
            KeyCode::Tab,
            KeyCode::Up,
            KeyCode::Backspace,
            KeyCode::Esc,
        ] {
            let outcome = press(&mut state, code);
            assert_eq!(typed_into(&outcome), vec!["pane_1"], "{code:?}");
            assert!(sent_methods(&outcome).is_empty(), "{code:?} no request");
        }
        let outcome = state.handle_raw_events(vec![RawInputEvent::Paste("pasted".into())]);
        assert!(matches!(
            &outcome.requests[..],
            [ClientMessage::ClientShellPaneInput { pane_id, events }]
                if pane_id == "pane_1"
                    && events[..]
                        == [crate::protocol::ClientPaneInputEvent::Paste("pasted".into())]
        ));
        // The prefix twice is the way to send it to master.
        let outcome = state.handle_raw_events(crate::raw_input::parse_framed_input(b"\x02\x02"));
        assert_eq!(typed_into(&outcome), vec!["pane_1"]);
        assert_master_in_place(&mut state, "after typing");

        let frame = state.compose(120, 30).expect("board frame");
        let surface = state.layout(120, 30).pane_surface;
        let cursor = frame.cursor.as_ref().expect("master's cursor");
        assert_eq!((cursor.x, cursor.y), (surface.x + 1, surface.y + 1));
        let buffer = frame.to_ratatui_buffer().expect("buffer");
        let row = (0..4)
            .map(|x| buffer[(surface.x + x, surface.y)].symbol())
            .collect::<String>();
        assert_eq!(row, "LIVE", "the live terminal, not a polled copy");
    }

    #[test]
    fn the_prefix_reaches_the_rail_and_typing_returns_to_master() {
        let mut state = board_state(2);
        press_prefix(&mut state, KeyCode::Tab);
        let first = board(&state).selected;
        assert!(first > 0, "prefix tab selects a card");
        assert!(
            state.compose(120, 30).expect("frame").cursor.is_none(),
            "master's cursor hides while the rail has the keys"
        );
        assert!(typed_into(&press(&mut state, KeyCode::Down)).is_empty());
        assert_ne!(board(&state).selected, first, "arrows move in the rail");
        assert!(typed_into(&press(&mut state, KeyCode::Esc)).is_empty());
        assert_eq!(board(&state).selected, 0, "esc returns to master");

        press_prefix(&mut state, KeyCode::Char(' '));
        assert!(board(&state).selected > 0, "prefix space goes to the rail");
        let outcome = state.handle_raw_events(crate::raw_input::parse_framed_input(b"\x03"));
        assert!(
            typed_into(&outcome).is_empty(),
            "ctrl+c in the rail does not interrupt master"
        );
        let outcome = press(&mut state, KeyCode::Char('h'));
        assert_eq!(typed_into(&outcome), vec!["pane_1"]);
        assert_eq!(board(&state).selected, 0, "typing went back to master");

        press_prefix(&mut state, KeyCode::Tab);
        let outcome = state.handle_raw_events(vec![RawInputEvent::Paste("x".into())]);
        assert_eq!(typed_into(&outcome), vec!["pane_1"]);
        assert_eq!(board(&state).selected, 0, "so does a paste");
    }

    #[test]
    fn the_header_says_how_to_reach_the_rail() {
        let header = |state: &mut ClientShellState| {
            let frame = state.compose(120, 30).expect("frame");
            let buffer = frame.to_ratatui_buffer().expect("buffer");
            (0..120)
                .map(|x| buffer[(x, 0)].symbol().to_owned())
                .collect::<String>()
        };
        let mut state = board_state(2);
        assert!(header(&mut state).contains("⌃b ⇥ agents"));
        state.handle_raw_events(crate::raw_input::parse_framed_input(b"\x02"));
        assert!(header(&mut state).contains("2-9 zoom  ·  1 master"));
        press(&mut state, KeyCode::Tab);
        assert!(header(&mut state).contains("esc master"));
    }

    #[test]
    fn input_waits_for_masters_focus_instead_of_getting_lost() {
        let mut state = board_state(1);
        press_prefix(&mut state, KeyCode::Char('2'));
        focus(&mut state, "sub_0");
        let outcome = press_prefix(&mut state, KeyCode::Char(' '));
        assert_eq!(focused_by(&outcome), vec!["pane_1"]);
        assert!(state.board_shown(), "the board is back at once");
        assert!(typed_into(&press(&mut state, KeyCode::Char('a'))).is_empty());
        let outcome = state.handle_raw_events(vec![RawInputEvent::Paste("b".into())]);
        assert!(typed_into(&outcome).is_empty(), "nothing reaches the agent");
        focus(&mut state, "pane_1");
        let outcome = press(&mut state, KeyCode::Char('c'));
        match &outcome.requests[..] {
            [ClientMessage::ClientShellPaneInput { pane_id, events }] => {
                assert_eq!(pane_id, "pane_1");
                assert_eq!(events.len(), 3, "a, b and c in order");
                assert!(matches!(
                    &events[1],
                    crate::protocol::ClientPaneInputEvent::Paste(text) if text == "b"
                ));
            }
            other => panic!("expected one batch for master, got {other:?}"),
        }
    }

    /// Master's terminal is exactly its box, so nothing it draws is cut off.
    #[test]
    fn masters_terminal_is_sized_to_its_box_at_every_window_size() {
        for (cols, rows) in [
            (30, 12),
            (64, 20),
            (80, 24),
            (89, 30),
            (90, 30),
            (120, 30),
            (130, 34),
            (220, 60),
        ] {
            for count in [0usize, 1, 8] {
                let state = board_state(count);
                let size = state.surface_size(cols, rows);
                let layout = board_layout(Rect::new(0, 0, cols, rows), count);
                let inside = layout.master;
                assert_eq!(
                    (size.cols, size.rows),
                    (inside.width - 4, inside.height - 2),
                    "{cols}x{rows} with {count} subagents"
                );
                if count > 0 && cols >= SIDE_BY_SIDE_WIDTH {
                    assert!(
                        2 + size.cols < layout.rail.x,
                        "{cols}x{rows}: columns end before the rail"
                    );
                }
            }
        }
    }

    #[test]
    fn the_live_screen_is_drawn_whole_after_resizes_and_rail_changes() {
        let mut state = board_state(0);
        let mut resized = 0;
        for (cols, rows, count) in [
            (100, 28, 0usize),
            (120, 30, 2),
            (80, 24, 2),
            (200, 50, 2),
            (200, 50, 0),
            (70, 20, 1),
        ] {
            let context = format!("{cols}x{rows} with {count} subagents");
            let mut snapshot = snapshot_with(count, "task");
            snapshot.revision = state.snapshot.as_deref().expect("snapshot").revision + 1;
            let revision = snapshot.revision;
            state.set_snapshot(Box::new(snapshot));
            state.last_composed_size = Some((cols, rows));
            let mut outcome = ClientShellInput::default();
            state.tick_board(std::time::Instant::now(), &mut outcome);
            assert!(outcome.resize, "{context}: the server hears the new size");
            resized += 1;
            let mut outcome = ClientShellInput::default();
            state.tick_board(std::time::Instant::now(), &mut outcome);
            assert!(!outcome.resize, "{context}: once");

            // The program fills the size it was given, edge to edge.
            let size = state.surface_size(cols, rows);
            let line = "x".repeat(size.cols as usize - 1) + "$";
            let screen = Buffer::with_lines(vec![line; size.rows as usize]);
            let mut surface = super::super::tests::surface();
            surface.projection_revision = revision;
            surface.surface_revision = revision;
            surface.frame = FrameData::from_ratatui_buffer_with_hyperlinks(&screen, None, &[]);
            let rect = crate::protocol::SurfaceRect {
                x: 0,
                y: 0,
                width: size.cols,
                height: size.rows,
            };
            surface.panes[0].rect = rect;
            surface.panes[0].inner_rect = rect;
            state.set_pane_surface(surface);
            let frame = state.compose(cols, rows).expect("frame");
            let buffer = frame.to_ratatui_buffer().expect("buffer");
            let text = buffer
                .content()
                .iter()
                .map(|cell| cell.symbol())
                .collect::<String>();
            assert_eq!(
                text.matches('$').count(),
                size.rows as usize,
                "{context}: every row ends on screen"
            );
            let layout = board_layout(Rect::new(0, 0, cols, rows), count);
            let boxes = [layout.master, layout.rail]
                .into_iter()
                .filter(|rect| !rect.is_empty())
                .collect::<Vec<_>>();
            assert_layout(&buffer, &boxes, &context);
        }
        assert_eq!(resized, 6);
    }

    #[test]
    fn a_screen_polled_at_another_size_wraps_instead_of_being_cut() {
        let line = |text: &str| parse_ansi(text).remove(0);
        let rows = |text: &str, width| {
            wrap_line(&line(text), width)
                .into_iter()
                .map(|row| row.plain)
                .collect::<Vec<_>>()
        };
        assert_eq!(rows("abcdefgh", 3), vec!["abc", "def", "gh"]);
        assert_eq!(rows("界界界", 5), vec!["界界", "界"]);
        assert_eq!(rows("ab      ", 3), vec!["ab"], "padding adds no rows");
        let styled = wrap_line(&line("\u{1b}[31mabcd\u{1b}[0mef"), 3);
        assert_eq!(styled.len(), 2);
        assert_eq!(styled[1].spans.len(), 2, "styles survive the break");

        // Until the live screen arrives, the box shows every character.
        let mut state = board_state(1);
        let mut snapshot = state.snapshot.as_deref().expect("snapshot").clone();
        snapshot.revision += 1;
        snapshot.focused_pane_id = Some("sub_0".into());
        snapshot.focused_tab_id = Some("tab_sub_0".into());
        let mut surface = super::super::tests::surface();
        surface.projection_revision = snapshot.revision;
        surface.panes[0].pane_id = "sub_0".into();
        state.set_snapshot(Box::new(snapshot));
        state.set_pane_surface(surface);
        state
            .board_view
            .previews
            .insert("pane_1".into(), "w".repeat(250) + "END");
        let frame = state.compose(120, 30).expect("frame");
        let buffer = frame.to_ratatui_buffer().expect("buffer");
        let text = buffer
            .content()
            .iter()
            .map(|cell| cell.symbol())
            .collect::<String>();
        assert!(text.matches('w').count() >= 250);
        assert!(text.contains("END"));
    }

    #[test]
    fn zooming_shows_the_agent_with_a_way_back() {
        let mut state = board_state(2);
        assert_eq!(board(&state).pane_ids, vec!["pane_1", "sub_0", "sub_1"]);
        press_prefix(&mut state, KeyCode::Tab);
        let selected = board(&state).pane_ids[board(&state).selected].clone();
        let outcome = press(&mut state, KeyCode::Enter);
        assert_eq!(focused_by(&outcome), vec![selected.as_str()]);
        focus(&mut state, &selected);
        assert!(!state.board_shown(), "enter zooms into the card's agent");
        let mut outcome = ClientShellInput::default();
        state.tick_board(std::time::Instant::now(), &mut outcome);
        assert!(focused_by(&outcome).is_empty(), "the zoom holds");
        state.compose(120, 30).expect("zoomed frame");
        let back = state.hits.board_return;
        assert!(!back.is_empty(), "zoom header offers the way back");
        assert!(state.hits.agents.is_empty(), "no sidebar on the board");
        assert_eq!(state.layout(120, 30).pane_surface.width, 120);
        let outcome = press(&mut state, KeyCode::Char('x'));
        assert_eq!(typed_into(&outcome), vec![selected.as_str()]);
        click(&mut state, back.x + 1, back.y);
        assert!(state.board_shown(), "the header leads back");
        assert_eq!(board(&state).selected, 0, "with the keys on master");
    }

    #[test]
    fn prefix_digits_zoom_into_agents_and_other_bindings_still_work() {
        let mut state = board_state(2);
        let outcome = state.handle_raw_events(crate::raw_input::parse_framed_input(b"\x022"));
        assert_eq!(focused_by(&outcome), vec!["sub_0"]);
        assert!(state.board_view.zoomed, "prefix 2 zooms into box 2");

        let mut state = board_state(2);
        state.handle_raw_events(crate::raw_input::parse_framed_input(b"\x02?"));
        assert!(
            matches!(state.overlay, Some(ClientShellOverlay::Help(_))),
            "prefix ? still opens help"
        );
    }

    /// Ghostty and other kitty keyboard terminals encode ctrl+b and space
    /// differently from legacy terminals, and also report key releases.
    #[test]
    fn prefix_space_returns_to_the_board_in_legacy_and_kitty_keyboard_modes() {
        let encodings: [(&str, &[u8]); 3] = [
            ("legacy", b"\x02 "),
            ("kitty", b"\x1b[98;5u\x1b[32u"),
            (
                "kitty with releases",
                b"\x1b[98;5u\x1b[98;5:3u\x1b[32u\x1b[32;1:3u",
            ),
        ];
        for (label, bytes) in encodings {
            let mut state = board_state(1);
            press_prefix(&mut state, KeyCode::Char('2'));
            focus(&mut state, "sub_0");
            assert!(!state.board_shown(), "{label}: zoomed in first");
            state.handle_raw_events(crate::raw_input::parse_framed_input(bytes));
            assert!(
                state.board_shown(),
                "{label}: prefix then space returns to the board"
            );
        }
    }

    #[test]
    fn clicking_a_card_selects_it_and_clicking_it_again_zooms_in() {
        let mut state = board_state(2);
        let (rect, index) = state.hits.board_boxes[1];
        let outcome = click(&mut state, rect.x + 2, rect.y);
        assert!(focused_by(&outcome).is_empty());
        assert_eq!(board(&state).selected, index);
        // Master takes the keys back, and only a card can be zoomed into.
        let master = state.layout(120, 30).pane_surface;
        click(&mut state, master.x + 1, master.y + 1);
        assert_eq!(board(&state).selected, 0);
        click(&mut state, rect.x + 2, rect.y);
        let outcome = click(&mut state, rect.x + 2, rect.y);
        assert_eq!(
            focused_by(&outcome),
            vec![board(&state).pane_ids[index].as_str()]
        );
        assert!(state.board_view.zoomed);
    }

    #[test]
    fn preview_tail_cuts_claude_code_input_box_and_footer() {
        assert_eq!(preview_tail("a\nb  \n\n   \n"), vec!["a", "b"]);
        let rule = "─".repeat(60);
        let screen = format!(
            "⏺ I've started four research tracks.\n\n✻ Waiting for 4 background agents\n{rule}\n❯ \n{rule}\n  ⏵⏵ auto mode on\n  ◯ general-purpose  Searching\n"
        );
        assert_eq!(
            preview_tail(&screen),
            vec![
                "⏺ I've started four research tracks.",
                "",
                "✻ Waiting for 4 background agents"
            ]
        );
        let boxed = "⏺ Done.\n╭────────────╮\n│ >         │\n╰────────────╯\n  ? for shortcuts\n";
        assert_eq!(preview_tail(boxed), vec!["⏺ Done."]);
        let only_box = format!("{rule}\n❯ \n{rule}\n");
        assert!(
            !preview_tail(&only_box).is_empty(),
            "nothing above the box keeps the box"
        );
    }

    #[test]
    fn ansi_screens_keep_colors_and_drop_everything_else() {
        use ratatui::style::Color;
        let lines = parse_ansi(
            "\u{1b}[0m\u{1b}[38;2;215;119;87m⏺\u{1b}[0m Done \u{1b}[1;31mfail\u{1b}[22;39m ok\r\n\u{1b}]0;title\u{7}a\tb\u{7}c\n\u{1b}[38:2::1:2:3mx\u{1b}[38;5;208my",
        );
        assert_eq!(lines.len(), 3);
        assert_eq!(lines[0].plain, "⏺ Done fail ok");
        assert_eq!(
            lines[0].spans[0],
            (
                "⏺".to_owned(),
                Style::default().fg(Color::Rgb(215, 119, 87))
            )
        );
        let fail = lines[0]
            .spans
            .iter()
            .find(|(text, _)| text == "fail")
            .expect("fail run");
        assert_eq!(fail.1.fg, Some(Color::Indexed(1)));
        assert!(fail.1.add_modifier.contains(Modifier::BOLD));
        let ok = lines[0]
            .spans
            .iter()
            .find(|(text, _)| text == " ok")
            .expect("ok run");
        assert_eq!(ok.1.fg, None);
        assert_eq!(
            lines[1].plain, "a   bc",
            "osc dropped, tab expanded, bell dropped"
        );
        assert_eq!(lines[2].spans[0].1.fg, Some(Color::Rgb(1, 2, 3)));
        assert_eq!(lines[2].spans[1].1.fg, Some(Color::Indexed(208)));
    }

    #[test]
    fn status_pills_spin_and_count_while_working() {
        use crate::api::schema::AgentStatus;
        let palette = ClientShellConfig::from_config(&crate::config::Config::default()).palette;
        let now = std::time::Instant::now();
        let mut board = ClientBoardView {
            now: Some(now),
            ..ClientBoardView::default()
        };
        board.since.insert(
            "a".into(),
            (
                AgentStatus::Working,
                now - std::time::Duration::from_secs(135),
            ),
        );
        let (first, _) = status_pill(&board, "a", Some(AgentStatus::Working), &palette);
        board.frame += 1;
        let (second, _) = status_pill(&board, "a", Some(AgentStatus::Working), &palette);
        assert!(first.ends_with("working 2m"), "{first:?}");
        assert_ne!(first, second, "the spinner advances");
        assert_eq!(status_pill(&board, "b", None, &palette).0, "shell");
        assert_eq!(compact_pill("⠹ working 2m"), "⠹ 2m");
        assert_eq!(compact_pill("● needs you 7s"), "● 7s");
        assert_eq!(compact_pill("✓ done"), "✓");
    }

    fn preview_tail(text: &str) -> Vec<String> {
        preview_lines(text)
            .into_iter()
            .map(|line| line.plain.trim_end().to_owned())
            .collect()
    }

    /// Claude Code titles itself "◐ Claude Code" while working.
    #[test]
    fn headlines_skip_status_glyphs_and_fall_back_to_the_agent_name() {
        let snapshot = super::super::tests::snapshot();
        let headline = |title: Option<&str>, terminal: Option<&str>, name: Option<&str>| {
            let mut agent = subagent(2, "");
            agent.title = title.map(str::to_owned);
            agent.terminal_title = terminal.map(str::to_owned);
            agent.name = name.map(str::to_owned);
            agent_headline(&snapshot, &agent)
        };
        assert_eq!(
            headline(None, Some("◐ Claude Code"), Some("test-counter")),
            "test-counter"
        );
        assert_eq!(
            headline(None, Some("⠋ Refactor auth"), Some("x")),
            "Refactor auth"
        );
        assert_eq!(headline(None, Some("◐ Claude Code"), None), "subagent");
        assert_eq!(headline(Some("(draft) notes"), None, None), "(draft) notes");
        let messy = headline(Some(HEADLINES[5]), None, None);
        assert!(!messy.chars().any(char::is_control), "{messy:?}");
    }
}
