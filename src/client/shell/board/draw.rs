//! Drawing the board. Nothing in here keeps state or reads a clock, so a
//! frame is a function of the view, the snapshot and the window.

use super::*;
use crate::api::schema::AgentStatus;
use crate::fork_identity::PRODUCT_NAME;

/// The mark in front of the name: a wire leaving the trunk.
const MARK: &str = "┣━";

/// Draws one row of untrusted text, never past `max_width` columns. Returns
/// the column after it.
fn put(buffer: &mut Buffer, x: u16, y: u16, max_width: u16, text: &str, style: Style) -> u16 {
    let area = buffer.area;
    if max_width == 0 || y < area.y || y >= area.bottom() || x < area.x || x >= area.right() {
        return x;
    }
    let max_width = max_width.min(area.right() - x) as usize;
    let text = crate::ui::truncate_end(&crate::ui::sanitize_line(text), max_width);
    let (end, _) = buffer.set_stringn(x, y, &text, max_width, style);
    end
}

fn width_of(text: &str) -> u16 {
    crate::ui::drawn_width(text).min(u16::MAX as usize) as u16
}

fn ink(color: ratatui::style::Color) -> Style {
    Style::default().fg(color)
}

fn bold(color: ratatui::style::Color) -> Style {
    ink(color).add_modifier(Modifier::BOLD)
}

fn filled(fg: ratatui::style::Color, bg: ratatui::style::Color) -> Style {
    bold(fg).bg(bg)
}

/// What a pane's state reads as: a word, then a clock or an age.
fn state_words(track: Option<&Track>, view: &ClientBoardView) -> (&'static str, String) {
    let Some(track) = track else {
        return ("", String::new());
    };
    let word = match track.status {
        Some(AgentStatus::Working) => "working",
        Some(AgentStatus::Blocked) => "NEEDS YOU",
        Some(AgentStatus::Done) => "done",
        Some(AgentStatus::Idle) if track.is_done() => "done",
        Some(AgentStatus::Idle) => "idle",
        Some(AgentStatus::Unknown) => "…",
        None => "shell",
    };
    (word, track.clock(view))
}

fn spaced(word: &str, clock: &str) -> String {
    if clock.is_empty() {
        word.to_owned()
    } else {
        format!("{word} {clock}")
    }
}

/// Agents on the rail in a given state. Master has the header to itself.
fn count(board: &ClientBoardView, wanted: impl Fn(&Track) -> bool) -> usize {
    board
        .pane_ids
        .iter()
        .skip(1)
        .filter_map(|id| board.track(id))
        .filter(|track| wanted(track))
        .count()
}

/// Counts worth a glance, most urgent first. The alarm is a solid chip.
fn tallies(board: &ClientBoardView, tokens: &Tokens) -> Vec<(String, Style)> {
    let mut parts = Vec::new();
    let blocked = count(board, |track| track.status == Some(AgentStatus::Blocked));
    if blocked > 0 {
        let verb = if blocked == 1 { "NEEDS" } else { "NEED" };
        parts.push((
            format!(" {blocked} {verb} YOU "),
            filled(tokens.on_alert, tokens.alert),
        ));
    }
    let working = count(board, |track| track.status == Some(AgentStatus::Working));
    let done = count(board, Track::is_done);
    for (n, label, color) in [
        (working, "working", tokens.live),
        (done, "done", tokens.done),
    ] {
        if n > 0 {
            parts.push((format!("{n} {label}"), ink(color)));
        }
    }
    parts
}

/// Draws parts against the right edge, dropping from the end what does not
/// fit after `from`. Returns where they start.
fn put_right(
    buffer: &mut Buffer,
    from: u16,
    right: u16,
    y: u16,
    mut parts: Vec<(String, Style)>,
) -> u16 {
    const GAP: u16 = 2;
    let total = |parts: &[(String, Style)]| {
        parts
            .iter()
            .map(|(text, _)| width_of(text) + GAP)
            .sum::<u16>()
            .saturating_sub(GAP)
    };
    while !parts.is_empty() && from + GAP + total(&parts) > right {
        parts.pop();
    }
    let start = right.saturating_sub(total(&parts));
    let mut x = start;
    for (text, style) in parts {
        x = put(buffer, x, y, right.saturating_sub(x), &text, style) + GAP;
    }
    start
}

