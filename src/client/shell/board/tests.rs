use super::layout::SIDE_BY_SIDE_WIDTH;
use super::screen::{activity_line, detect_question, parse_ansi, preview_lines};
use super::theme::ColorLevel;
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
    "cafe\u{301} \u{202e}desrever\u{202c} \u{2067}x\u{2069} \u{200b}\u{feff}\u{2028}soft\u{ad}hyphen e\u{301}e\u{301}e\u{301}",
    "⚠\u{fe0f}⚠\u{fe0f}⚠\u{fe0f} 👩\u{200d}👩\u{200d}👧\u{200d}👦 👍🏽 🇨🇭 1\u{fe0f}\u{20e3} ❤\u{fe0f}❤\u{fe0f}❤\u{fe0f}❤\u{fe0f}❤\u{fe0f}❤\u{fe0f}",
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
        Some(diff_screen('✢')),
        Some(HEADLINES[6..].join("\n").repeat(9)),
    ]
}

/// Claude Code at 152 columns, as captured from a real pane: a padded and
/// tinted diff, command output, prose, its status line and its input box.
fn diff_screen(spinner: char) -> String {
    let row = |text: &str| {
        format!(
            "     \u{1b}[0m\u{1b}[38;2;248;248;242m\u{1b}[48;2;0;27;41m{text:<147}\u{1b}[0m\r\n"
        )
    };
    let rule = "─".repeat(152);
    [
        row(" 21 +"),
        row(" 22 +## New Interfaces"),
        "  ⎿  (timeout 10m)\r\n\r\n".into(),
        "⏺ The bundle is stored twice per task, so it could break the limit on larger repos.\r\n"
            .into(),
        "⏺ Running the check\r\n  ⎿  $ cd /Users/someone/Personal/a-repository-with-a-long-name\r\n"
            .into(),
        "     (ctrl+b to run in background)\r\n\r\n".into(),
        format!("\u{1b}[31m{spinner} Flowing… (12m 23s · ↓ 29.0k tokens)\r\n"),
        "  ⎿  Tip: Use ctrl+v to paste images\r\n\r\n".into(),
        format!("{rule}\r\n❯ \r\n{rule}\r\n  ⏵⏵ bypass permissions on · esc to interrupt"),
    ]
    .concat()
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

/// Master plus `count` subagents, each in its own tab, as Orchestrator lays out.
fn snapshot_with(count: usize, headline: &str) -> ClientShellSnapshot {
    let mut snapshot = crate::client::shell::tests::snapshot();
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
    state.set_pane_surface(crate::client::shell::tests::surface());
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
        "     skills/orchestrator/SKILL.md, the skill agents read via orchestrator --skill",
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
fn numbers_answer_the_selected_agents_question() {
    use crate::api::schema::AgentStatus;
    let mut state = board_state(1);
    if let Some(snapshot) = state.snapshot.as_deref() {
        let mut snapshot = snapshot.clone();
        snapshot.agents[0].agent_status = AgentStatus::Blocked;
        state.set_snapshot(Box::new(snapshot));
    }
    state.board_view.set_screen(
        "sub_0",
        "Which file?\n❯ 1. Board.rs\n  2. Peek history\n  3. Agent skill\n",
        std::time::Instant::now(),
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
    let mut surface = crate::client::shell::tests::surface();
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
        surface.right() < layout.rail.x && surface.width < 90,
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
        (master.x + 1, 0),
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
    assert!(header(&mut state).contains("2-9 zoom   1 master"));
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
        let mut surface = crate::client::shell::tests::surface();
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
        assert_frame(&buffer, &layout, &context);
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
    let mut surface = crate::client::shell::tests::surface();
    surface.projection_revision = snapshot.revision;
    surface.panes[0].pane_id = "sub_0".into();
    state.set_snapshot(Box::new(snapshot));
    state.set_pane_surface(surface);
    state.board_view.set_screen(
        "pane_1",
        &("w".repeat(250) + "END"),
        std::time::Instant::now(),
    );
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
fn styles_do_not_leak_out_of_sequences_the_board_does_not_draw() {
    use ratatui::style::Color;
    let style = |text: &str| parse_ansi(text)[0].spans[0].1;
    let plain = Style::default();
    // Subparameters belong to their code.
    assert_eq!(
        style("\u{1b}[4:3mx"),
        plain.add_modifier(Modifier::UNDERLINED)
    );
    assert_eq!(
        style("\u{1b}[1;4:0mx").add_modifier,
        plain.add_modifier(Modifier::BOLD).add_modifier
    );
    // The color of an underline is not a list of styles.
    assert_eq!(style("\u{1b}[58;2;7;9;31mx"), plain);
    assert_eq!(style("\u{1b}[58:5:7mx"), plain);
    assert_eq!(style("\u{1b}[58;5;7;31mx"), plain.fg(Color::Indexed(1)));
    // Neither are keyboard modes.
    assert_eq!(style("\u{1b}[>4;1mx"), plain);
    assert_eq!(
        style("\u{1b}[38;2;1;2;3;48;5;9mx").bg,
        Some(Color::Indexed(9))
    );
    assert_eq!(style("\u{1b}[38:2:1:2:3mx").fg, Some(Color::Rgb(1, 2, 3)));
}

/// One working agent whose screen is `screen`, as its card's rows.
fn card_of(screen: String, cols: u16) -> (Vec<String>, Buffer, Rect) {
    let mut snapshot = snapshot_with(1, "task");
    snapshot.agents[0].agent_status = crate::api::schema::AgentStatus::Working;
    let view = view_of(&snapshot, 1, std::time::Instant::now(), |index| {
        (index == 1).then(|| screen.clone())
    });
    let (buffer, _, boxes) = draw(&view, &snapshot, cols, 62, true);
    let card = boxes[1].0;
    let rows = (card.y + 1..card.bottom())
        .map(|y| {
            (card.x + 1..card.right())
                .map(|x| buffer[(x, y)].symbol())
                .collect::<String>()
                .trim_end()
                .to_owned()
        })
        .collect();
    (rows, buffer, card)
}

#[test]
fn a_wide_screen_reads_cleanly_in_a_narrow_card() {
    let (rows, buffer, card) = card_of(diff_screen('✢'), 189);
    let text = rows.iter().map(|row| row.trim_start()).collect::<Vec<_>>();
    assert_eq!(
        text,
        vec![
            "Flowing…",
            "22 +## New Interfaces",
            "⎿  (timeout 10m)",
            "⏺ The bundle is stored twice per task, so it",
            "could break the limit on larger repos.",
            "⏺ Running the check",
            "⎿  $ cd /Users/someone/Personal/a-repository-…",
        ],
        "padding is not text, sentences wrap, output is cut, chrome is left out"
    );
    let column = |text: &str| {
        let row = rows.iter().find(|row| row.contains(text)).expect(text);
        UnicodeWidthStr::width(&row[..row.find(text).expect(text)])
    };
    assert_eq!(column("could break"), column("The bundle"), "{rows:?}");
    for y in card.y + 1..card.bottom() {
        for x in card.x + 1..card.right() {
            let cell = &buffer[(x, y)];
            assert_eq!(cell.bg, ratatui::style::Color::Reset, "({x},{y})");
            assert_ne!(
                cell.fg,
                ratatui::style::Color::Indexed(1),
                "red is only for waiting on the user: ({x},{y})"
            );
        }
    }
    // The spinner's frames and its seconds do not move anything.
    for spinner in ['✻', '✳', '✶', '✽', '·', '*'] {
        let screen = diff_screen(spinner).replace("12m 23s", "12m 24s");
        assert_eq!(card_of(screen, 189).0, rows, "spinner {spinner}");
    }
    let codex = |seconds: u8| {
        format!("• Ran the tests\n\n• Working ({seconds}s • esc to interrupt)\n\n› \n\n  ? for shortcuts\n")
    };
    let (rows, _, _) = card_of(codex(9), 189);
    assert_eq!(rows[0].trim(), "Working");
    assert_eq!(rows[1].trim(), "• Ran the tests");
    assert_eq!(card_of(codex(10), 189).0, rows);
    // What is left without any of it is no activity either.
    let rules = format!("compiling\n{}\n│ │\n❯ \n", "─".repeat(152));
    assert_eq!(
        activity_line(&rules.lines().collect::<Vec<_>>(), None).as_deref(),
        Some("compiling")
    );
}

#[test]
fn cards_line_up_whatever_the_names_are() {
    use crate::api::schema::AgentStatus;
    for (cols, count) in [(80, 20), (189, 9), (189, 12), (130, 12), (60, 40)] {
        let mut snapshot = snapshot_with(count, "");
        for (index, agent) in snapshot.agents.iter_mut().enumerate() {
            agent.agent_status = AgentStatus::Working;
            agent.name = Some(HEADLINES[index % HEADLINES.len()].repeat(1 + index % 2) + "x");
        }
        let now = std::time::Instant::now();
        let mut view = view_of(&snapshot, count, now, |_| Some("a\n".into()));
        for index in 0..count {
            view.set_screen(&format!("sub_{index}"), "a\nb\n", now);
        }
        view.advance(now);
        let (buffer, _, boxes) = draw(
            &view,
            &snapshot,
            cols,
            if cols == 80 { 24 } else { 20 },
            true,
        );
        // Where the trace's newest cell is, and where the number ends.
        let columns = |rect: &Rect| {
            let at = |wanted: &dyn Fn(&str) -> bool| {
                (rect.x..rect.right())
                    .rev()
                    .find(|x| wanted(buffer[(*x, rect.y)].symbol()))
                    .map(|x| x - rect.x)
            };
            let number_end = (rect.x + 2..rect.right())
                .find(|x| {
                    buffer[(*x, rect.y)]
                        .symbol()
                        .chars()
                        .all(|ch| ch.is_ascii_digit())
                        && buffer[(*x + 1, rect.y)].symbol() == " "
                })
                .map(|x| x - rect.x);
            (at(&|symbol| "▁▂▃▄▅▆▇".contains(symbol)), number_end)
        };
        let mut seen = boxes[1..]
            .iter()
            .map(|(rect, _)| (rect.width, columns(rect)))
            .collect::<Vec<_>>();
        seen.sort();
        seen.dedup();
        let mut widths = seen.iter().map(|(width, _)| *width).collect::<Vec<_>>();
        widths.dedup();
        assert_eq!(
            seen.len(),
            widths.len(),
            "{cols} columns, {count} agents: {seen:?}\n{}",
            screen_text(&buffer)
        );
    }
}

#[test]
fn accents_and_emoji_survive_and_never_lose_their_ellipsis() {
    let (rows, _, _) = card_of("cafe\u{301} ok\nlast".into(), 189);
    assert!(
        rows.iter().any(|row| row.contains("cafe\u{301} ok")),
        "{rows:?}"
    );
    let hearts = "❤\u{fe0f}".repeat(30);
    for width in 2..20 {
        let cut = crate::ui::truncate_end(&hearts, width);
        assert!(cut.ends_with('…'), "{cut:?}");
        assert!(crate::ui::drawn_width(&cut) <= width, "{width}: {cut:?}");
    }
    assert_eq!(
        crate::ui::sanitize_line("a\u{202e}b\u{2066}c\u{200b}d\u{2028}e"),
        "abcde"
    );
    // A row that is cut, drawn over styles, keeps its marks and its ellipsis.
    let line =
        parse_ansi("\u{1b}[1me\u{301}e\u{301}\u{1b}[0m❤\u{fe0f}❤\u{fe0f}❤\u{fe0f}").remove(0);
    let mut buffer = Buffer::empty(Rect::new(0, 0, 8, 1));
    draw_styled_line(&mut buffer, 0, 0, 5, &line, Style::default());
    assert_eq!(row_text(&buffer, 0), "e\u{301}e\u{301}❤\u{fe0f} …   ");
}

#[test]
fn a_surface_wider_than_its_box_never_cuts_a_wide_character_in_half() {
    let mut source = Buffer::empty(Rect::new(0, 0, 10, 1));
    source.set_string(0, 0, "ab界界界", Style::default());
    let source = FrameData::from_ratatui_buffer_with_hyperlinks(&source, None, &[]);
    let target = Buffer::empty(Rect::new(0, 0, 8, 1));
    let mut target = FrameData::from_ratatui_buffer_with_hyperlinks(&target, None, &[]);
    crate::client::shell::blit_pane_surface(&mut target, &source, Rect::new(0, 0, 5, 1));
    let shown = target.to_ratatui_buffer().expect("buffer");
    assert_eq!(shown[(2, 0)].symbol(), "界");
    assert_eq!(shown[(4, 0)].symbol(), " ", "half of it does not fit");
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
    let snapshot = crate::client::shell::tests::snapshot();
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

fn tokens() -> Tokens {
    let palette = ClientShellConfig::from_config(&crate::config::Config::default()).palette;
    Tokens::new(&palette, &crate::terminal_theme::TerminalTheme::default())
}

/// A view of `snapshot` with `screens` already read, as of `now`.
fn view_of(
    snapshot: &ClientShellSnapshot,
    count: usize,
    now: std::time::Instant,
    screen: impl Fn(usize) -> Option<String>,
) -> ClientBoardView {
    let mut view = ClientBoardView {
        pane_ids: std::iter::once("pane_1".to_owned())
            .chain((0..count).map(|index| format!("sub_{index}")))
            .collect(),
        ..ClientBoardView::default()
    };
    view.observe(snapshot, now);
    for (index, pane_id) in view.pane_ids.clone().iter().enumerate() {
        if let Some(text) = screen(index) {
            view.set_screen(pane_id, &text, now);
        }
    }
    view.advance(now);
    view
}

fn draw(
    view: &ClientBoardView,
    snapshot: &ClientShellSnapshot,
    cols: u16,
    rows: u16,
    live: bool,
) -> (Buffer, BoardLayout, Vec<(Rect, usize)>) {
    let area = Rect::new(0, 0, cols, rows);
    let layout = board_layout(area, view.pane_ids.len().saturating_sub(1));
    let mut buffer = Buffer::empty(area);
    let boxes = render_board(&mut buffer, &layout, view, snapshot, &tokens(), false, live);
    (buffer, layout, boxes)
}

fn row_text(buffer: &Buffer, y: u16) -> String {
    (0..buffer.area.width)
        .map(|x| buffer[(x, y)].symbol())
        .collect()
}

fn screen_text(buffer: &Buffer) -> String {
    (0..buffer.area.height)
        .map(|y| row_text(buffer, y))
        .collect::<Vec<_>>()
        .join("\n")
}

/// The boxes tile the window, nothing crosses the trunk or touches master's
/// air, and no control character gets out.
fn assert_frame(buffer: &Buffer, layout: &BoardLayout, context: &str) {
    let area = buffer.area;
    for y in area.y..area.bottom() {
        for x in area.x..area.right() {
            let symbol = buffer[(x, y)].symbol();
            assert!(
                !symbol.chars().any(crate::ui::is_unprintable),
                "{context}: control char {symbol:?} at ({x},{y})"
            );
            assert!(
                x + UnicodeWidthStr::width(symbol) as u16 <= area.right(),
                "{context}: {symbol:?} at ({x},{y}) leaves the window"
            );
            assert!(
                !buffer[(x, y)].modifier.contains(Modifier::DIM),
                "{context}: ({x},{y}) is dimmed"
            );
        }
    }
    let covered = [layout.header, layout.master, layout.rail]
        .iter()
        .map(|rect| rect.area())
        .sum::<u32>();
    assert_eq!(covered, area.area(), "{context}: no dead or shared cells");
    let edge = if layout.rail.is_empty() {
        layout.master
    } else {
        layout.rail
    };
    assert_eq!(
        edge.bottom(),
        area.bottom(),
        "{context}: down to the last row"
    );
    let content = master_content(layout.master);
    if !content.is_empty() {
        for y in layout.master.y..layout.master.bottom() {
            for x in [layout.master.x, layout.master.right() - 1] {
                assert_eq!(buffer[(x, y)].symbol(), " ", "{context}: air at ({x},{y})");
            }
        }
    }
    const DOWN: &[&str] = &["│", "┃", "├", "┣"];
    const ACROSS: &[&str] = &["─", "━", "┬", "┳"];
    let beam = layout.beam();
    if beam.width == 1 {
        for y in beam.y..beam.bottom() {
            let symbol = buffer[(beam.x, y)].symbol();
            assert!(
                DOWN.contains(&symbol),
                "{context}: trunk at {y} is {symbol:?}"
            );
        }
    } else if !beam.is_empty() {
        for x in [beam.x, beam.right() - 1] {
            let symbol = buffer[(x, beam.y)].symbol();
            assert!(
                ACROSS.contains(&symbol),
                "{context}: beam at {x} is {symbol:?}"
            );
        }
    }
}

const SIZES: &[(u16, u16)] = &[
    (1, 1),
    (4, 2),
    (10, 4),
    (30, 10),
    (60, 20),
    (80, 24),
    (89, 24),
    (90, 24),
    (100, 30),
    (130, 34),
    (200, 50),
    (220, 60),
    (300, 8),
];
const COUNTS: &[usize] = &[0, 1, 2, 4, 8, 12, 20, 40];

#[test]
fn board_layout_holds_for_every_size_count_and_data_shape() {
    let previews = previews();
    let now = std::time::Instant::now();
    for &(cols, rows) in SIZES {
        for &count in COUNTS {
            for (variant, headline) in HEADLINES.iter().enumerate() {
                let snapshot = snapshot_with(count, headline);
                let mut view = view_of(&snapshot, count, now, |index| {
                    previews[(index + variant) % previews.len()].clone()
                });
                view.selected = variant % (count + 1);
                if variant % 2 == 1 {
                    for news in [News::Finished, News::Closed, News::Started, News::NeedsYou] {
                        view.events.push(BoardEvent {
                            name: (*headline).to_owned(),
                            news,
                            at: now,
                        });
                    }
                }
                // Transitions, a flowing wire and a beating alarm.
                if variant % 3 == 1 {
                    let mut next = snapshot.clone();
                    for agent in &mut next.agents {
                        agent.agent_status = crate::api::schema::AgentStatus::Working;
                    }
                    view.observe(&next, now);
                    view.advance(now + std::time::Duration::from_millis(1250));
                }
                let (buffer, layout, boxes) = draw(&view, &snapshot, cols, rows, variant % 3 == 2);
                let context = format!("{cols}x{rows} subagents={count} headline={variant}");
                assert_frame(&buffer, &layout, &context);
                for (rect, index) in &boxes {
                    if *index > 0 {
                        // Air before the window's edge or the next trunk.
                        for y in rect.y..rect.bottom() {
                            for x in rect.right().saturating_sub(2).max(rect.x + 1)..rect.right() {
                                let symbol = buffer[(x, y)].symbol();
                                let width = UnicodeWidthStr::width(symbol) as u16;
                                assert!(
                                    symbol == " " || x + width < rect.right(),
                                    "{context}: {symbol:?} at ({x},{y}) touches the edge"
                                );
                            }
                        }
                    }
                    assert!(
                        rect.right() <= cols && rect.bottom() <= rows,
                        "{context}: {rect:?} leaves the window"
                    );
                }
            }
        }
    }
}

#[test]
fn master_takes_the_screen_and_the_trunk_stands_beside_it() {
    let area = Rect::new(0, 0, 130, 34);
    let alone = board_layout(area, 0);
    assert_eq!(
        alone.master,
        Rect::new(0, 1, 130, 33),
        "everything but the header"
    );
    assert!(alone.rail.is_empty());
    let wide = board_layout(area, 3);
    assert_eq!(wide.rail.x, wide.master.right(), "rail beside master");
    assert!(
        wide.master.width > wide.rail.width * 2,
        "master gets most of it"
    );
    let narrow = board_layout(Rect::new(0, 0, 80, 40), 3);
    assert_eq!(narrow.rail.y, narrow.master.bottom(), "rail below master");
    assert!(
        narrow.master.height >= narrow.rail.height,
        "and master is taller"
    );
    for count in 1..30 {
        for rows in 4..60 {
            let layout = board_layout(Rect::new(0, 0, 80, rows), count);
            assert!(
                u32::from(layout.master.height) * 5 + 4 >= u32::from(rows - 1) * 2,
                "80x{rows} with {count}: master keeps two fifths"
            );
        }
    }
}

/// Master's terminal is exactly its box, so nothing it draws is cut off, and
/// nothing an agent says or does changes that size.
#[test]
fn masters_terminal_is_sized_to_its_box_at_every_window_size() {
    for &(cols, rows) in SIZES {
        if cols < 10 || rows < 4 {
            continue;
        }
        for count in [0usize, 1, 8, 40] {
            let mut state = board_state(count);
            let size = state.surface_size(cols, rows);
            let layout = board_layout(Rect::new(0, 0, cols, rows), count);
            assert_eq!(
                (size.cols, size.rows),
                (layout.master.width - 2, layout.master.height),
                "{cols}x{rows} with {count} subagents"
            );
            if count > 0 && cols >= SIDE_BY_SIDE_WIDTH {
                assert!(
                    1 + size.cols < layout.rail.x,
                    "columns end before the trunk"
                );
            }
            for index in 0..count {
                state.board_view.set_screen(
                    &format!("sub_{index}"),
                    "Pick\n❯ 1. A\n  2. B\n  3. C\n",
                    std::time::Instant::now(),
                );
                state.board_view.events.push(BoardEvent {
                    name: "asker".into(),
                    news: News::NeedsYou,
                    at: std::time::Instant::now(),
                });
            }
            assert_eq!(
                state.surface_size(cols, rows),
                size,
                "news never resizes master"
            );
        }
    }
}

/// Every agent has a row and can be clicked, whatever it is doing, whichever
/// card is selected and however much the others have to say.
#[test]
fn every_agent_is_on_screen_at_all_times() {
    let question = "Pick one\n❯ 1. A\n  2. B\n  3. C\n  4. D\n  5. E\n";
    let long = (0..50).map(|n| format!("line {n}\n")).collect::<String>();
    let now = std::time::Instant::now();
    for (cols, rows) in [
        (24, 10),
        (40, 12),
        (80, 24),
        (90, 24),
        (100, 30),
        (120, 10),
        (200, 60),
    ] {
        for count in [1usize, 3, 6, 9, 20, 40] {
            let snapshot = snapshot_with(count, "task");
            for selected in [0, 1, count / 2, count] {
                let mut view = view_of(&snapshot, count, now, |index| {
                    Some(if index % 4 == 2 {
                        question.into()
                    } else {
                        long.clone()
                    })
                });
                view.selected = selected;
                let (buffer, layout, boxes) = draw(&view, &snapshot, cols, rows, true);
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
                        title.contains(&(index + 1).to_string()),
                        "{context}: {title:?}"
                    );
                }
                for (at, (rect, _)) in boxes.iter().enumerate().skip(1) {
                    assert!(
                        rect.bottom() <= layout.rail.bottom() && rect.right() <= cols,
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
    let view = view_of(&snapshot, 4, std::time::Instant::now(), |_| None);
    assert_eq!(rail_order(&view, &snapshot), vec![3, 2, 1, 4]);
    let (buffer, layout, _) = draw(&view, &snapshot, 130, 34, false);
    let text = screen_text(&buffer);
    for label in [
        "4 task",
        "3 task",
        "2 task",
        "5 task",
        "NEEDS YOU 0:00",
        "done now",
        "idle",
    ] {
        assert!(text.contains(label), "{label} is missing:\n{text}");
    }
    assert!(row_text(&buffer, 0).contains(" 1 NEEDS YOU "), "{text}");
    // The trunk is heavy from the header down to the agent that waits.
    let trunk = |y: u16| buffer[(layout.rail.x, y)].symbol().to_owned();
    assert_eq!(trunk(0), "┃");
    assert_eq!(trunk(1), "┣");
    assert_eq!(trunk(layout.rail.bottom() - 1), "│");
    let alert = tokens().alert;
    let bar = (layout.rail.x + 4..130)
        .filter(|x| buffer[(*x, 1)].bg == alert)
        .count();
    assert_eq!(
        bar,
        usize::from(layout.rail.width - 4),
        "the alarm is a solid bar"
    );
}

#[test]
fn the_rail_spends_its_rows_on_agents_first() {
    let area = Rect::new(80, 1, 40, 20);
    let quiet = Wants {
        detail: 1,
        ..Wants::default()
    };
    let asking = Wants {
        asking: true,
        detail: 7,
        busy: true,
        ..Wants::default()
    };
    let heights = |plan: &RailPlan| {
        plan.cards
            .iter()
            .map(|(_, rect, _)| rect.height)
            .collect::<Vec<_>>()
    };
    let plan = plan_rail(area, false, &[asking, quiet, quiet], 1);
    assert_eq!(heights(&plan), vec![8, 2, 2], "room for all");
    assert_eq!(plan.feed, Rect::new(80, 20, 40, 1), "news on the last row");
    let short = Rect::new(80, 1, 40, 6);
    let plan = plan_rail(short, false, &[asking, quiet, quiet], 1);
    assert_eq!(
        heights(&plan),
        vec![2, 2, 1],
        "a question that does not fit whole gets a row first"
    );
    let chosen = Wants {
        selected: true,
        ..asking
    };
    let plan = plan_rail(short, false, &[chosen, quiet, quiet], 1);
    assert_eq!(
        heights(&plan),
        vec![3, 1, 1],
        "the selected card comes first"
    );
    assert_eq!(plan.feed.height, 1);

    // Spare rows become live screens, busy agents first, then news.
    let busy = Wants {
        detail: 1,
        tail: 14,
        busy: true,
        ..Wants::default()
    };
    let settled = Wants {
        busy: false,
        ..busy
    };
    let plan = plan_rail(area, false, &[busy, settled], 1);
    assert_eq!(
        plan.cards.iter().map(|card| card.2).collect::<Vec<_>>(),
        vec![7, 6]
    );
    let plan = plan_rail(Rect::new(80, 1, 40, 12), false, &[busy, settled], 1);
    assert_eq!(
        plan.cards.iter().map(|card| card.2).collect::<Vec<_>>(),
        vec![5, 0]
    );

    // More agents than rows: more columns, and no agent is left out.
    let plan = plan_rail(short, false, &[quiet; 17], 5);
    assert_eq!(
        (plan.columns.len(), plan.cards.len(), plan.hidden),
        (3, 17, 0)
    );
    assert!(plan.feed.is_empty());
    // Only a window too small for names scrolls, and follows the selection.
    let mut many = vec![quiet; 50];
    many[49].selected = true;
    let plan = plan_rail(Rect::new(0, 1, 12, 6), false, &many, 5);
    assert_eq!(plan.cards.len() + plan.hidden, 50);
    assert!(plan.cards.iter().any(|(card, _, _)| *card == 49));
    assert!(!plan.overflow.is_empty());
}

#[test]
fn news_is_pushed_transitions_and_not_first_sightings() {
    use crate::api::schema::AgentStatus;
    let mut state = board_state(1);
    assert!(board(&state).events.is_empty(), "first sight is not news");
    let mut snapshot = state.snapshot.as_deref().expect("snapshot").clone();
    // The client reports a seen completion as idle.
    snapshot.agents[0].agent_status = AgentStatus::Idle;
    snapshot.agents[0].name = Some("quick-count".into());
    state.set_snapshot(Box::new(snapshot.clone()));
    let seen = |state: &ClientShellState| {
        board(state)
            .events
            .iter()
            .map(|event| (event.name.clone(), event.news))
            .collect::<Vec<_>>()
    };
    let finished = ("quick-count".to_owned(), News::Finished);
    assert_eq!(
        seen(&state),
        vec![finished.clone()],
        "without a tick or a read"
    );
    snapshot.agents[0].agent_status = AgentStatus::Blocked;
    state.set_snapshot(Box::new(snapshot.clone()));
    snapshot.agents.clear();
    snapshot.panes.retain(|pane| pane.pane_id == "pane_1");
    state.set_snapshot(Box::new(snapshot));
    assert_eq!(
        seen(&state),
        vec![
            finished,
            ("quick-count".to_owned(), News::NeedsYou),
            ("quick-count".to_owned(), News::Closed),
        ]
    );
}

#[test]
fn news_takes_the_last_row_of_the_rail_and_the_beam_of_a_narrow_one() {
    let snapshot = snapshot_with(2, "task");
    let now = std::time::Instant::now();
    let mut view = view_of(&snapshot, 2, now, |_| None);
    let (buffer, layout, _) = draw(&view, &snapshot, 120, 30, true);
    assert!(
        row_text(&buffer, 29).contains("⌃b ? all keys"),
        "never a dead row"
    );
    view.events.push(BoardEvent {
        name: "asker".into(),
        news: News::NeedsYou,
        at: now,
    });
    if let Some(track) = view.tracks.get_mut("sub_1") {
        track.name = "asker".into();
    }
    let (buffer, _, _) = draw(&view, &snapshot, 120, 30, true);
    let last = row_text(&buffer, 29);
    assert!(
        last.contains("━ asker needs you") && last.ends_with("now "),
        "{last:?}"
    );
    assert_eq!(buffer[(layout.rail.x, 29)].symbol(), "│");
    let (buffer, layout, _) = draw(&view, &snapshot, 80, 24, true);
    let beam = row_text(&buffer, layout.beam().y);
    assert!(beam.contains(" asker needs you "), "{beam:?}");
    assert!(
        beam.contains(" agents 2 ") && beam.contains(" 1 NEEDS YOU "),
        "{beam:?}"
    );
}

/// Wires, clocks and traces move with time and with output, and nothing is
/// redrawn when none of them would look different.
#[test]
fn frames_are_only_drawn_when_something_moved() {
    use crate::api::schema::AgentStatus;
    use std::time::Duration;
    let start = std::time::Instant::now();
    let mut snapshot = snapshot_with(2, "task");
    snapshot.agents[0].agent_status = AgentStatus::Idle;
    snapshot.agents[1].agent_status = AgentStatus::Done;
    let mut view = view_of(&snapshot, 2, start, |_| Some("ready\n".into()));
    let frames = |view: &mut ClientBoardView, from: Duration, to: Duration| {
        let mut at = from;
        let mut drawn = 0;
        while at < to {
            drawn += usize::from(view.advance(start + at));
            at += Duration::from_millis(100);
        }
        drawn
    };
    let second = Duration::from_secs(1);
    assert_eq!(
        frames(&mut view, second, second * 59),
        0,
        "settled agents cost nothing"
    );
    assert_eq!(
        frames(&mut view, second * 59, second * 100),
        1,
        "done now, then done 1m"
    );

    // Silent work only ticks its clock, once a second for every agent.
    for agent in &mut snapshot.agents {
        agent.agent_status = AgentStatus::Working;
    }
    view.observe(&snapshot, start + second * 100);
    frames(&mut view, second * 100, second * 102);
    let drawn = frames(&mut view, second * 102, second * 112);
    assert!((9..=11).contains(&drawn), "{drawn} frames in ten seconds");

    // Output runs along the wire at five frames a second, then stops.
    view.set_screen("sub_0", "ready\nand working\n", start + second * 112);
    let drawn = frames(&mut view, second * 112, second * 113);
    assert!((4..=5).contains(&drawn), "{drawn} frames in one second");
    let drawn = frames(&mut view, second * 114, second * 124);
    assert!((9..=12).contains(&drawn), "{drawn} frames once it is quiet");

    // A read that shows nothing new is not a frame.
    view.advance(start + second * 125);
    view.receive("sub_0", "ready\nand working\n".into(), start + second * 125);
    assert!(!view.dirty);
    view.receive(
        "sub_0",
        "ready\nand working\nmore\n".into(),
        start + second * 125,
    );
    assert!(view.dirty);
}

#[test]
fn every_clock_ticks_on_the_same_frame() {
    use std::time::Duration;
    let start = std::time::Instant::now();
    let snapshot = snapshot_with(1, "task");
    let mut view = view_of(&snapshot, 1, start, |_| None);
    let early = start + Duration::from_millis(1900);
    let late = start + Duration::from_millis(2100);
    view.advance(start + Duration::from_millis(5950));
    assert_eq!((view.seconds(early), view.seconds(late)), (4, 3));
    view.advance(start + Duration::from_millis(6050));
    assert_eq!((view.seconds(early), view.seconds(late)), (5, 4));
    assert_eq!(live::clock(7), "0:07");
    assert_eq!(live::clock(724), "12:04");
    assert_eq!(live::clock(7269), "2:01:09");
    assert_eq!(
        [age(5), age(240), age(7200), age(200_000)],
        ["now", "4m", "2h", "2d"]
    );
}

#[test]
fn wires_carry_the_state_and_only_output_makes_them_move() {
    use crate::api::schema::AgentStatus;
    use std::time::Duration;
    let start = std::time::Instant::now();
    let mut snapshot = snapshot_with(1, "task");
    let mut wire = |status: AgentStatus| {
        snapshot.agents[0].agent_status = status;
        let view = view_of(&snapshot, 1, start, |_| Some("ready\n".into()));
        let (buffer, layout, boxes) = draw(&view, &snapshot, 120, 30, true);
        let y = boxes[1].0.y;
        (0..4)
            .map(|x| buffer[(layout.rail.x + x, y)].symbol())
            .collect::<String>()
    };
    assert_eq!(wire(AgentStatus::Blocked), "┣━━━");
    assert_eq!(wire(AgentStatus::Working), "├───");
    assert_eq!(wire(AgentStatus::Done), "├──✓");
    assert_eq!(wire(AgentStatus::Idle), "├╌╌╌");

    snapshot.agents[0].agent_status = AgentStatus::Working;
    let mut view = view_of(&snapshot, 1, start, |_| Some("ready\n".into()));
    view.set_screen("sub_0", "ready\nnew output\n", start);
    let mut seen = Vec::new();
    for step in 0..3u32 {
        view.advance(start + Duration::from_millis(200) * step);
        let (buffer, layout, boxes) = draw(&view, &snapshot, 120, 30, true);
        let at = (1..4).find(|x| buffer[(layout.rail.x + x, boxes[1].0.y)].symbol() == "━");
        seen.push(at.expect("a pulse"));
    }
    assert_eq!(seen, vec![3, 2, 1], "toward master");
}

#[test]
fn reads_follow_pushed_news_and_back_off_when_nothing_changes() {
    use crate::api::schema::AgentStatus;
    use std::time::Duration;
    let start = std::time::Instant::now();
    let mut snapshot = snapshot_with(3, "task");
    for agent in &mut snapshot.agents {
        agent.agent_status = AgentStatus::Idle;
    }
    let mut view = view_of(&snapshot, 3, start, |_| None);
    let reads = |view: &mut ClientBoardView, from: u64, to: u64| {
        let mut count = 0;
        for at in (from..to).step_by(100) {
            let now = start + Duration::from_millis(at);
            for pane_id in view.due_reads(now, true) {
                assert_ne!(pane_id, "pane_1", "master streams");
                view.receive(&pane_id, "ready\n".into(), now);
                count += 1;
            }
        }
        count
    };
    assert_eq!(reads(&mut view, 0, 100), 3, "everything once, at first");
    reads(&mut view, 100, 60_000);
    let idle = reads(&mut view, 60_000, 120_000);
    assert!(idle <= 33, "{idle} reads a minute for three idle agents");

    // A pushed change is read at the next tick.
    snapshot.agents[0].terminal_title = Some("now busy".into());
    let at = Duration::from_secs(120);
    view.observe(&snapshot, start + at);
    assert!(view
        .due_reads(start + at, true)
        .contains(&"sub_0".to_owned()));
    // However fast the pushes come, reads keep their distance.
    let mut flood = 0;
    for step in 0..100u64 {
        let now = start + at + Duration::from_millis(step * 10);
        snapshot.agents[1].terminal_title = Some(format!("spin {step}"));
        view.observe(&snapshot, now);
        flood += view
            .due_reads(now, true)
            .iter()
            .filter(|pane| *pane == "sub_1")
            .count();
    }
    assert!(flood <= 5, "{flood} reads in one second of pushes");
}

#[test]
fn fewer_colors_and_no_color_keep_the_alarm_and_the_selection() {
    use ratatui::style::Color;
    let env = |pairs: &'static [(&'static str, &'static str)]| {
        ColorLevel::detect(move |name| {
            pairs
                .iter()
                .find(|(key, _)| *key == name)
                .map(|(_, value)| (*value).to_owned())
        })
    };
    assert_eq!(env(&[("COLORTERM", "truecolor")]), ColorLevel::True);
    assert_eq!(env(&[("TERM", "xterm-ghostty")]), ColorLevel::True);
    assert_eq!(env(&[("TERM", "xterm-256color")]), ColorLevel::Ansi256);
    assert_eq!(env(&[("TERM", "xterm")]), ColorLevel::Ansi16);
    assert_eq!(
        env(&[("NO_COLOR", "1"), ("COLORTERM", "truecolor")]),
        ColorLevel::None
    );
    assert_eq!(
        env(&[("NO_COLOR", ""), ("COLORTERM", "truecolor")]),
        ColorLevel::True
    );

    let mut snapshot = snapshot_with(2, "task");
    snapshot.agents[0].agent_status = crate::api::schema::AgentStatus::Blocked;
    snapshot.agents[1].agent_status = crate::api::schema::AgentStatus::Idle;
    let mut view = view_of(&snapshot, 2, std::time::Instant::now(), |_| None);
    view.selected = 2;
    for level in [ColorLevel::Ansi256, ColorLevel::Ansi16, ColorLevel::None] {
        let area = Rect::new(0, 0, 120, 30);
        let layout = board_layout(area, 2);
        let mut buffer = Buffer::empty(area);
        let tokens = tokens().for_level(level);
        let boxes = render_board(&mut buffer, &layout, &view, &snapshot, &tokens, false, true);
        theme::fit(&mut buffer, area, level);
        for cell in buffer.content() {
            for color in [cell.fg, cell.bg] {
                let shown = match (level, color) {
                    (_, Color::Reset) => true,
                    (ColorLevel::Ansi256, Color::Indexed(_)) => true,
                    (ColorLevel::Ansi16, Color::Indexed(index)) => index < 16,
                    _ => false,
                };
                assert!(shown, "{level:?} cannot show {color:?}");
            }
        }
        for (rect, index) in &boxes[1..] {
            let stands_out = (rect.x..rect.right()).any(|x| {
                let cell = &buffer[(x, rect.y)];
                cell.bg != Color::Reset || cell.modifier.contains(Modifier::REVERSED)
            });
            assert!(stands_out, "{level:?}: card {index} keeps its fill");
        }
    }
}

/// Every token can be read on the terminal's own background, in dark and
/// light, even when the theme was made for the other one.
#[test]
fn tokens_stay_legible_on_any_background() {
    use crate::terminal_theme::{RgbColor, TerminalTheme};
    use ratatui::style::Color;
    let backgrounds = [(0, 0, 0), (24, 24, 37), (253, 246, 227), (255, 255, 255)];
    let palettes = [
        Palette::catppuccin(),
        Palette::catppuccin_latte(),
        Palette::nord(),
        Palette::terminal(),
    ];
    for (r, g, b) in backgrounds {
        let background = RgbColor { r, g, b };
        let host = TerminalTheme {
            background: Some(background),
            ..TerminalTheme::default()
        };
        for palette in &palettes {
            let tokens = Tokens::new(palette, &host);
            for (color, floor) in [
                (tokens.ink, 6.9),
                (tokens.muted, 4.9),
                (tokens.faint, 3.3),
                (tokens.focus, 3.4),
                (tokens.live, 2.9),
                (tokens.done, 2.9),
                (tokens.alert, 3.4),
            ] {
                if let Color::Rgb(r, g, b) = color {
                    let ratio = RgbColor { r, g, b }.contrast_ratio(background);
                    assert!(ratio >= floor, "{color:?} on {background:?}: {ratio}");
                }
            }
        }
    }
}

#[test]
fn the_zoomed_header_stays_live_and_tells_who_is_waiting() {
    use crate::api::schema::AgentStatus;
    let mut state = board_state(2);
    press_prefix(&mut state, KeyCode::Char('2'));
    focus(&mut state, "sub_0");
    assert!(!state.board_shown());
    let header = |state: &mut ClientShellState| {
        let frame = state.compose(120, 30).expect("frame");
        row_text(&frame.to_ratatui_buffer().expect("buffer"), 0)
    };
    let text = header(&mut state);
    assert!(text.contains(" ‹ board  2 task working 0:00"), "{text:?}");
    assert!(text.contains(" 1 NEEDS YOU "), "{text:?}");
    let mut snapshot = state.snapshot.as_deref().expect("snapshot").clone();
    snapshot.agents[0].agent_status = AgentStatus::Done;
    snapshot.agents[1].agent_status = AgentStatus::Working;
    state.set_snapshot(Box::new(snapshot));
    let text = header(&mut state);
    assert!(
        text.contains("2 task done now") && !text.contains("NEEDS YOU"),
        "{text:?}"
    );
    let mut outcome = ClientShellInput::default();
    state.tick_board(
        std::time::Instant::now() + std::time::Duration::from_secs(3),
        &mut outcome,
    );
    assert!(
        outcome.actions.is_empty(),
        "a zoom reads no screens behind it"
    );
}

#[test]
fn one_machine_that_is_not_there_yet_gets_a_quiet_screen() {
    let mut state = ClientShellState::new(ClientShellConfig::from_config(
        &crate::config::Config::default(),
    ));
    state.board = true;
    for (cols, rows) in [(1, 1), (20, 3), (120, 30)] {
        let frame = state.compose(cols, rows).expect("frame");
        let text = screen_text(&frame.to_ratatui_buffer().expect("buffer"));
        if cols == 120 {
            assert!(text.contains("┣━━ Orchestrator"), "{text}");
        }
    }
}

#[path = "shots.rs"]
mod shots;
