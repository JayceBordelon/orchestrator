//! Reading an agent's screen: its styled lines, what it is doing, and the
//! question it is waiting on. Everything here is untrusted text, so control
//! characters and escape sequences never get past `parse_ansi`.

use super::*;

/// Options shown for a pending question. Digits 1 to 9 answer them.
const MAX_OPTIONS: usize = 9;

#[derive(Debug, PartialEq, Hash)]
pub(super) struct Question {
    pub(super) prompt: Option<String>,
    pub(super) options: Vec<String>,
}

const ACTION_GLYPHS: [char; 3] = ['⏺', '●', '•'];

const SPINNER_GLYPHS: [char; 8] = ['✻', '✳', '✶', '✢', '✽', '✺', '·', '*'];

/// One line saying what the agent is doing. While it works, Claude Code's
/// live status line (`✻ Refactoring… (48s · ↓ 2k tokens)`) says it best.
/// Otherwise the newest action or answer line, marked `⏺`, `●` or `•`.
/// Falls back to the last non-empty line.
pub(super) fn activity_line(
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
pub(super) fn detect_question(lines: &[&str]) -> Option<Question> {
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

/// One screen row: its plain text, for detection, and its styled runs.
#[derive(Debug, Default)]
pub(super) struct StyledLine {
    pub(super) plain: String,
    pub(super) spans: Vec<(String, Style)>,
}

impl StyledLine {
    /// Blank rows, rules and live status lines say nothing in a screen tail.
    pub(super) fn is_noise(&self) -> bool {
        let text = self.plain.trim();
        text.chars().all(|ch| matches!(ch, '─' | '━' | '═' | '╌'))
            || text.starts_with(&SPINNER_GLYPHS[..6])
    }
}

/// Parses an ANSI screen dump into styled rows. Only SGR styling is kept.
/// Other escape sequences and control characters are dropped, tabs become
/// spaces, and backgrounds are kept so message bubbles still read as such.
pub(super) fn parse_ansi(text: &str) -> Vec<StyledLine> {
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
pub(super) fn preview_lines(text: &str) -> Vec<StyledLine> {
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
pub(super) fn wrap_line(line: &StyledLine, width: usize) -> Vec<StyledLine> {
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
pub(super) fn draw_styled_line(
    buffer: &mut Buffer,
    x: u16,
    y: u16,
    max_width: u16,
    line: &StyledLine,
    base: Style,
) {
    let max_width = max_width as usize;
    let total = UnicodeWidthStr::width(line.plain.as_str());
    let budget = if total > max_width {
        max_width.saturating_sub(1)
    } else {
        max_width
    };
    let mut used = 0usize;
    let mut cursor = x;
    'runs: for (text, style) in &line.spans {
        let style = base.patch(*style);
        for ch in crate::ui::sanitize_line(text).chars() {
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
