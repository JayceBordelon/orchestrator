//! Whether text that a person typed stands unsent in a program's input. The
//! runtime prompts nobody over it, because its Enter would send it.
//!
//! Only what a person types begins a draft. What the runtime writes itself, an
//! answer it passes on, control keys and Escape do not. It ends with Enter or
//! control C, with a message the runtime submits, when the program shows an
//! empty prompt, and when a turn starts with nothing in the prompt.

use std::time::{Duration, Instant};

use crate::api::schema::AgentStatus;

/// Someone who typed this lately may still be typing, and the screen may be late.
pub(crate) const QUIET: Duration = Duration::from_secs(2);

/// What the program's own prompt shows.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Prompt {
    Empty,
    Text,
    /// Not a prompt this can read.
    Unknown,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Key {
    /// Puts text into the input, or brings some back.
    Text,
    /// Text that a question takes for an answer.
    Digit,
    Submit,
    Cancel,
    /// Leaves no text behind.
    Other,
    /// Not a key: the mouse, the focus, or the terminal's reply.
    Report,
    /// The mouse, pressed.
    Click,
}

#[derive(Debug, Default)]
pub(crate) struct Draft {
    held: bool,
    /// The program asks something, so keys go to its question.
    asks: bool,
    /// Typed into the question.
    in_question: bool,
    in_paste: bool,
    /// A backslash before Enter makes a new line.
    escaped: bool,
    last_typed: Option<Instant>,
    /// The content of the screen when a key was last typed.
    typed_at: u64,
}

impl Draft {
    /// A person typed `bytes` while the screen was at `content`.
    pub(crate) fn typed(&mut self, bytes: &[u8], now: Instant, content: u64) {
        for key in Keys::new(bytes, &mut self.in_paste, &mut self.escaped) {
            if !matches!(key, Key::Report | Key::Click) {
                self.last_typed = Some(now);
                self.typed_at = content;
            }
            match key {
                Key::Digit if self.asks => {}
                Key::Text | Key::Digit if self.asks => self.in_question = true,
                Key::Text | Key::Digit => self.held = true,
                Key::Submit | Key::Cancel if self.asks => self.in_question = false,
                Key::Submit | Key::Cancel => self.held = false,
                Key::Other | Key::Report | Key::Click => {}
            }
        }
    }

    /// A whole message went in with its Enter, and took what stood there along.
    pub(crate) fn submitted(&mut self) {
        self.held = false;
        self.in_question = false;
    }

    pub(crate) fn status(
        &mut self,
        status: AgentStatus,
        now: Instant,
        prompt: impl FnOnce() -> Prompt,
    ) {
        self.asks = status == AgentStatus::Blocked;
        if !self.asks && std::mem::take(&mut self.in_question) {
            self.held = true;
        }
        // A turn can start by itself below a message that someone writes.
        if status == AgentStatus::Working
            && self.held
            && !self.typed_within(QUIET, now)
            && prompt() != Prompt::Text
        {
            self.held = false;
        }
    }

    pub(crate) fn last_typed(&self) -> Option<Instant> {
        self.last_typed
    }

    pub(crate) fn typed_within(&self, span: Duration, now: Instant) -> bool {
        self.last_typed
            .is_some_and(|at| now.saturating_duration_since(at) < span)
    }

    /// Whether a draft stands there, with the program's own prompt as a witness
    /// once it was drawn again after the last key.
    pub(crate) fn held(
        &mut self,
        now: Instant,
        content: u64,
        prompt: impl FnOnce() -> Prompt,
    ) -> bool {
        if self.held
            && content != self.typed_at
            && !self.typed_within(QUIET, now)
            && prompt() == Prompt::Empty
        {
            self.held = false;
        }
        self.held || self.in_question
    }

    /// For the runtime that takes the program over, which has seen no key.
    #[cfg(unix)]
    pub(crate) fn stands(&self) -> bool {
        self.held || self.in_question
    }

    #[cfg(unix)]
    pub(crate) fn taken_over(held: bool, content: u64) -> Self {
        Self {
            held,
            typed_at: content,
            ..Self::default()
        }
    }
}