/// Draws the board and returns what can be clicked, master's box first. With
/// `live`, master's content is left for its streamed surface.
pub(in crate::client::shell) fn render_board(
    buffer: &mut Buffer,
    layout: &BoardLayout,
    board: &ClientBoardView,
    snapshot: &ClientShellSnapshot,
    tokens: &Tokens,
    prefix: bool,
    live: bool,
) -> Vec<(Rect, usize)> {
    let area = buffer.area;
    let mut boxes = Vec::new();
    if area.is_empty() {
        return boxes;
    }
    clear(buffer, area, tokens);
    render_header(buffer, layout, board, tokens, prefix);
    if let Some(master) = board.pane_ids.first() {
        if !live {
            render_polled_master(buffer, layout.master, board, master, tokens);
        }
        boxes.push((layout.master, 0));
    }
    if !layout.rail.is_empty() {
        render_rail(buffer, layout, board, snapshot, tokens, &mut boxes);
    }
    boxes
}

fn clear(buffer: &mut Buffer, area: Rect, tokens: &Tokens) {
    for y in area.y..area.bottom() {
        for x in area.x..area.right() {
            // Reset, not patch: a patched style keeps attributes such as dim
            // from whatever was drawn underneath.
            let cell = &mut buffer[(x, y)];
            cell.reset();
            cell.set_style(ink(tokens.ink));
        }
    }
}

/// The wordmark, then master and its state, then how to reach the agents.
/// Beside the rail, its own title and tallies close the row.
fn render_header(
    buffer: &mut Buffer,
    layout: &BoardLayout,
    board: &ClientBoardView,
    tokens: &Tokens,
    prefix: bool,
) {
    let row = layout.header;
    if row.is_empty() {
        return;
    }
    let beside = !layout.rail.is_empty() && !layout.stacked;
    let right = if beside { layout.rail.x } else { row.right() };
    let on_master = board.selected == 0;
    let room = |x: u16| right.saturating_sub(x);
    let mut x = put(
        buffer,
        row.x + 1,
        row.y,
        room(row.x + 1),
        MARK,
        bold(tokens.focus),
    );
    x = put(
        buffer,
        x + 1,
        row.y,
        room(x + 1),
        PRODUCT_NAME,
        bold(tokens.focus),
    );
    let track = board.pane_ids.first().and_then(|id| board.track(id));
    let name_style = if on_master {
        bold(tokens.ink)
    } else {
        ink(tokens.faint)
    };
    x = put(buffer, x + 2, row.y, room(x + 2), "master", name_style);
    let (word, clock) = state_words(track, board);
    match track.and_then(|track| track.status) {
        Some(AgentStatus::Blocked) => {
            let text = format!(" {} ", spaced(word, &clock));
            let style = filled(tokens.on_alert, tokens.alert);
            x = put(buffer, x + 1, row.y, room(x + 1), &text, style);
        }
        Some(status) => {
            let style = ink(tokens.status(Some(status)));
            x = put(
                buffer,
                x + 1,
                row.y,
                room(x + 1),
                &spaced(word, &clock),
                style,
            );
        }
        None => {}
    }
    // The last hint is the short form for narrow screens.
    let subagents = board.pane_ids.len().saturating_sub(1);
    let hints: &[&str] = if subagents == 0 {
        &["agents you start appear here", "no agents"]
    } else if prefix {
        &["⇥ agents   2-9 zoom   1 master", "⇥ agents"]
    } else if !on_master {
        &["⇥ next   ⏎ zoom   esc master", "esc master"]
    } else {
        &["⌃b ⇥ agents   ⌃b 2-9 zoom", "⌃b ⇥ agents"]
    };
    let style = if prefix {
        bold(tokens.focus)
    } else {
        ink(tokens.faint)
    };
    for hint in hints {
        if x + 2 + width_of(hint) < right {
            put_right(
                buffer,
                x,
                right.saturating_sub(1),
                row.y,
                vec![((*hint).to_owned(), style)],
            );
            break;
        }
    }
    if beside {
        let from = layout.rail.x + 2;
        let from = put(
            buffer,
            from,
            row.y,
            row.right().saturating_sub(from),
            "agents",
            agents_style(board, tokens),
        );
        let from = put(
            buffer,
            from + 1,
            row.y,
            row.right().saturating_sub(from + 1),
            &subagents.to_string(),
            ink(tokens.faint),
        );
        put_right(
            buffer,
            from,
            row.right().saturating_sub(1),
            row.y,
            tallies(board, tokens),
        );
    }
}

fn agents_style(board: &ClientBoardView, tokens: &Tokens) -> Style {
    if board.selected > 0 {
        bold(tokens.focus)
    } else {
        bold(tokens.muted)
    }
}

