//! What the master's terminal sends, as keys. The runtime and the app type there:
//! a paste for each file and for the text, then Enter, Escape to stop, digits and
//! arrows for a question.

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum Input {
    /// Typed text, one or more characters.
    Text(String),
    /// One bracketed paste, whole.
    Paste(String),
    Enter,
    Escape,
    Up,
    Down,
    Backspace,
    CtrlC,
    CtrlD,
}

/// Bytes in, keys out. A paste or an escape sequence may come in pieces.
#[derive(Debug, Default)]
pub(crate) struct Keys {
    pending: Vec<u8>,
    paste: Option<Vec<u8>>,
}

const PASTE_START: &[u8] = b"\x1b[200~";
const PASTE_END: &[u8] = b"\x1b[201~";

impl Keys {
    pub(crate) fn feed(&mut self, bytes: &[u8]) -> Vec<Input> {
        self.pending.extend_from_slice(bytes);
        let mut out = Vec::new();
        let mut text = Vec::new();
        let mut at = 0;
        let buf = std::mem::take(&mut self.pending);
        while at < buf.len() {
            if let Some(paste) = self.paste.as_mut() {
                match find(&buf[at..], PASTE_END) {
                    Some(end) => {
                        paste.extend_from_slice(&buf[at..at + end]);
                        let whole = self.paste.take().unwrap_or_default();
                        out.push(Input::Paste(String::from_utf8_lossy(&whole).into_owned()));
                        at += end + PASTE_END.len();
                    }
                    None => {
                        // Keep a tail that may be the start of the end mark.
                        let keep = partial_suffix(&buf[at..], PASTE_END);
                        let upto = buf.len() - keep;
                        paste.extend_from_slice(&buf[at..upto]);
                        self.pending = buf[upto..].to_vec();
                        return flush(out, text);
                    }
                }
                continue;
            }
            let byte = buf[at];
            if byte == 0x1b {
                let rest = &buf[at..];
                if rest.starts_with(PASTE_START) {
                    out = flush(out, std::mem::take(&mut text));
                    self.paste = Some(Vec::new());
                    at += PASTE_START.len();
                    continue;
                }
                if rest.len() == 1 {
                    // A lone Escape: nothing follows in this read.
                    out = flush(out, std::mem::take(&mut text));
                    out.push(Input::Escape);
                    at += 1;
                    continue;
                }
                if PASTE_START.starts_with(rest) {
                    self.pending = rest.to_vec();
                    return flush(out, text);
                }
                let (input, used) = escape_sequence(rest);
                out = flush(out, std::mem::take(&mut text));
                if let Some(input) = input {
                    out.push(input);
                }
                at += used;
                continue;
            }
            let control = match byte {
                b'\r' | b'\n' => Some(Input::Enter),
                0x7f | 0x08 => Some(Input::Backspace),
                0x03 => Some(Input::CtrlC),
                0x04 => Some(Input::CtrlD),
                0x00..=0x1f => None,
                _ => {
                    text.push(byte);
                    at += 1;
                    continue;
                }
            };
            out = flush(out, std::mem::take(&mut text));
            if let Some(control) = control {
                out.push(control);
            }
            at += 1;
        }
        flush(out, text)
    }
}

fn flush(mut out: Vec<Input>, text: Vec<u8>) -> Vec<Input> {
    if !text.is_empty() {
        out.push(Input::Text(String::from_utf8_lossy(&text).into_owned()));
    }
    out
}

/// A CSI or SS3 sequence: the key it names, if any, and how many bytes it took.
fn escape_sequence(rest: &[u8]) -> (Option<Input>, usize) {
    match rest.get(1) {
        Some(b'[') | Some(b'O') => {
            let end = rest[2..]
                .iter()
                .position(|byte| (0x40..=0x7e).contains(byte))
                .map_or(rest.len(), |pos| pos + 3);
            let key = match rest.get(end - 1) {
                Some(b'A') => Some(Input::Up),
                Some(b'B') => Some(Input::Down),
                Some(b'u') if &rest[2..end - 1] == b"27" => Some(Input::Escape),
                Some(b'u') if &rest[2..end - 1] == b"13" => Some(Input::Enter),
                _ => None,
            };
            (key, end)
        }
        // Alt and a key: the key alone.
        Some(_) => (None, 1),
        None => (Some(Input::Escape), 1),
    }
}

fn find(hay: &[u8], needle: &[u8]) -> Option<usize> {
    hay.windows(needle.len())
        .position(|window| window == needle)
}

fn partial_suffix(hay: &[u8], mark: &[u8]) -> usize {
    (1..mark.len())
        .rev()
        .find(|&len| hay.len() >= len && mark.starts_with(&hay[hay.len() - len..]))
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_prompt_of_the_runtime_is_pastes_then_enter() {
        let mut keys = Keys::default();
        let got = keys.feed(b"\x1b[200~/tmp/a.png\x1b[201~\x1b[200~hello\nthere\x1b[201~");
        assert_eq!(
            got,
            vec![
                Input::Paste("/tmp/a.png".into()),
                Input::Paste("hello\nthere".into())
            ]
        );
        assert_eq!(keys.feed(b"\r"), vec![Input::Enter]);
    }

    #[test]
    fn a_paste_in_pieces_stays_one() {
        let mut keys = Keys::default();
        assert!(keys.feed(b"\x1b[20").is_empty());
        assert!(keys.feed(b"0~abc\x1b[2").is_empty());
        assert_eq!(keys.feed(b"01~"), vec![Input::Paste("abc".into())]);
    }

    #[test]
    fn keys_of_a_question_and_escape() {
        let mut keys = Keys::default();
        assert_eq!(keys.feed(b"2"), vec![Input::Text("2".into())]);
        assert_eq!(
            keys.feed(b"\x1b[B\x1b[A\r"),
            vec![Input::Down, Input::Up, Input::Enter]
        );
        assert_eq!(keys.feed(b"\x1b"), vec![Input::Escape]);
        assert_eq!(keys.feed(b"\x03"), vec![Input::CtrlC]);
        assert_eq!(
            keys.feed(b"ab\x7f"),
            vec![Input::Text("ab".into()), Input::Backspace]
        );
    }
}