/// Whether a chunk holds a key or a click, and not only what a terminal reports.
pub(crate) fn says_something(bytes: &[u8]) -> bool {
    Keys::new(bytes, &mut false, &mut false).any(|key| key != Key::Report)
}

/// The keys in a chunk of input.
struct Keys<'a> {
    bytes: &'a [u8],
    in_paste: &'a mut bool,
    escaped: &'a mut bool,
}

const PASTE_END: &[u8] = b"\x1b[201~";

impl<'a> Keys<'a> {
    fn new(bytes: &'a [u8], in_paste: &'a mut bool, escaped: &'a mut bool) -> Self {
        Self {
            bytes,
            in_paste,
            escaped,
        }
    }

    fn take(&mut self, count: usize) -> &'a [u8] {
        let (taken, rest) = self.bytes.split_at(count.min(self.bytes.len()));
        self.bytes = rest;
        taken
    }

    /// Up to the end of a string that the terminal sends by itself.
    fn skip_string(&mut self) {
        let end = self
            .bytes
            .windows(2)
            .position(|pair| pair == b"\x1b\\")
            .map(|at| at + 2);
        let bell = self
            .bytes
            .iter()
            .position(|byte| *byte == 7)
            .map(|at| at + 1);
        let end = end.into_iter().chain(bell).min();
        self.take(end.unwrap_or(self.bytes.len()));
    }

    /// Behind `ESC [`.
    fn sequence(&mut self) -> Key {
        let Some(end) = self
            .bytes
            .iter()
            .position(|byte| (0x40..=0x7e).contains(byte))
        else {
            self.bytes = &[];
            return Key::Other;
        };
        let sequence = self.take(end + 1);
        let (params, last) = (&sequence[..end], sequence[end]);
        if let Some(mouse) = params.strip_prefix(b"<") {
            let button = Params::parse(mouse).number(0);
            return click(last == b'M', button);
        }
        if matches!((params, last), (b"", b'I' | b'O')) {
            return Key::Report;
        }
        if params.is_empty() && last == b'M' {
            let button = self.take(3).first().copied().unwrap_or(35);
            return click(true, u32::from(button).wrapping_sub(32));
        }
        // Replies of a terminal have their own mark, or an end no key has.
        if matches!(params.first(), Some(b'?' | b'>' | b'='))
            || matches!(last, b'R' | b'c' | b'y' | b't' | b'n')
        {
            return Key::Report;
        }
        let params = Params::parse(params);
        match last {
            _ if params.released() => Key::Other,
            // A recalled message is text.
            b'A' | b'B' => Key::Text,
            b'u' => key_of(params.number(0), params.modifiers()),
            b'~' if params.number(0) == 200 => {
                *self.in_paste = true;
                Key::Other
            }
            b'~' if params.number(0) == 27 => key_of(params.number(2), params.modifiers()),
            _ => Key::Other,
        }
    }
}

impl Iterator for Keys<'_> {
    type Item = Key;

    fn next(&mut self) -> Option<Key> {
        if self.bytes.is_empty() {
            return None;
        }
        let escaped = std::mem::take(self.escaped);
        if *self.in_paste {
            let end = self
                .bytes
                .windows(PASTE_END.len())
                .position(|window| window == PASTE_END);
            let text = self.take(end.unwrap_or(self.bytes.len()));
            if end.is_some() {
                self.take(PASTE_END.len());
                *self.in_paste = false;
            }
            return Some(if text.is_empty() {
                Key::Other
            } else {
                Key::Text
            });
        }
        let first = *self.take(1).first()?;
        let key = match first {
            0x1b => match self.bytes.first().copied() {
                None => Key::Other,
                Some(b'[') => {
                    self.take(1);
                    self.sequence()
                }
                Some(b'O') if self.bytes.len() > 1 => match self.take(2)[1] {
                    b'A' | b'B' | b'j'..=b'y' | b'X' => Key::Text,
                    b'M' => Key::Submit,
                    _ => Key::Other,
                },
                Some(b']' | b'P' | b'_' | b'^') if self.bytes.len() > 1 => {
                    self.skip_string();
                    Key::Report
                }
                // Alt with Enter is a new line. Two Escapes are two keys.
                Some(0x1b) => Key::Other,
                Some(next) => {
                    self.take(1);
                    match next {
                        b'\r' | b'\n' | b'v' | b'y' => Key::Text,
                        _ => Key::Other,
                    }
                }
            },
            b'\r' => Key::Submit,
            0x03 => Key::Cancel,
            0x7f => Key::Other,
            // A new line, a completion, and what brings text back.
            b'\n' | b'\t' | 0x0e | 0x10 | 0x12 | 0x16 | 0x19 => Key::Text,
            0x00..=0x1f => Key::Other,
            b'1'..=b'9' => Key::Digit,
            _ => {
                *self.escaped = first == b'\\';
                Key::Text
            }
        };
        Some(if escaped && key == Key::Submit {
            Key::Text
        } else {
            key
        })
    }
}