/// Every agent, most urgent first, each on its wire.
fn render_rail(
    buffer: &mut Buffer,
    layout: &BoardLayout,
    board: &ClientBoardView,
    snapshot: &ClientShellSnapshot,
    tokens: &Tokens,
    hits: &mut Vec<(Rect, usize)>,
) {
    let order = rail_order(board, snapshot);
    let area = layout.cards();
    let column = column_width(area, layout.stacked, order.len());
    let wants = order
        .iter()
        .map(|index| wants(board, *index, column))
        .collect::<Vec<_>>();
    let news = if layout.stacked {
        0
    } else {
        board.events.len().max(1)
    };
    let plan = plan_rail(area, layout.stacked, &wants, news);
    let alarm = if board.beat() {
        tokens.alert_rest
    } else {
        tokens.alert
    };
    let blocked = |index: usize| {
        board
            .pane_ids
            .get(index)
            .and_then(|id| board.track(id))
            .is_some_and(|track| track.status == Some(AgentStatus::Blocked))
    };
    // The trunk, red from the top down to the last agent that needs the user.
    for (x, width) in &plan.columns {
        let alarmed = plan
            .cards
            .iter()
            .filter(|(card, rect, _)| rect.x == *x && blocked(order[*card]))
            .map(|(_, rect, _)| rect.bottom())
            .max()
            .unwrap_or(0);
        // Beside master the trunk starts in the header.
        let top = if layout.stacked {
            area.y
        } else {
            layout.header.y
        };
        for y in top..area.bottom() {
            let (glyph, style) = if y < alarmed {
                ("┃", ink(alarm))
            } else {
                ("│", ink(tokens.line))
            };
            if *width > 0 {
                put(buffer, *x, y, 1, glyph, style);
            }
        }
    }
    let beam = layout.beam();
    if layout.stacked && !beam.is_empty() {
        let any = (1..board.pane_ids.len()).any(blocked);
        render_beam(buffer, beam, board, tokens, any.then_some(alarm));
        for (x, _) in &plan.columns {
            let cell = &mut buffer[(*x, beam.y)];
            let tee = if cell.symbol() == "━" { "┳" } else { "┬" };
            if matches!(cell.symbol(), "━" | "─") {
                cell.set_symbol(tee);
            }
        }
    }
    for (card, rect, tail) in &plan.cards {
        let index = order[*card];
        render_card(buffer, *rect, *tail, board, index, tokens, alarm);
        hits.push((*rect, index));
    }
    if plan.hidden > 0 {
        let cell = plan.overflow;
        let text = format!("+{} more", plan.hidden);
        put(
            buffer,
            cell.x + 2,
            cell.y,
            cell.width.saturating_sub(2),
            &text,
            ink(tokens.faint),
        );
    }
    render_feed(buffer, &plan, board, tokens);
}

fn wants(board: &ClientBoardView, index: usize, width: u16) -> Wants {
    let selected = index == board.selected;
    let Some(track) = board.pane_ids.get(index).and_then(|id| board.track(id)) else {
        return Wants {
            detail: 1,
            selected,
            ..Wants::default()
        };
    };
    let detail = match &track.question {
        Some(question) => {
            let prompt = question.prompt.as_deref().unwrap_or(WAITING);
            let prompt = wrapped(prompt, detail_room(board, width), 3).len();
            (prompt + question.options.len() + 1) as u16
        }
        None => summary(track, detail_room(board, width)).len() as u16,
    };
    let tail = if track.question.is_some() {
        0
    } else {
        let rows = tail_rows(track, detail_room(board, width), TAIL_LIMIT).len();
        (rows as u16).saturating_sub(u16::from(track.echoes()))
    };
    Wants {
        detail,
        tail,
        selected,
        asking: track.status == Some(AgentStatus::Blocked),
        busy: matches!(
            track.status,
            Some(AgentStatus::Working | AgentStatus::Blocked)
        ),
    }
}

const WAITING: &str = "Waiting for your answer";

/// Digits reserved for numbers, so names line up.
fn number_digits(board: &ClientBoardView, width: u16) -> usize {
    if width >= 12 {
        board.pane_ids.len().to_string().len()
    } else {
        0
    }
}

/// Columns a card's details are indented by, under its name.
fn detail_indent(board: &ClientBoardView, width: u16) -> u16 {
    match width {
        0..20 => 2,
        20..34 => 4,
        _ => 6 + number_digits(board, width) as u16,
    }
}

fn detail_room(board: &ClientBoardView, width: u16) -> u16 {
    width.saturating_sub(detail_indent(board, width) + 1)
}

/// What an agent is doing, or what it came back with. Work in progress keeps
/// to one row, so the rail does not jump while it runs.
fn summary(track: &Track, room: u16) -> Vec<String> {
    let text = match (&track.activity, track.status) {
        (Some(activity), _) => activity.as_str(),
        (None, Some(AgentStatus::Blocked)) => WAITING,
        (None, _) if track.has_screen() => "blank screen",
        (None, _) => "connecting",
    };
    if track.is_done() {
        wrapped(text, room, 3)
    } else {
        vec![text.to_owned()]
    }
}

