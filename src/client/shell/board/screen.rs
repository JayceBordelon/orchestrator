//! Reading an agent's screen: its styled lines, what it is doing, and the
//! question it is waiting on. Everything here is untrusted text, so control
//! characters and escape sequences never get past `parse_ansi`.

use super::*;
use unicode_segmentation::UnicodeSegmentation;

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
            return Some(without_timer(&text));
        }
    }
    lines
        .iter()
        .rev()
        .find(|line| line.trim().starts_with(ACTION_GLYPHS))
        .map(|line| strip(line, &ACTION_GLYPHS))
        .map(|text| {
            // Codex counts the seconds in its status line.
            if text.contains(INTERRUPT_HINT) {
                without_timer(&text)
            } else {
                text
            }
        })
        .filter(|text| !text.is_empty())
        .or_else(|| {
            lines
                .iter()
                .rev()
                .map(|line| line.trim())
                .find(|line| !is_noise(line))
                .map(str::to_owned)
        })
}

fn without_timer(text: &str) -> String {
    text.split(" (").next().unwrap_or(text).to_owned()
}

const INTERRUPT_HINT: &str = "esc to interrupt";

/// Rows that say nothing about the work: blanks, rules, box edges and empty
/// prompts, the line numbers of blank diff rows, live status lines, and an
/// agent's own key hints.
pub(super) fn is_noise(line: &str) -> bool {
    let text = line.trim();
    if !text.chars().any(char::is_alphanumeric) {
        return true;
    }
    let blank_diff = text
        .strip_suffix(['+', '-'])
        .map(str::trim_end)
        .is_some_and(|number| number.chars().all(|ch| ch.is_ascii_digit()));
    // `·` and `*` also start list items.
    let status = text.starts_with(&SPINNER_GLYPHS[..6])
        || (text.starts_with(SPINNER_GLYPHS) && text.contains('…'));
    let hint = text.trim_start_matches('⎿').trim_start();
    blank_diff
        || status
        || text.contains(INTERRUPT_HINT)
        || ["⏵⏵", "Tip: ", "? for shortcuts", "(ctrl+"]
            .iter()
            .any(|start| hint.starts_with(start))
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
        .find(|line| line.chars().any(char::is_alphanumeric))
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
    pub(super) fn is_noise(&self) -> bool {
        is_noise(&self.plain)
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
            ch if crate::ui::is_unprintable(ch) => {}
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
    // Private sequences such as `>4;1m` set keyboard modes, not styles.
    if params.starts_with(['<', '=', '>', '?']) {
        return style;
    }
    // Colons bind subparameters to their code, so `4:3` is one underline and
    // not an underline and italics.
    let codes = params
        .split(';')
        .map(|code| code.split(':').map(|part| part.parse::<u16>().ok()))
        .map(Iterator::collect::<Vec<_>>)
        .collect::<Vec<_>>();
    let byte = |value: Option<&Option<u16>>| value.copied().flatten()?.try_into().ok();
    let color = |values: &[Option<u16>]| -> Option<Color> {
        match values.first().copied().flatten()? {
            5 => byte(values.get(1)).map(Color::Indexed),
            2 => Some(Color::Rgb(
                byte(values.get(1))?,
                byte(values.get(2))?,
                byte(values.get(3))?,
            )),
            _ => None,
        }
    };
    let mut style = style;
    let mut index = 0;
    while index < codes.len() {
        let code = &codes[index];
        let sub = &code[1..];
        match code[0] {
            Some(0) | None => style = Style::default(),
            Some(1) => style = style.add_modifier(Modifier::BOLD),
            Some(2) => style = style.add_modifier(Modifier::DIM),
            Some(3) => style = style.add_modifier(Modifier::ITALIC),
            Some(4) if sub.first() == Some(&Some(0)) => {
                style = style.remove_modifier(Modifier::UNDERLINED);
            }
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
            Some(target @ (38 | 48 | 58)) => {
                let value = if sub.is_empty() {
                    // 38;5;n or 38;2;r;g;b
                    let values = codes[index + 1..]
                        .iter()
                        .take(4)
                        .map(|code| code[0])
                        .collect::<Vec<_>>();
                    index += match values.first() {
                        Some(Some(5)) => 2,
                        Some(Some(2)) => 4,
                        _ => 0,
                    };
                    color(&values)
                } else if sub.len() >= 5 {
                    // 38:2:space:r:g:b
                    color(&[&sub[..1], &sub[2..]].concat())
                } else {
                    color(sub)
                };
                // The color of an underline (58) is not drawn.
                match target {
                    38 => style.fg = value.or(style.fg),
                    48 => style.bg = value.or(style.bg),
                    _ => {}
                }
            }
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
    let mut left = line.plain.trim_end().len();
    for (text, style) in &line.spans {
        let mut run = String::new();
        for grapheme in text[..text.len().min(left)].graphemes(true) {
            let columns = UnicodeWidthStr::width(grapheme);
            if used + columns > width && used > 0 {
                if let Some(row) = rows.last_mut() {
                    if !run.is_empty() {
                        row.spans.push((std::mem::take(&mut run), *style));
                    }
                }
                rows.push(StyledLine::default());
                used = 0;
            }
            if let Some(row) = rows.last_mut() {
                row.plain.push_str(grapheme);
            }
            run.push_str(grapheme);
            used += columns;
        }
        left -= text.len().min(left);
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
    let cut = crate::ui::drawn_width(line.plain.trim_end()) > max_width;
    let mut budget = max_width - usize::from(cut && max_width > 0);
    let mut cursor = x;
    for (text, style) in &line.spans {
        let (fits, rest) = crate::ui::split_at_width(text, budget);
        let (end, _) = buffer.set_stringn(cursor, y, fits, budget, base.patch(*style));
        budget -= usize::from(end - cursor);
        cursor = end;
        if !rest.is_empty() {
            break;
        }
    }
    if cut && max_width > 0 {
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