/// Not a move, not the wheel and not a button let go.
fn click(pressed: bool, button: u32) -> Key {
    let held = button & 0b0110_0000 == 0 && button & 3 != 3;
    if pressed && held {
        Key::Click
    } else {
        Key::Report
    }
}

/// A key by its number in the kitty protocol, with its modifiers.
fn key_of(code: u32, modifiers: u32) -> Key {
    const ALT: u32 = 2;
    const CTRL: u32 = 4;
    // Shift types a capital, locks change nothing.
    let held = modifiers & 0b11_1111;
    let letter = char::from_u32(code).unwrap_or('\0').to_ascii_lowercase();
    match code {
        13 | 57414 if held == 0 => Key::Submit,
        13 | 57414 => Key::Text,
        9 if held == 0 => Key::Text,
        _ if held == CTRL => match letter {
            'c' => Key::Cancel,
            'm' => Key::Submit,
            'j' | 'i' | 'n' | 'p' | 'r' | 'v' | 'y' => Key::Text,
            _ => Key::Other,
        },
        _ if held == ALT && matches!(letter, 'v' | 'y') => Key::Text,
        _ if held & !1 != 0 => Key::Other,
        57400..=57408 => Key::Digit,
        57399 | 57409..=57413 | 57415..=57416 => Key::Text,
        // Keys without a character, and the other private ones.
        0..=31 | 127 | 57344..=63743 => Key::Other,
        49..=57 if held == 0 => Key::Digit,
        _ => Key::Text,
    }
}

struct Params(Vec<Vec<u32>>);

impl Params {
    fn parse(bytes: &[u8]) -> Self {
        Self(
            bytes
                .split(|byte| *byte == b';')
                .map(|part| {
                    part.split(|byte| *byte == b':')
                        .map(|number| {
                            std::str::from_utf8(number)
                                .ok()
                                .and_then(|text| text.parse().ok())
                                .unwrap_or(0)
                        })
                        .collect()
                })
                .collect(),
        )
    }

    fn number(&self, at: usize) -> u32 {
        self.0
            .get(at)
            .and_then(|part| part.first())
            .copied()
            .unwrap_or(0)
    }

    fn modifiers(&self) -> u32 {
        self.number(1).saturating_sub(1)
    }

    fn released(&self) -> bool {
        self.0.get(1).and_then(|part| part.get(1)) == Some(&3)
    }
}

/// Reads the prompt off a screen with its styles. A program draws what it only
/// suggests dim, with its first character under the cursor.
pub(crate) fn prompt_on_screen(ansi: &str) -> Prompt {
    let rows: Vec<Vec<Cell>> = cells(ansi);
    let texts: Vec<String> = rows
        .iter()
        .map(|row| row.iter().map(|cell| cell.ch).collect())
        .collect();
    let lines: Vec<&str> = texts.iter().map(|text| text.trim_end()).collect();
    if let Some((top, bottom)) = crate::detect::manifest::prompt_box(&lines) {
        let Some(first) = lines.get(top + 1) else {
            return Prompt::Unknown;
        };
        let Some(marker) = first.find(['❯', '>']) else {
            return Prompt::Unknown;
        };
        if !first[..marker].trim().is_empty() || top + 1 >= bottom {
            return Prompt::Unknown;
        }
        let skip = first[..marker].chars().count() + 1;
        let body = rows[top + 1]
            .iter()
            .skip(skip)
            .chain(rows[top + 2..bottom].iter().flatten());
        return said(body, true);
    }
    // Codex has no box and always suggests something in an empty prompt.
    if let Some(at) = lines
        .iter()
        .rposition(|line| *line == "›" || line.starts_with("› "))
    {
        let body = rows[at..]
            .iter()
            .take_while(|row| row.iter().any(|cell| !cell.ch.is_whitespace()))
            .flatten()
            .skip(1);
        return said(body, false);
    }
    Prompt::Unknown
}