/// Text in at most `limit` rows. A word longer than a row breaks, and what
/// is left over stays on the last row, for `put` to cut.
fn wrapped(text: &str, room: u16, limit: usize) -> Vec<String> {
    let room = room.max(8);
    let mut rows = Vec::new();
    let mut row = String::new();
    for word in crate::ui::sanitize_line(text).split_whitespace() {
        let joined = usize::from(width_of(&row)) + usize::from(width_of(word)) + 1;
        if !row.is_empty() && joined > usize::from(room) && rows.len() + 1 < limit {
            rows.push(std::mem::take(&mut row));
        }
        if !row.is_empty() {
            row.push(' ');
        }
        row.push_str(word);
        while width_of(&row) > room && rows.len() + 1 < limit {
            let (fits, rest) = crate::ui::split_at_width(&row, usize::from(room));
            let rest = rest.to_owned();
            rows.push(fits.to_owned());
            row = rest;
        }
    }
    rows.push(row);
    rows
}

/// The last rows of a screen at the card's width, and whether each is part of
/// its newest line. The screen is usually several times wider than the card,
/// so sentences wrap and only output and code are cut. The oldest line gets
/// the rows that are left, from its start.
fn tail_rows(track: &Track, room: u16, count: usize) -> Vec<(String, bool)> {
    let mut groups = Vec::new();
    let mut left = count;
    for (age, line) in track.tail(count).into_iter().rev().enumerate() {
        if left == 0 {
            break;
        }
        let rows = tail_line(&line.plain, room, left);
        left -= rows.len();
        groups.push(rows.into_iter().map(move |row| (row, age == 0)));
    }
    groups.into_iter().rev().flatten().collect()
}

/// Deeper indents than this are the pane's layout, which the card is too
/// narrow for.
const TAIL_INDENT: usize = 4;
/// Rows one sentence of a tail may take.
const TAIL_WRAP: usize = 6;

fn tail_line(line: &str, room: u16, limit: usize) -> Vec<String> {
    let line = line.trim_end();
    let text = line.trim_start();
    let indent = crate::ui::drawn_width(&line[..line.len() - text.len()]);
    let pad = |columns: usize| " ".repeat(columns);
    if let Some(result) = text.strip_prefix('⎿') {
        return vec![format!("{}⎿  {}", pad(indent.min(2)), result.trim_start())];
    }
    if indent >= TAIL_INDENT {
        return vec![pad(TAIL_INDENT) + text];
    }
    // Later rows line up with the text after a bullet.
    let (mark, text) = match text.split_once(' ') {
        Some((mark, rest)) if width_of(mark) == 1 && !mark.contains(char::is_alphanumeric) => {
            (format!("{mark} "), rest)
        }
        _ => (String::new(), text),
    };
    let first = pad(indent) + &mark;
    let hang = pad(usize::from(width_of(&first)));
    wrapped(
        text,
        room.saturating_sub(width_of(&first)),
        limit.min(TAIL_WRAP),
    )
    .into_iter()
    .enumerate()
    .map(|(at, row)| if at == 0 { &first } else { &hang }.to_owned() + &row)
    .collect()
}