fn said<'a>(cells: impl Iterator<Item = &'a Cell>, blank_is_empty: bool) -> Prompt {
    let (mut dim, mut cursor, mut typed) = (0, 0, 0);
    for cell in cells.filter(|cell| !cell.ch.is_whitespace()) {
        match (cell.dim, cell.reverse) {
            (true, _) => dim += 1,
            (false, true) => cursor += 1,
            (false, false) => typed += 1,
        }
    }
    match (typed, cursor, dim) {
        (0, 0, 0) if blank_is_empty => Prompt::Empty,
        (0, 0, 0) => Prompt::Unknown,
        (0, 0 | 1, 1..) => Prompt::Empty,
        _ => Prompt::Text,
    }
}

struct Cell {
    ch: char,
    dim: bool,
    reverse: bool,
}

fn cells(ansi: &str) -> Vec<Vec<Cell>> {
    let mut rows = vec![Vec::new()];
    let (mut dim, mut reverse) = (false, false);
    let mut chars = ansi.chars().peekable();
    while let Some(ch) = chars.next() {
        match ch {
            '\n' => rows.push(Vec::new()),
            '\u{1b}' => match chars.next() {
                Some('[') => {
                    let mut params = String::new();
                    let mut last = ' ';
                    for ch in chars.by_ref() {
                        if ('\u{40}'..='\u{7e}').contains(&ch) {
                            last = ch;
                            break;
                        }
                        params.push(ch);
                    }
                    if last == 'm' {
                        style(&Params::parse(params.as_bytes()), &mut dim, &mut reverse);
                    }
                }
                // A link, up to its end.
                Some(']') => {
                    while let Some(ch) = chars.next() {
                        if ch == '\u{7}' || (ch == '\u{1b}' && chars.next_if_eq(&'\\').is_some()) {
                            break;
                        }
                    }
                }
                _ => {}
            },
            ch if ch.is_control() => {}
            ch => {
                if let Some(row) = rows.last_mut() {
                    row.push(Cell { ch, dim, reverse });
                }
            }
        }
    }
    rows
}

fn style(params: &Params, dim: &mut bool, reverse: &mut bool) {
    let mut at = 0;
    while at < params.0.len() {
        match params.number(at) {
            0 => (*dim, *reverse) = (false, false),
            2 => *dim = true,
            7 => *reverse = true,
            22 => *dim = false,
            27 => *reverse = false,
            // A color and its numbers, unless they are part of the same one.
            38 | 48 | 58 if params.0[at].len() == 1 => {
                at += if params.number(at + 1) == 5 { 2 } else { 4 };
            }
            _ => {}
        }
        at += 1;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn typed(chunks: &[&[u8]]) -> Draft {
        let mut draft = Draft::default();
        for chunk in chunks {
            draft.typed(chunk, Instant::now(), 0);
        }
        draft
    }

    fn after(chunks: &[&[u8]]) -> bool {
        typed(chunks).held
    }

    #[test]
    fn a_draft_ends_with_enter_and_not_before() {
        assert!(!after(&[]));
        assert!(after(&[b"h", b"i"]));
        assert!(!after(&[b"h", b"i", b"\r"]));
        assert!(after(&[b"h", b"\x1b\r"]), "a new line is not a send");
        assert!(after(&[b"\x1b[A"]), "a recalled message is a draft");
        assert!(after(&[b"\x1b[200~two\r\x1b[201~"]));
        assert!(!after(&[b"x", b"\x03"]));
        assert!(!after(&[b"\x1b[I", b"\x1b[<0;1;1M"]));
        assert!(after(&[b"x", b"\x1b[O"]));
    }

    /// Every form of a key, with what it leaves in an empty input and in one
    /// that holds a draft.
    #[test]
    fn keys_begin_and_end_a_draft_by_what_they_leave_in_the_input() {
        #[rustfmt::skip]
        let table: &[(&str, &[u8], bool, bool)] = &[
            ("a letter", b"a", true, true),
            ("a letter of more bytes", "ä".as_bytes(), true, true),
            ("an emoji", "🙂".as_bytes(), true, true),
            ("a space", b" ", true, true),
            ("a digit", b"1", true, true),
            ("a letter in the kitty protocol", b"\x1b[97u", true, true),
            ("a capital in the kitty protocol", b"\x1b[97;2u", true, true),
            ("a letter with num lock", b"\x1b[97;129u", true, true),
            ("a letter let go", b"\x1b[97;1:3u", false, true),
            ("a digit of the keypad", b"\x1b[57400u", true, true),
            ("Enter", b"\r", false, false),
            ("Enter in the kitty protocol", b"\x1b[13u", false, false),
            ("Enter pressed, with its event", b"\x1b[13;1:1u", false, false),
            ("Enter with num lock", b"\x1b[13;129u", false, false),
            ("Enter let go", b"\x1b[13;1:3u", false, true),
            ("Enter of the keypad", b"\x1b[57414u", false, false),
            ("Enter of the keypad, old", b"\x1bOM", false, false),
            ("Shift Enter", b"\x1b[13;2u", true, true),
            ("Shift Enter in modifyOtherKeys", b"\x1b[27;2;13~", true, true),
            ("Alt Enter", b"\x1b\r", true, true),
            ("a line feed", b"\n", true, true),
            ("a line and its Enter in one piece", b"hello\r", false, false),
            ("two lines, the second not sent", b"one\rtwo", true, true),
            ("a backslash and Enter", b"a\\\r", true, true),
            ("a paste", b"\x1b[200~a\rb\x1b[201~", true, true),
            ("a paste and Enter", b"\x1b[200~a\rb\x1b[201~\r", false, false),
            ("an empty paste", b"\x1b[200~\x1b[201~", false, true),
            ("Escape", b"\x1b", false, true),
            ("Escape twice", b"\x1b\x1b", false, true),
            ("Escape in the kitty protocol", b"\x1b[27u", false, true),
            ("Escape let go", b"\x1b[27;1:3u", false, true),
            ("Shift Tab", b"\x1b[Z", false, true),
            ("Shift Tab in the kitty protocol", b"\x1b[9;2u", false, true),
            ("control C", b"\x03", false, false),
            ("control C in the kitty protocol", b"\x1b[99;5u", false, false),
            ("control C in modifyOtherKeys", b"\x1b[27;5;99~", false, false),
            ("control A", b"\x01", false, true),
            ("control D", b"\x04", false, true),
            ("control L", b"\x0c", false, true),
            ("control O", b"\x0f", false, true),
            ("control T in the kitty protocol", b"\x1b[116;5u", false, true),
            ("control U", b"\x15", false, true),
            ("control W", b"\x17", false, true),
            ("backspace", b"\x7f", false, true),
            ("backspace in the kitty protocol", b"\x1b[127u", false, true),
            ("left", b"\x1b[D", false, true),
            ("right, application", b"\x1bOC", false, true),
            ("home", b"\x1b[H", false, true),
            ("delete", b"\x1b[3~", false, true),
            ("page up", b"\x1b[5~", false, true),
            ("F1", b"\x1bOP", false, true),
            ("F5", b"\x1b[15~", false, true),
            ("Alt B", b"\x1bb", false, true),
            ("shift alone", b"\x1b[57441;2u", false, true),
            ("up, a recalled message", b"\x1b[A", true, true),
            ("up, application", b"\x1bOA", true, true),
            ("up let go", b"\x1b[1;1:3A", false, true),
            ("control R, a search for one", b"\x12", true, true),
            ("control V, a pasted picture", b"\x16", true, true),
            ("Tab, a completion", b"\t", true, true),
            ("focus gained", b"\x1b[I", false, true),
            ("focus lost", b"\x1b[O", false, true),
            ("the mouse", b"\x1b[<0;10;10M", false, true),
            ("the mouse, let go", b"\x1b[<0;10;10m", false, true),
            ("the wheel, many", b"\x1b[<64;1;1M\x1b[<64;1;1M", false, true),
            ("the mouse of old", b"\x1b[M !!", false, true),
            ("where the cursor is", b"\x1b[12;40R", false, true),
            ("what the terminal is", b"\x1b[?62;4c", false, true),
            ("a color of the terminal", b"\x1b]11;rgb:0000/0000/0000\x1b\\", false, true),
            ("a color, with a bell", b"\x1b]10;rgb:ff/ff/ff\x07", false, true),
            ("a key behind a color", b"\x1b]10;rgb:ff/ff/ff\x07a", true, true),
            ("Escape and a letter later", b"\x1b[27ua", true, true),
        ];
        for (what, bytes, empty, held) in table {
            assert_eq!(after(&[bytes]), *empty, "{what} in an empty input");
            assert_eq!(after(&[b"x", bytes]), *held, "{what} behind a draft");
        }
    }

    #[test]
    fn a_paste_in_pieces_is_a_paste() {
        assert!(after(&[b"\x1b[200~one\r", b"two\r", b"three\x1b[201~"]));
        assert!(!after(&[b"\x1b[200~one\r", b"\x1b[201~", b"\r"]));
        assert!(after(&[b"a\\", b"\r"]), "a backslash and Enter apart");
    }

    #[test]
    fn random_bytes_never_panic_and_enter_always_ends_what_they_began() {
        let mut seed = 0x9e37_79b9_7f4a_7c15_u64;
        let mut next = || {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            seed
        };
        let parts: &[&[u8]] = &[
            b"\x1b",
            b"[",
            b"O",
            b"M",
            b"~",
            b";",
            b":",
            b"200",
            b"13",
            b"u",
            b"\r",
            b"\\",
            b"a",
            b"<",
            b"]",
            b"\x07",
            b"\xff",
            b"\xc3",
            b"9999999999",
            b"A",
            b"\x03",
        ];
        for _ in 0..20_000 {
            let mut draft = Draft::default();
            for _ in 0..next() % 5 {
                let mut chunk = Vec::new();
                for _ in 0..next() % 9 {
                    chunk.extend_from_slice(parts[next() as usize % parts.len()]);
                }
                draft.typed(&chunk, Instant::now(), 0);
            }
            draft.typed(b"\x1b[201~", Instant::now(), 0);
            draft.typed(b" ", Instant::now(), 0);
            draft.typed(b"\r", Instant::now(), 0);
            assert!(!draft.held);
        }
    }

    const LATER: Duration = Duration::from_secs(5);
    const UNREADABLE: fn() -> Prompt = || Prompt::Unknown;

    #[test]
    fn a_question_takes_its_keys_and_leaves_the_draft_before_it() {
        let now = Instant::now();
        for keys in [&b"1"[..], b"\x1b", b"\x1b[Z", b"\r", b"2\r", b"yes\r"] {
            for before in [&b""[..], b"half"] {
                let mut draft = typed(&[before]);
                draft.status(AgentStatus::Blocked, now, UNREADABLE);
                draft.typed(keys, now, 0);
                draft.status(AgentStatus::Idle, now, UNREADABLE);
                assert_eq!(draft.held, !before.is_empty(), "{keys:?} {before:?}");
            }
        }
        // Text without its Enter may have gone where the question stood.
        let mut draft = typed(&[]);
        draft.status(AgentStatus::Blocked, now, UNREADABLE);
        draft.typed(b"wait", now, 0);
        assert!(draft.held(now, 0, UNREADABLE));
        draft.status(AgentStatus::Idle, now, UNREADABLE);
        assert!(draft.held(now, 0, UNREADABLE));
    }

    #[test]
    fn a_turn_that_starts_ends_a_draft_unless_its_text_still_stands() {
        let start = |prompt: Prompt, after: Duration| {
            let mut draft = typed(&[b"half"]);
            draft.status(AgentStatus::Working, Instant::now() + after, || prompt);
            draft.held
        };
        assert!(!start(Prompt::Unknown, LATER));
        assert!(!start(Prompt::Empty, LATER));
        assert!(start(Prompt::Text, LATER));
        assert!(start(Prompt::Unknown, Duration::ZERO), "still typing");
        for status in [AgentStatus::Idle, AgentStatus::Done, AgentStatus::Unknown] {
            let mut draft = typed(&[b"half"]);
            draft.status(status, Instant::now() + LATER, UNREADABLE);
            assert!(draft.held, "{status:?} is no turn");
        }
    }

    #[test]
    fn an_empty_prompt_that_was_drawn_again_ends_a_draft() {
        let held = |prompt: Prompt, after: Duration, content: u64| {
            typed(&[b"half"]).held(Instant::now() + after, content, || prompt)
        };
        assert!(!held(Prompt::Empty, LATER, 1));
        assert!(held(Prompt::Empty, Duration::ZERO, 1), "the screen is late");
        assert!(held(Prompt::Empty, LATER, 0), "not drawn since");
        assert!(held(Prompt::Text, LATER, 1));
        assert!(held(Prompt::Unknown, LATER, 1));
    }

    #[test]
    fn a_submitted_message_takes_the_draft_along_and_only_typing_is_lately() {
        let now = Instant::now();
        let mut draft = typed(&[b"half"]);
        draft.submitted();
        assert!(!draft.held(now, 0, UNREADABLE));
        let mut draft = typed(&[b"\x1b[I", b"\x1b[<0;1;1M", b"\x1b[?62c"]);
        assert!(!draft.typed_within(LATER, now));
        draft.typed(b"\x1b", now, 0);
        assert!(draft.typed_within(LATER, now));
    }

    fn claude(prompt: &str) -> String {
        let rule = "─".repeat(30);
        format!("● said\r\n\r\n\x1b[90m{rule}\x1b[0m\r\n{prompt}\r\n\x1b[90m{rule}\x1b[0m\r\n  ? for shortcuts")
    }

    /// Through the terminal itself, as the styles come out of it.
    fn read(screen: &str) -> Prompt {
        let runtime = tokio::runtime::Runtime::new().unwrap();
        let _entered = runtime.enter();
        crate::terminal::TerminalRuntime::test_with_screen_bytes(60, 12, screen.as_bytes())
            .prompt_shown()
    }

    #[test]
    fn the_prompt_is_read_off_the_screen() {
        #[rustfmt::skip]
        let table: &[(&str, String, Prompt)] = &[
            ("empty", claude("❯"), Prompt::Empty),
            ("empty with its cursor", claude("❯\u{a0}\x1b[7m \x1b[27m"), Prompt::Empty),
            ("a suggestion", claude("❯\u{a0}\x1b[7mT\x1b[27m\x1b[2mry \"fix it\"\x1b[22m"), Prompt::Empty),
            ("a suggestion, all dim", claude("❯ \x1b[2mTry \"fix it\"\x1b[0m"), Prompt::Empty),
            ("text", claude("❯ half a message\x1b[7m \x1b[27m"), Prompt::Text),
            ("one letter under the cursor", claude("❯ \x1b[7mh\x1b[27m"), Prompt::Text),
            ("text with a dim completion", claude("❯ ha\x1b[2mlf\x1b[22m"), Prompt::Text),
            ("colored text", claude("❯ \x1b[38;2;2;7;2mhalf\x1b[0m"), Prompt::Text),
            ("text on the second row", claude("❯\r\n  half"), Prompt::Text),
            ("a picture", claude("❯ [Image #1]"), Prompt::Text),
            ("another mode", claude("! ls"), Prompt::Unknown),
            ("codex, empty", "• said\r\n\r\n› \x1b[2mAsk anything\x1b[22m\r\n\r\n  gpt · ~/x".into(), Prompt::Empty),
            ("codex, text", "• said\r\n\r\n› half a message\r\n\r\n  gpt · ~/x".into(), Prompt::Text),
            ("codex, nothing at all", "• said\r\n\r\n›\r\n\r\n  gpt · ~/x".into(), Prompt::Unknown),
            ("a shell", "~ $ ".into(), Prompt::Unknown),
            ("nothing", String::new(), Prompt::Unknown),
        ];
        for (what, screen, prompt) in table {
            assert_eq!(read(screen), *prompt, "{what}");
        }
    }
}