/// The wire from the trunk to an agent, which is its status: heavy when it
/// needs the user, flowing toward master while output arrives, dashed when
/// nothing is happening.
fn wire(
    track: Option<&Track>,
    board: &ClientBoardView,
    tokens: &Tokens,
    alarm: ratatui::style::Color,
) -> [(&'static str, Style); 4] {
    let quiet = ink(tokens.line);
    let status = track.and_then(|track| track.status);
    let color = ink(tokens.status(status));
    match status {
        Some(AgentStatus::Blocked) => {
            let style = ink(alarm);
            [("┣", style), ("━", style), ("━", style), ("━", style)]
        }
        Some(AgentStatus::Working) => {
            let mut cells = [("├", quiet), ("─", color), ("─", color), ("─", color)];
            if let Some(step) = track.and_then(|track| track.flow(board)) {
                cells[3 - step].0 = "━";
            }
            cells
        }
        _ if track.is_some_and(Track::is_done) => [
            ("├", quiet),
            ("─", quiet),
            ("─", quiet),
            ("✓", ink(tokens.done)),
        ],
        Some(AgentStatus::Unknown) => [("├", quiet), ("╌", quiet), ("╌", quiet), ("?", color)],
        Some(AgentStatus::Idle | AgentStatus::Done) => {
            [("├", quiet), ("╌", quiet), ("╌", quiet), ("╌", quiet)]
        }
        None => [("├", quiet), ("─", quiet), ("─", quiet), ("$", color)],
    }
}

/// One agent: its wire, number, name, trace and clock, and below them its
/// question or activity and the tail of its screen, as far as there is room.
fn render_card(
    buffer: &mut Buffer,
    rect: Rect,
    tail: u16,
    board: &ClientBoardView,
    index: usize,
    tokens: &Tokens,
    alarm: ratatui::style::Color,
) {
    if rect.is_empty() {
        return;
    }
    let track = board.pane_ids.get(index).and_then(|id| board.track(id));
    let status = track.and_then(|track| track.status);
    let blocked = status == Some(AgentStatus::Blocked);
    let selected = index == board.selected;
    let y = rect.y;
    let right = rect.right().saturating_sub(1);

    // A selected card is a tinted slab, a changed one glows and settles.
    let flash = track.and_then(|track| track.flash(board));
    let slab = selected.then(|| tokens.wash(tokens.focus, 0.16)).flatten();
    if let Some(slab) = slab {
        fill(buffer, after(rect, 1), slab);
    }
    if let Some(level) = flash {
        let glow = tokens.wash(tokens.status(status), 0.09 * f32::from(level));
        if let Some(glow) = glow {
            fill(buffer, after(Rect::new(rect.x, y, rect.width, 1), 1), glow);
        }
    }

    let wire = wire(track, board, tokens, alarm);
    let wire_len = match rect.width {
        0..9 => 1,
        9..26 => 2,
        _ => 4,
    };
    // A short wire keeps the junction and the end, which tell the state.
    let cells = if wire_len == 2 {
        vec![wire[0], wire[3]]
    } else {
        wire[..wire_len].to_vec()
    };
    for (offset, (glyph, style)) in cells.into_iter().enumerate() {
        put(buffer, rect.x + offset as u16, y, 1, glyph, style);
    }
    if selected {
        for row in rect.y..rect.bottom() {
            let glyph = if row == rect.y { "┣" } else { "┃" };
            put(buffer, rect.x, row, 1, glyph, bold(tokens.focus));
        }
    }

    let start = rect.x + wire_len as u16;
    if blocked {
        let bar = Rect::new(start, y, rect.right().saturating_sub(start), 1);
        fill(buffer, bar, tokens.alert);
    }
    let on_bar = |style: Style| {
        if blocked {
            filled(tokens.on_alert, tokens.alert)
        } else {
            style
        }
    };
    let pad = u16::from(rect.width >= 9);
    // Numbers line up once any of them has two digits.
    let digits = number_digits(board, rect.width);
    let number = format!("{:>digits$}", index + 1);
    let mut x = start + pad;

    // The state on the right. In a narrow card the name matters more than
    // the word, so only the clock stays, and then not even that.
    let (word, clock) = state_words(track, board);
    let full = match status {
        // The wire already says working, so the clock stands alone.
        Some(AgentStatus::Working) => clock.clone(),
        _ => spaced(word, &clock),
    };
    let short = if clock.is_empty() {
        word.to_owned()
    } else {
        clock
    };
    let name = track.map_or("", |track| track.name.as_str());
    let name_need = width_of(name).min(14) + width_of(&number) + 2;
    let state = [full, short]
        .into_iter()
        .find(|text| x + name_need + width_of(text) < right)
        .unwrap_or_default();
    let state_x = right.saturating_sub(width_of(&state));
    let state_style = match status {
        Some(AgentStatus::Working) => ink(tokens.live),
        _ if track.is_some_and(Track::is_done) => ink(tokens.done),
        _ => ink(tokens.faint),
    };
    put(
        buffer,
        state_x,
        y,
        right.saturating_sub(state_x),
        &state,
        on_bar(state_style),
    );
    let mut limit = if state.is_empty() {
        // One cell of air before the next column's trunk.
        right
    } else {
        state_x.saturating_sub(1)
    };

    // The last minute, in the same columns on every card.
    let cells = match rect.width {
        0..40 => 0,
        40..46 => 8,
        _ => TRACE_CELLS as u16,
    };
    const STATE_COLUMN: u16 = 8;
    if let Some(track) = track.filter(|_| cells > 0 && !blocked) {
        let trace_x = right.saturating_sub(STATE_COLUMN + 1 + cells);
        // A long name gives way, so the traces stay in one column.
        if trace_x + cells <= state_x {
            for (offset, (glyph, at)) in track.trace.glyphs(usize::from(cells)).enumerate() {
                let color = match at {
                    Some(AgentStatus::Working) => tokens.past,
                    Some(AgentStatus::Blocked) => tokens.alert_rest,
                    _ => tokens.faint,
                };
                put(buffer, trace_x + offset as u16, y, 1, glyph, ink(color));
            }
            limit = trace_x.saturating_sub(1);
        }
    }

    let key = if selected && !blocked {
        bold(tokens.focus)
    } else {
        ink(tokens.faint)
    };
    x = put(buffer, x, y, limit.saturating_sub(x), &number, on_bar(key));
    let settled = matches!(status, Some(AgentStatus::Idle | AgentStatus::Done) | None);
    let name_style = match (flash, settled) {
        _ if selected => {
            let style = bold(tokens.ink);
            if slab.is_none() {
                style.add_modifier(Modifier::REVERSED)
            } else {
                style
            }
        }
        (Some(_), _) => bold(tokens.status(status)),
        (None, true) => ink(tokens.muted),
        (None, false) => bold(tokens.ink),
    };
    if x < limit {
        x += 1;
        put(
            buffer,
            x,
            y,
            limit.saturating_sub(x),
            name,
            on_bar(name_style),
        );
    }

    // Details under the name.
    let left = rect.x + detail_indent(board, rect.width);
    let width = rect.right().saturating_sub(left + 1);
    let mut y = y + 1;
    let end = rect.bottom();
    let Some(track) = track else {
        return;
    };
    if let Some(question) = &track.question {
        if end.saturating_sub(y) == 1 {
            // One row: the question, and as many of its options as fit.
            let prompt = question.prompt.as_deref().unwrap_or("Pick one");
            let room = width.saturating_sub(12).max(width / 2);
            let mut x = put(buffer, left, y, room, prompt, bold(tokens.ink));
            for (number, option) in question.options.iter().enumerate() {
                let need = width_of(option) + 4;
                if x + need > left + width {
                    break;
                }
                x = put(
                    buffer,
                    x + 2,
                    y,
                    2,
                    &format!("{} ", number + 1),
                    bold(tokens.focus),
                );
                x = put(buffer, x, y, need, option, ink(tokens.muted));
            }
            return;
        }
        let prompt = question.prompt.as_deref().unwrap_or(WAITING);
        for row in wrapped(prompt, width, 3) {
            if y >= end {
                return;
            }
            put(buffer, left, y, width, &row, bold(tokens.ink));
            y += 1;
        }
        for (number, option) in question.options.iter().enumerate() {
            if y >= end {
                return;
            }
            let cap = if selected {
                filled(tokens.on_focus, tokens.focus)
            } else {
                bold(tokens.focus)
            };
            let x = put(buffer, left, y, width, &format!(" {} ", number + 1), cap);
            let room = (left + width).saturating_sub(x + 1);
            put(buffer, x + 1, y, room, option, ink(tokens.ink));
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
            put(buffer, left, y, width, &hint, bold(tokens.alert));
        }
        return;
    }
    let style = if blocked {
        bold(tokens.ink)
    } else if track.flow(board).is_some() {
        ink(tokens.ink)
    } else if track.activity.is_some() {
        ink(tokens.muted)
    } else {
        ink(tokens.faint)
    };
    let echo = tail > 0 && track.echoes();
    for row in summary(track, width) {
        if y < end && !echo {
            put(buffer, left, y, width, &row, style);
            y += 1;
        }
    }
    let quiet = if slab.is_some() {
        tokens.muted
    } else {
        tokens.faint
    };
    let room = (tail + u16::from(echo)).min(end.saturating_sub(y));
    for (row, newest) in tail_rows(track, width, usize::from(room)) {
        // An echoed newest line reads like any other agent's activity.
        let style = if echo && newest { style } else { ink(quiet) };
        put(buffer, left, y, width, &row, style);
        y += 1;
    }
}

fn after(rect: Rect, columns: u16) -> Rect {
    let columns = columns.min(rect.width);
    Rect::new(rect.x + columns, rect.y, rect.width - columns, rect.height)
}

fn fill(buffer: &mut Buffer, area: Rect, bg: ratatui::style::Color) {
    buffer.set_style(area.intersection(buffer.area), Style::default().bg(bg));
}

/// Red means now: once it was answered, the line about it is history.
fn news_parts(
    event: &BoardEvent,
    board: &ClientBoardView,
    tokens: &Tokens,
) -> (&'static str, &'static str, Style) {
    let waiting = || {
        board
            .tracks
            .values()
            .any(|track| track.name == event.name && track.status == Some(AgentStatus::Blocked))
    };
    match event.news {
        News::NeedsYou if waiting() => ("━", "needs you", bold(tokens.alert)),
        News::NeedsYou => ("━", "needed you", ink(tokens.faint)),
        News::Finished => ("✓", "finished", ink(tokens.done)),
        News::Started => ("─", "started", ink(tokens.live)),
        News::Closed => ("╌", "closed", ink(tokens.faint)),
    }
}

/// What happened, newest at the bottom, one line each.
fn render_feed(buffer: &mut Buffer, plan: &RailPlan, board: &ClientBoardView, tokens: &Tokens) {
    let area = after(plan.feed, 2);
    if area.width < 2 || area.height == 0 {
        return;
    }
    let right = area.right().saturating_sub(1);
    if board.events.is_empty() {
        let text = "⌃b ? all keys";
        put(
            buffer,
            area.x,
            area.bottom() - 1,
            area.width,
            text,
            ink(tokens.faint),
        );
        return;
    }
    let shown = board.events.len().min(usize::from(area.height));
    for (offset, event) in board.events.iter().rev().take(shown).enumerate() {
        let y = area.bottom() - 1 - offset as u16;
        let newest = offset == 0;
        let (glyph, verb, style) = news_parts(event, board, tokens);
        let age = age(board.seconds(event.at));
        let age_x = right.saturating_sub(width_of(&age));
        let x = put(buffer, area.x, y, 1, glyph, style) + 1;
        let verb_need = width_of(verb) + 1;
        let room = age_x.saturating_sub(x + 1 + verb_need);
        let name = if newest { tokens.ink } else { tokens.muted };
        let x = put(buffer, x, y, room, &event.name, ink(name)) + 1;
        put(buffer, x, y, age_x.saturating_sub(x + 1), verb, style);
        put(buffer, age_x, y, width_of(&age), &age, ink(tokens.faint));
    }
}

/// The trunk laid across a narrow window, with the rail's title, the tallies
/// and as much news as fits on it.
fn render_beam(
    buffer: &mut Buffer,
    row: Rect,
    board: &ClientBoardView,
    tokens: &Tokens,
    alarm: Option<ratatui::style::Color>,
) {
    let (glyph, style) = match alarm {
        Some(alarm) => ("━", ink(alarm)),
        None => ("─", ink(tokens.line)),
    };
    for x in row.x..row.right() {
        put(buffer, x, row.y, 1, glyph, style);
    }
    let title = format!(" agents {} ", board.pane_ids.len().saturating_sub(1));
    let mut x = put(
        buffer,
        row.x + 2,
        row.y,
        row.width.saturating_sub(3),
        &title,
        agents_style(board, tokens),
    );
    let parts = tallies(board, tokens)
        .into_iter()
        .map(|(text, style)| {
            let padded = if text.starts_with(' ') {
                text
            } else {
                format!(" {text} ")
            };
            (padded, style)
        })
        .collect::<Vec<_>>();
    // The line shows between parts.
    let start = put_right(buffer, x, row.right().saturating_sub(1), row.y, parts);
    for event in board.events.iter().rev() {
        let (_, verb, style) = news_parts(event, board, tokens);
        let name = crate::ui::truncate_end(&crate::ui::sanitize_line(&event.name), 20);
        let need = width_of(&name) + width_of(verb) + 3;
        if x + 1 + need + 1 > start {
            break;
        }
        x = put(
            buffer,
            x + 1,
            row.y,
            width_of(&name) + 2,
            &format!(" {name} "),
            ink(tokens.ink),
        );
        x = put(
            buffer,
            x,
            row.y,
            width_of(verb) + 1,
            &format!("{verb} "),
            style,
        );
    }
}

/// Master's last read screen, for the moments its live one is not there. One
/// read at another size wraps here instead of being cut.
fn render_polled_master(
    buffer: &mut Buffer,
    master: Rect,
    board: &ClientBoardView,
    pane_id: &str,
    tokens: &Tokens,
) {
    let content = master_content(master);
    if content.is_empty() {
        return;
    }
    let track = board.track(pane_id);
    let lines = track
        .map(|track| track.lines.as_slice())
        .unwrap_or_default();
    if lines.is_empty() {
        let waiting = if track.is_some_and(Track::has_screen) {
            "blank screen"
        } else {
            "connecting to master"
        };
        let x = content.x + content.width.saturating_sub(width_of(waiting)) / 2;
        let y = content.y + content.height / 2;
        put(
            buffer,
            x,
            y,
            content.right().saturating_sub(x),
            waiting,
            ink(tokens.faint),
        );
        return;
    }
    let lines = lines
        .iter()
        .flat_map(|line| wrap_line(line, content.width as usize))
        .collect::<Vec<StyledLine>>();
    let rows = content.height as usize;
    let shown = &lines[lines.len().saturating_sub(rows)..];
    let first = content.y + (rows - shown.len()) as u16;
    for (row, line) in shown.iter().enumerate() {
        draw_styled_line(
            buffer,
            content.x,
            first + row as u16,
            content.width,
            line,
            ink(tokens.ink),
        );
    }
}

/// The row above a zoomed agent: the way back, who this is and how it is
/// doing, then master and anyone waiting, since they are off screen.
pub(in crate::client::shell) fn render_zoom_header(
    buffer: &mut Buffer,
    row: Rect,
    board: &ClientBoardView,
    snapshot: &ClientShellSnapshot,
    tokens: &Tokens,
    hits: &mut ShellHitMap,
) {
    if row.is_empty() {
        return;
    }
    clear(buffer, row, tokens);
    let room = |x: u16| row.right().saturating_sub(x);
    let back = put(
        buffer,
        row.x,
        row.y,
        row.width,
        " ‹ board ",
        filled(tokens.on_focus, tokens.focus),
    );
    hits.board_return = Rect::new(row.x, row.y, back - row.x, 1);
    let mut x = back + 1;
    if let Some(pane_id) = snapshot.focused_pane_id.as_deref() {
        if let Some(index) = board.pane_ids.iter().position(|id| id == pane_id) {
            x = put(
                buffer,
                x,
                row.y,
                room(x),
                &format!("{} ", index + 1),
                ink(tokens.faint),
            );
        }
        let name = display_name(snapshot, pane_id);
        x = put(buffer, x, row.y, room(x).min(32), &name, bold(tokens.ink));
        let track = board.track(pane_id);
        let (word, clock) = state_words(track, board);
        let state = spaced(word, &clock);
        match track.and_then(|track| track.status) {
            Some(AgentStatus::Blocked) => {
                let style = filled(tokens.on_alert, tokens.alert);
                x = put(
                    buffer,
                    x + 1,
                    row.y,
                    room(x + 1),
                    &format!(" {state} "),
                    style,
                );
            }
            status => {
                let style = ink(tokens.status(status));
                x = put(buffer, x + 1, row.y, room(x + 1), &state, style);
            }
        }
        let task = snapshot
            .agents
            .iter()
            .find(|agent| agent.pane_id == pane_id)
            .map(|agent| agent_headline(snapshot, agent))
            .filter(|task| *task != name && task != "subagent");
        if let Some(task) = task {
            let limit = room(x + 2).saturating_sub(50).min(60);
            x = put(buffer, x + 2, row.y, limit, &task, ink(tokens.muted));
        }
    }
    let mut parts = Vec::new();
    let others = (0..board.pane_ids.len())
        .filter(|index| snapshot.focused_pane_id.as_ref() != board.pane_ids.get(*index))
        .filter_map(|index| board.track(&board.pane_ids[index]))
        .filter(|track| track.status == Some(AgentStatus::Blocked))
        .count();
    if others > 0 {
        let verb = if others == 1 { "NEEDS" } else { "NEED" };
        parts.push((
            format!(" {others} {verb} YOU "),
            filled(tokens.on_alert, tokens.alert),
        ));
    }
    parts.push(("⌃b space board".to_owned(), ink(tokens.faint)));
    if let Some(master) = board.pane_ids.first().and_then(|id| board.track(id)) {
        let (word, clock) = state_words(Some(master), board);
        if master.status.is_some() && master.status != Some(AgentStatus::Blocked) {
            parts.insert(
                parts.len() - 1,
                (
                    format!("master {}", spaced(word, &clock)),
                    ink(tokens.status(master.status)),
                ),
            );
        }
    }
    put_right(buffer, x, row.right().saturating_sub(1), row.y, parts);
}

/// The whole screen before there is a master to show.
pub(in crate::client::shell) fn render_offline(
    buffer: &mut Buffer,
    tokens: &Tokens,
    message: &str,
) {
    let area = buffer.area;
    if area.is_empty() {
        return;
    }
    clear(buffer, area, tokens);
    let width = (width_of(message) + 5).min(area.width);
    let x = area.x + (area.width - width) / 2;
    let y = area.y + area.height.saturating_sub(3) / 2;
    for row in 0..3 {
        let glyph = if row == 1 { "│" } else { "┣" };
        if y + row < area.bottom() {
            put(buffer, x, y + row, 1, glyph, bold(tokens.focus));
        }
    }
    let at = put(buffer, x + 1, y, width, "━━", bold(tokens.focus));
    put(buffer, at + 1, y, width, PRODUCT_NAME, bold(tokens.ink));
    put(buffer, x + 1, y + 2, 2, "╌╌", ink(tokens.line));
    put(buffer, x + 4, y + 2, width, message, ink(tokens.muted));
}
