//! Finds what is secret in one pass over the bytes. No input takes longer than its
//! length says: what is far ahead is looked for once and remembered.

use super::text::SecretText;

/// In order, and none touches another.
pub(super) fn found(raw: &[u8]) -> Vec<(usize, usize)> {
    let text = SecretText::new(raw);
    Scan::new(&text.bytes)
        .run()
        .into_iter()
        .map(|range| text.place(range))
        .collect()
}

struct Scan<'a> {
    bytes: &'a [u8],
    count: usize,
    found: Vec<(usize, usize)>,
    /// What is ahead, looked for once: from where, and where it is.
    aheads: [Option<(usize, usize)>; 18],
}

fn is_word(byte: u8) -> bool {
    is_alnum(byte) || byte == b'_'
}
fn is_letter(byte: u8) -> bool {
    byte.is_ascii_alphabetic()
}
fn is_digit(byte: u8) -> bool {
    byte.is_ascii_digit()
}
fn is_alnum(byte: u8) -> bool {
    byte.is_ascii_alphanumeric()
}
fn is_upper_or_digit(byte: u8) -> bool {
    byte.is_ascii_digit() || byte.is_ascii_uppercase()
}
fn is_quote(byte: u8) -> bool {
    matches!(byte, b'"' | b'\'' | b'`' | b'*')
}
fn is_space(byte: u8) -> bool {
    byte == b' ' || (0x09..=0x0d).contains(&byte) || (0x1c..=0x1f).contains(&byte)
}
fn is_sign(byte: u8) -> bool {
    is_digit(byte)
        || matches!(
            byte,
            b'!' | b'#'..=b'&' | b'+' | b'=' | b'@' | b'^' | b'_' | b'~'
        )
}
fn is_base64(byte: u8) -> bool {
    is_alnum(byte) || matches!(byte, b'+' | b'/' | b'=')
}
fn is_held(byte: u8) -> bool {
    is_word(byte) || matches!(byte, b'-' | b'.' | b'~' | b'+' | b'/' | b'=')
}
fn dashed(byte: u8) -> bool {
    is_word(byte) || byte == b'-'
}
fn dotted(byte: u8) -> bool {
    dashed(byte) || byte == b'.'
}

/// What a name says of the value behind it.
#[derive(Clone, Copy, PartialEq)]
enum Kind {
    /// A password, whatever it is made of.
    Password,
    /// A token, a key or a secret, which has a digit or a sign in it.
    Secret,
    /// A short word that may be one.
    Weak,
}

/// Between a name and its value.
#[derive(Clone, Copy, PartialEq)]
enum Link {
    /// Nothing but a space, after a flag or a command.
    Space,
    /// `is` and the like, in a sentence.
    Word,
    /// A sign.
    Sign,
    /// A sign with nothing around it.
    Tight,
    /// A tag or a table.
    Tag,
}

const PASSWORDS: &[(&str, Kind)] = &[
    ("password", Kind::Password),
    ("passwd", Kind::Password),
    ("passphrase", Kind::Password),
    ("passcode", Kind::Password),
    ("passwort", Kind::Password),
];
const NOT_LATIN: &[&str] = &[
    "п\u{61}p\u{6F}ль",
    "П\u{61}p\u{6F}ль",
    "密码",
    "密碼",
    "パスワード",
    "비밀번호",
    "كلمة السر",
];

impl<'a> Scan<'a> {
    fn new(bytes: &'a [u8]) -> Self {
        Self {
            bytes,
            count: bytes.len(),
            found: Vec::new(),
            aheads: [None; 18],
        }
    }

    fn run(mut self) -> Vec<(usize, usize)> {
        // Each kind goes on behind what it found.
        let (mut keys, mut tokens, mut webs) = (0, 0, 0);
        for at in 0..self.count {
            let byte = self.bytes[at];
            match byte {
                b'-' if at >= keys => {
                    if let Some(range) = self.key(at) {
                        self.found.push(range);
                        keys = range.1;
                    }
                    self.login(at);
                }
                b':' => self.address(at),
                b'?' | b'&' | b'#' => self.query(at),
                _ => {}
            }
            let lower = byte | 0x20;
            if !(lower.is_ascii_lowercase() || byte >= 0x80 || byte == b'1') {
                continue;
            }
            let starts = at == 0 || !is_word(self.bytes[at - 1]);
            if at >= tokens {
                if let Some(end) = self.token(at, starts) {
                    self.found.push((at, end));
                    tokens = end;
                }
            }
            if at >= webs && byte == b'e' {
                if let Some(end) = self.web(at) {
                    self.found.push((at, end));
                    webs = end;
                }
            }
            match lower {
                b'a' => self.header(at),
                b'b' if starts => self.bearer(at),
                b'h' => self.hook(at),
                b'p' => self.putty(at),
                _ => {}
            }
            if let Some((end, kind)) = self.name(at) {
                self.value(end, kind, at);
            }
        }
        self.found.sort_unstable_by_key(|range| range.0);
        let mut out: Vec<(usize, usize)> = Vec::new();
        for range in self.found {
            match out.last_mut() {
                Some(last) if range.0 < last.1 => last.1 = last.1.max(range.1),
                _ => out.push(range),
            }
        }
        out
    }

    // Bytes

    fn at(&self, index: usize) -> u8 {
        self.bytes.get(index).copied().unwrap_or(0)
    }

    fn has(&self, text: &str, at: usize) -> bool {
        self.bytes
            .get(at..)
            .is_some_and(|rest| rest.starts_with(text.as_bytes()))
    }

    /// Whether the text ends here.
    fn has_before(&self, text: &str, at: usize) -> bool {
        self.bytes[..at.min(self.count)].ends_with(text.as_bytes())
    }

    /// Behind the word, in any case.
    fn word(&self, text: &str, at: usize) -> Option<usize> {
        let end = at.checked_add(text.len())?;
        let here = self.bytes.get(at..end)?;
        here.iter()
            .zip(text.bytes())
            .all(|(byte, wanted)| {
                *byte == wanted
                    || wanted.is_ascii_lowercase() && byte.to_ascii_lowercase() == wanted
            })
            .then_some(end)
    }

    fn run_of(
        &self,
        at: usize,
        least: usize,
        most: usize,
        fits: impl Fn(u8) -> bool,
    ) -> Option<usize> {
        let mut end = at;
        while end < self.count && end - at < most && fits(self.bytes[end]) {
            end += 1;
        }
        (at <= self.count && end - at >= least).then_some(end)
    }

    fn any_run(&self, at: usize, least: usize, fits: impl Fn(u8) -> bool) -> Option<usize> {
        self.run_of(at, least, usize::MAX, fits)
    }

    // What is ahead, looked for once

    /// The first place from here that fits, or the end.
    fn next(&mut self, kind: usize, at: usize, fits: impl Fn(&[u8], usize) -> bool) -> usize {
        if let Some((from, to)) = self.aheads[kind] {
            if at >= from && at <= to {
                return to;
            }
        }
        let mut end = at;
        while end < self.count && !fits(self.bytes, end) {
            end += 1;
        }
        self.aheads[kind] = Some((at, end));
        end
    }

    fn value_end(&mut self, from: usize) -> usize {
        self.next(0, from, |bytes, at| {
            is_quote(bytes[at]) || matches!(bytes[at], b',' | b';') || is_space(bytes[at])
        })
    }
    fn sign_at(&mut self, from: usize) -> usize {
        self.next(1, from, |bytes, at| is_sign(bytes[at]))
    }
    fn line_end(&mut self, from: usize) -> usize {
        self.next(2, from, |bytes, at| matches!(bytes[at], b'\n' | b'\r'))
    }
    fn open_at(&mut self, from: usize) -> usize {
        self.next(3, from, |bytes, at| bytes[at] == b'(')
    }
    fn close_at(&mut self, from: usize) -> usize {
        self.next(4, from, |bytes, at| bytes[at] == b')')
    }
    fn space_at(&mut self, from: usize) -> usize {
        self.next(5, from, |bytes, at| {
            is_space(bytes[at]) || bytes[at] == b'"'
        })
    }
    fn blank_at(&mut self, from: usize) -> usize {
        self.next(17, from, |bytes, at| is_space(bytes[at]))
    }
    fn dashed_end(&mut self, from: usize) -> usize {
        self.next(6, from, |bytes, at| !dashed(bytes[at]))
    }
    fn digit_at(&mut self, from: usize) -> usize {
        self.next(7, from, |bytes, at| is_digit(bytes[at]))
    }
    fn sign(&mut self, kind: usize, byte: u8, from: usize) -> usize {
        self.next(kind, from, |bytes, at| bytes[at] == byte)
    }
    fn quote_end(&mut self, quote: u8, from: usize) -> usize {
        let kind = if quote == b'"' { 8 } else { 9 };
        self.next(kind, from, |bytes, at| {
            (bytes[at] == quote || quote != b'"' && bytes[at] == b'\n')
                && (at == 0 || bytes[at - 1] != b'\\')
        })
    }

    /// The name and password of curl -u.
    fn login(&mut self, at: usize) {
        let short = self.has("-u ", at);
        if !(short || self.has("--user ", at)) || at == 0 || !is_space(self.bytes[at - 1]) {
            return;
        }
        let mut back = at;
        while back > 0 && at - back < 200 && self.bytes[back - 1] != b'\n' {
            back -= 1;
        }
        if !(back..at).any(|place| self.has("curl ", place)) {
            return;
        }
        let start = at + if short { 3 } else { 7 };
        let end = self.value_end(start);
        let Some(colon) = self.index_of(b':', start, end.min(start + 200)) else {
            return;
        };
        if end - colon > 4 {
            self.found.push((colon + 1, end));
        }
    }

    fn index_of(&self, byte: u8, from: usize, to: usize) -> Option<usize> {
        let place = self.bytes.get(from..to)?.iter().position(|b| *b == byte)?;
        Some(from + place)
    }

    fn any(&self, from: usize, to: usize, fits: impl Fn(u8) -> bool) -> bool {
        self.bytes
            .get(from..to)
            .is_some_and(|bytes| bytes.iter().any(|byte| fits(*byte)))
    }

    // Keys

    /// A whole private key, to its end or the text's, or what is left of one.
    fn key(&self, at: usize) -> Option<(usize, usize)> {
        if self.has("-----BEGIN ", at) {
            if let Some(head) = self.titled(at + 11) {
                // From here each place is looked at once: what follows is behind it.
                let mut next = head;
                while next < self.count {
                    if self.bytes[next] == b'-' && self.has("-----END ", next) {
                        if let Some(end) = self.titled(next + 9) {
                            return Some((at, end));
                        }
                    }
                    next += 1;
                }
                return Some((at, self.count));
            }
        }
        if !self.has("-----END ", at) {
            return None;
        }
        let end = self.titled(at + 9)?;
        // Its head is cut off. The lines of it before this one.
        let mut start = at;
        while start > 0 && self.bytes[start - 1] == b'\n' {
            let mut line = start - 1;
            while line > 0 && is_base64(self.bytes[line - 1]) {
                line -= 1;
            }
            if start - 1 - line < 16 || !(line == 0 || self.bytes[line - 1] == b'\n') {
                break;
            }
            start = line;
        }
        (start < at).then_some((start, end))
    }

    /// Behind capital letters and spaces that end with PRIVATE KEY and five dashes.
    fn titled(&self, at: usize) -> Option<usize> {
        let mut end = at;
        while end < self.count && (self.bytes[end] == b' ' || is_upper_or_digit(self.bytes[end])) {
            end += 1;
        }
        let whole = if self.has_before(" BLOCK", end) {
            end - 6
        } else {
            end
        };
        (whole >= at + 11 && self.has_before("PRIVATE KEY", whole) && self.has("-----", end))
            .then_some(end + 5)
    }

    fn putty(&mut self, at: usize) {
        let Some(mut next) = self.word("private-lines: ", at) else {
            return;
        };
        while is_digit(self.at(next)) {
            next += 1;
        }
        while matches!(self.at(next), b'\r' | b'\n') {
            next += 1;
        }
        let start = next;
        let mut end = start;
        while let Some(line) = self.any_run(end, 16, is_base64) {
            if line != self.count && self.bytes[line] != b'\n' {
                break;
            }
            end = line;
            next = line + 1;
            if next >= self.count || self.any_run(next, 16, is_base64).is_none() {
                break;
            }
            end = next;
        }
        if end > start {
            self.found.push((start, end));
        }
    }

    // Known shapes

    fn token(&mut self, at: usize, starts: bool) -> Option<usize> {
        let alnum = is_alnum;
        match self.bytes[at] {
            b's' => {
                if starts && self.has("sk-", at) {
                    return self.any_run(at + 3, 16, dashed);
                }
                if self.has("sk_live_", at) || self.has("sk_test_", at) {
                    return self.any_run(at + 8, 16, alnum);
                }
                if self.has("sk-", at) {
                    return self.mixed(at + 3, 16, dashed);
                }
                if self.has("shpat_", at) {
                    return self.mixed(at + 6, 16, alnum);
                }
                if starts && self.has("secret_", at) {
                    return self.mixed(at + 7, 20, alnum);
                }
                if starts && (self.has("sq0atp-", at) || self.has("sq0csp-", at)) {
                    return self.mixed(at + 7, 16, dashed);
                }
                if self.has("sbp_", at) {
                    return self.mixed(at + 4, 16, alnum);
                }
            }
            b'r' => {
                if self.has("rk_live_", at) || self.has("rk_test_", at) {
                    return self.any_run(at + 8, 16, alnum);
                }
                if starts && (self.has("r8_", at) || self.has("re_", at)) {
                    return self.mixed(at + 3, 16, alnum);
                }
                if starts && self.has("rnd_", at) {
                    return self.mixed(at + 4, 16, alnum);
                }
            }
            b'g' => {
                if self.has("github_pat_", at) {
                    return self.any_run(at + 11, 20, is_word);
                }
                if self.has("glpat-", at) {
                    return self.any_run(at + 6, 16, dashed);
                }
                if at + 3 < self.count
                    && self.bytes[at + 1] == b'h'
                    && self.bytes[at + 3] == b'_'
                    && b"pousr".contains(&self.bytes[at + 2])
                {
                    return self.any_run(at + 4, 20, alnum);
                }
                if self.has("gsk_", at) {
                    return self.mixed(at + 4, 16, alnum);
                }
                if self.has("glsa_", at) {
                    return self.mixed(at + 5, 16, is_word);
                }
            }
            b'x' => {
                if self.has("xox", at)
                    && self.at(at + 4) == b'-'
                    && b"abcdeoprs".contains(&self.at(at + 3))
                {
                    return self.any_run(at + 5, 10, |byte| {
                        is_alnum(byte) || matches!(byte, b'-' | b'%')
                    });
                }
                if self.has("xapp-", at) {
                    return self.mixed(at + 5, 12, |byte| is_alnum(byte) || byte == b'-');
                }
                if starts && self.has("xai-", at) {
                    return self.mixed(at + 4, 16, alnum);
                }
            }
            b'A' => {
                if self.has("AKIA", at) || self.has("ASIA", at) || self.has("AROA", at) {
                    return self.run_of(at + 4, 16, 16, is_upper_or_digit);
                }
                if self.has("AIza", at) {
                    return self.any_run(at + 4, 30, dashed);
                }
                if self.has("AGE-SECRET-KEY-1", at) {
                    return self.any_run(at + 16, 16, is_upper_or_digit);
                }
            }
            b'n' => {
                if self.has("npm_", at) {
                    return self.any_run(at + 4, 30, alnum);
                }
                if starts && self.has("ntn_", at) {
                    return self.mixed(at + 4, 16, alnum);
                }
            }
            b'h' => {
                if starts && self.has("hf_", at) {
                    return self.any_run(at + 3, 20, alnum);
                }
                if starts && self.has("hvs.", at) {
                    return self.mixed(at + 4, 16, is_word);
                }
            }
            b'v' => {
                if self.has("vc", at)
                    && self.at(at + 2).is_ascii_lowercase()
                    && self.at(at + 3) == b'_'
                {
                    return self.any_run(at + 4, 20, alnum);
                }
            }
            b'y' if self.has("ya29.", at) => return self.any_run(at + 5, 20, dashed),
            b'w' if self.has("whsec_", at) => {
                return self.mixed(at + 6, 16, |byte| {
                    is_alnum(byte) || matches!(byte, b'+' | b'/')
                })
            }
            b'S' if starts && self.has("SG.", at) => return self.mixed(at + 3, 20, dotted),
            b'd' => {
                if self.has("dop_v1_", at) {
                    return self.mixed(at + 7, 16, alnum);
                }
                if self.has("dckr_pat_", at) {
                    return self.mixed(at + 9, 16, dashed);
                }
            }
            b'p' if starts && self.has("pypi-", at) => return self.mixed(at + 5, 16, dashed),
            b'l' if self.has("lin_api_", at) => return self.mixed(at + 8, 16, alnum),
            b'f' => {
                if self.has("figd_", at) {
                    return self.mixed(at + 5, 16, dashed);
                }
                if starts && self.has("fo1_", at) {
                    return self.mixed(at + 4, 16, is_word);
                }
            }
            b't' if self.has("tskey-", at) => return self.mixed(at + 6, 12, dashed),
            b'P' if self.has("PMAK-", at) => return self.mixed(at + 5, 16, dashed),
            b'1' if starts && self.has("1//0", at) => return self.mixed(at + 4, 20, dashed),
            _ => {}
        }
        None
    }

    /// Behind a run that has a digit in it, so it is no word.
    fn mixed(&mut self, at: usize, least: usize, fits: impl Fn(u8) -> bool) -> Option<usize> {
        let digit = self.digit_at(at);
        if digit.wrapping_sub(at) >= 200 {
            return None;
        }
        self.run_of(at, least, 400, fits).filter(|end| digit < *end)
    }

    /// Three parts with dots, as a web token has, or more.
    fn web(&mut self, at: usize) -> Option<usize> {
        if !self.has("eyJ", at) || at > 0 && is_word(self.bytes[at - 1]) {
            return None;
        }
        let first = self.dashed_end(at + 3);
        if first - at < 13 || self.at(first) != b'.' {
            return None;
        }
        let (mut end, mut parts) = (first, 0);
        while end < self.count && self.bytes[end] == b'.' && parts < 5 {
            end = self.dashed_end(end + 1);
            parts += 1;
        }
        (end - first >= 11).then_some(end)
    }

    // Addresses and headers

    /// The name and password in an address, or the token in front of its host.
    fn address(&mut self, at: usize) {
        let start = if self.has("://", at) {
            at + 3
        } else if self.has(":\\/\\/", at) {
            at + 5
        } else {
            return;
        };
        let end = self.blank_at(start);
        // As it was: up to the first @, without a slash before it.
        let mut next = start;
        while next < end && next - start < 4096 && !matches!(self.bytes[next], b'/' | b'@') {
            next += 1;
        }
        let slash = next;
        let mut last = None;
        if next < end && self.bytes[next] == b'@' {
            last = Some(next);
            // A password may have an @ itself, the host is behind the last one before its path.
            while next < end
                && next - start < 4096
                && self.bytes[next] != b'/'
                && !is_quote(self.bytes[next])
            {
                if self.bytes[next] == b'@' {
                    last = Some(next);
                }
                next += 1;
            }
        } else if next < end {
            let colon = self.index_of(b':', start, slash).filter(|colon| {
                slash > colon + 1 && self.any(colon + 1, slash, |byte| !is_digit(byte))
            });
            // A slash in the password. A port is of digits.
            if colon.is_none() || self.sign(10, b'@', next) >= end {
                return;
            }
            while next < end
                && next - start < 512
                && !matches!(self.bytes[next], b'"' | b'\'' | b'`')
            {
                if self.bytes[next] == b'@' {
                    last = Some(next);
                }
                next += 1;
            }
        }
        let Some(last) = last.filter(|last| *last > start) else {
            return;
        };
        // A name alone is no secret, a token is.
        let is_secret = if self.any(start, last, |byte| byte == b':') {
            last > start + 1
        } else {
            last - start >= 12
                && self.any(start, last, is_digit)
                && !self.any(start, last, is_quote)
        };
        if is_secret {
            self.found.push((start, last));
        }
    }

    fn query(&mut self, at: usize) {
        let Some(end) = ["key=", "sig=", "signature="]
            .iter()
            .find_map(|name| self.word(name, at + 1))
        else {
            return;
        };
        let stop = self
            .value_end(end)
            .min(self.sign(15, b'&', end))
            .min(self.sign(16, b'#', end));
        if stop - end >= 6 && self.sign_at(end) < stop {
            self.found.push((end, stop));
        }
    }

    fn hook(&mut self, at: usize) {
        let range = self
            .word("hooks.slack.com/services/", at)
            .and_then(|start| {
                let end = self.any_run(start, 10, |byte| is_alnum(byte) || byte == b'/')?;
                Some((start, end))
            });
        self.found.extend(range);
    }

    /// After a word that says so.
    fn bearer(&mut self, at: usize) {
        for (name, least) in [("bearer", 8), ("basic", 12)] {
            let Some(end) = self.word(name, at) else {
                continue;
            };
            let is_bearer = name == "bearer";
            if self.at(end) == b' ' {
                let stop =
                    self.any_run(end + 1, least, if is_bearer { is_held } else { is_base64 });
                if let Some(stop) = stop {
                    return self.found.push((end + 1, stop));
                }
            }
            if !is_bearer {
                return;
            }
            let mut next = end;
            while next < self.count
                && next - end < 6
                && (is_space(self.bytes[next]) || matches!(self.bytes[next], b':' | b'='))
            {
                next += 1;
            }
            if next <= end {
                return;
            }
            let Some(stop) = self.any_run(next, 8, is_held) else {
                return;
            };
            // A word with a capital at its start is a word.
            if self.sign_at(next) < stop
                || self.any(next + 1, stop.min(next + 64), |byte| {
                    byte.is_ascii_uppercase()
                })
            {
                self.found.push((next, stop));
            }
            return;
        }
    }

    fn header(&mut self, at: usize) {
        let Some(mut next) = self.word("authorization", at) else {
            return;
        };
        next = self.skip(next, 3, |byte| is_quote(byte) || byte == b'\\');
        next = self.skip(next, 4, |byte| byte == b' ');
        if !matches!(self.at(next), b':' | b'=') {
            return;
        }
        next += 1;
        next = self.skip(next, 6, is_space);
        next = self.skip(next, 3, |byte| is_quote(byte) || byte == b'\\');
        // The way it is said comes first.
        let scheme = self.run_of(next, 2, 24, |byte| is_alnum(byte) || byte == b'-');
        if let Some(scheme) = scheme {
            if scheme < self.count && (is_space(self.bytes[scheme]) || self.bytes[scheme] == b':') {
                let before = next;
                next = self.skip(scheme, 6, |byte| is_space(byte) || byte == b':');
                if self.any_run(next, 6, is_held).is_none() {
                    next = before;
                }
            }
        }
        let end = self.value_end(next);
        if end - next >= 8 && self.sign_at(next) < end {
            self.found.push((next, end));
        }
    }

    fn skip(&self, from: usize, most: usize, fits: impl Fn(u8) -> bool) -> usize {
        let mut next = from;
        let stop = from.saturating_add(most);
        while next < self.count && next < stop && fits(self.bytes[next]) {
            next += 1;
        }
        next
    }

    // Names

    /// Behind a name that says secret. Anywhere in a longer one, as in DB_PASSWORD.
    fn name(&self, at: usize) -> Option<(usize, Kind)> {
        use Kind::{Password, Secret, Weak};
        let pair = |first: &str| {
            let mut next = self.word(first, at)?;
            if matches!(self.at(next), b'_' | b'-' | b'.' | b' ') {
                next += 1;
            }
            self.word("key", next)
        };
        // A part of a name by itself, as in DB_PASS.
        let is_part = at == 0 || !is_alnum(self.bytes[at - 1]) && self.bytes[at - 1] < 0x80;
        let short = |text: &str| {
            let end = self.word(text, at).filter(|_| is_part)?;
            (end >= self.count || !is_alnum(self.bytes[end]) && self.bytes[end] != b'_')
                .then_some(end)
        };
        let first = |strongs: &[(&str, Kind)], keys: &[&str], shorts: &[(&str, Kind)]| {
            let key = keys.iter().find_map(|text| pair(text));
            key.map(|end| (end, Secret))
                .or_else(|| {
                    strongs
                        .iter()
                        .find_map(|(text, kind)| Some((self.word(text, at)?, *kind)))
                })
                .or_else(|| {
                    shorts
                        .iter()
                        .find_map(|(text, kind)| Some((short(text)?, *kind)))
                })
        };
        match self.bytes[at] | 0x20 {
            b'p' => first(
                PASSWORDS,
                &["private"],
                &[("pass", Weak), ("pwd", Weak), ("pw", Weak)],
            ),
            b's' => first(
                &[("secret", Secret), ("senha", Password)],
                &["secret", "signing"],
                &[("session", Weak)],
            ),
            b'a' => first(
                &[],
                &["api", "access", "auth", "account"],
                &[("auth", Weak)],
            ),
            b'e' => first(&[], &["encryption"], &[]),
            b'm' => first(&[("mot de passe", Password)], &["master"], &[]),
            b'l' => first(&[], &["license"], &[]),
            b't' => first(&[("token", Secret)], &[], &[]),
            b'c' => first(
                &[("credential", Secret), ("contraseña", Password)],
                &[],
                &[("creds", Secret), ("cookie", Weak)],
            ),
            b'j' => short("jwt").map(|end| (end, Secret)),
            b'o' => short("otp").map(|end| (end, Weak)),
            b'k' => first(&[("kennwort", Password)], &[], &[]),
            b'w' => first(&[("wachtwoord", Password)], &[], &[]),
            b'h' => first(&[("hasło", Password)], &[], &[]),
            _ if self.bytes[at] >= 0x80 => NOT_LATIN
                .iter()
                .find_map(|text| Some((self.word(text, at)?, Password))),
            _ => None,
        }
    }

    // Between a name and its value

    fn value(&mut self, end: usize, kind: Kind, start: usize) {
        // One more letter makes it more than one.
        if let Some(more) = self.word("s", end) {
            if !is_letter(self.at(more)) {
                self.link(more, kind, start);
            }
        }
        self.link(end, kind, start);
    }

    fn link(&mut self, from: usize, kind: Kind, start: usize) {
        // As it was: quotes, four spaces, a sign, four spaces, quotes.
        if kind != Kind::Weak {
            self.plain_value(from);
        }
        let blank = |byte: u8| byte == b' ' || byte == b'\t';
        // Nothing here is longer than this, but for spaces, and those are no name's.
        let mut next = self.skip(from, 4, |byte| is_quote(byte) || byte == b'\\');
        if self.at(next) == b']' && self.at(next + 1) == b'(' {
            return self.take(next + 2, kind, Link::Sign);
        }
        if self.at(next) == b']' {
            next += 1;
        }
        // A tag: <password>x</password>, <key>password</key><string>x</string>.
        if matches!(self.at(next), b'>' | b'<') {
            let Some(behind) = self.tags(next) else {
                return;
            };
            let before = self.at(start.wrapping_sub(1));
            if matches!(before, b'<' | b'>') {
                self.take(behind, kind, Link::Tag);
            }
            return;
        }
        // The pair {"name": "password", "value": "x"}.
        if next > from || matches!(self.at(next), b'\n' | b',') {
            let other = self.skip(next, 24, |byte| {
                is_space(byte) || is_quote(byte) || byte == b',' || byte == b'\\'
            });
            if other > next {
                if let Some(behind) = self.word("value", other) {
                    let mut behind = behind;
                    while behind < self.count
                        && behind < other + 10
                        && (is_quote(self.bytes[behind])
                            || matches!(self.bytes[behind], b'\\' | b' '))
                    {
                        behind += 1;
                    }
                    if matches!(self.at(behind), b':' | b'=') {
                        return self.take(behind + 1, kind, Link::Sign);
                    }
                }
            }
        }
        let gap = next;
        next = self.skip(next, usize::MAX, blank);
        // A note: password (prod): x
        if self.at(next) == b'(' && next > gap {
            let mut close = next;
            while close < self.count
                && close - next < 24
                && !matches!(self.bytes[close], b')' | b'\n')
            {
                close += 1;
            }
            if self.at(close) == b')' && self.at(close + 1) == b':' {
                next = close + 1;
            }
        }
        let signed = next;
        // One of the signs, and what may follow it.
        for text in [
            ":=", "=>", "->", "==", "::", "?=", "+=", "~=", "?:", "%3D", "%3A", "=", ":", "|",
        ] {
            if !self.has(text, next) {
                continue;
            }
            next += text.len();
            // A path of code, or what a function gives back.
            if kind == Kind::Weak && matches!(text, "->" | "::") {
                return;
            }
            let after = next;
            if text == "|" {
                next = self.skip(next, usize::MAX, blank);
                return self.take(next, kind, Link::Word);
            }
            if let Some(behind) = self.word("is", self.spaced(next)) {
                if is_space(self.at(behind)) {
                    next = behind;
                }
            }
            let tight = signed == gap && next == after && !is_space(self.at(next));
            return self.take(next, kind, if tight { Link::Tight } else { Link::Sign });
        }
        if next <= gap {
            return;
        }
        for text in ["is", "was"] {
            let Some(end) = self.word(text, next).filter(|end| !is_word(self.at(*end))) else {
                continue;
            };
            next = end;
            if self.at(next) == b':' {
                next += 1;
            }
            if let Some(behind) = self.word("now", self.spaced(next)) {
                if is_space(self.at(behind)) {
                    next = behind;
                }
            }
            return self.take(next, kind, Link::Word);
        }
        if self.at(next) == b'-' && self.at(next + 1) == b' ' {
            return self.take(next + 2, kind, Link::Word);
        }
        if self.bytes[gap] == b'\t' || self.is_command(start, next) {
            self.take(next, kind, Link::Space);
        }
    }

    fn spaced(&self, from: usize) -> usize {
        self.skip(from, 8, |byte| byte == b' ' || byte == b'\t')
    }

    /// Behind one or a few tags and what is blank between them.
    fn tags(&self, from: usize) -> Option<usize> {
        let (mut next, mut seen) = (from, 0);
        if self.at(next) == b'>' {
            next += 1;
            seen += 1;
        }
        while seen < 5 {
            let end = self.skip(next, 8, is_space);
            if self.at(end) != b'<' || end + 1 >= self.count {
                break;
            }
            // Its own end, and nothing between.
            let mut close = end + 1;
            while close < self.count
                && close < end + 40
                && !matches!(self.bytes[close], b'>' | b'<' | b'\n')
            {
                close += 1;
            }
            if self.at(close) != b'>' || !(self.at(end + 1) == b'/' || is_letter(self.at(end + 1)))
            {
                break;
            }
            next = close + 1;
            seen += 1;
        }
        (seen > 0).then_some(next)
    }

    /// Whether the name stands where its value comes after a space: a flag, or a command
    /// that sets something.
    fn is_command(&self, start: usize, behind: usize) -> bool {
        let mut from = start;
        while from > 0
            && start - from < 48
            && (is_word(self.bytes[from - 1]) || matches!(self.bytes[from - 1], b'-' | b'.'))
        {
            from -= 1;
        }
        if self.has("--", from) && (from == 0 || is_space(self.bytes[from - 1])) {
            return true;
        }
        let before = |text: &str| {
            from.checked_sub(text.len())
                .is_some_and(|place| self.word(text, place).is_some())
        };
        if self.has_before("ENV ", from) || self.has_before("ARG ", from) {
            return true;
        }
        if ["setx ", "set -x ", "set -gx ", "set -ux "]
            .iter()
            .any(|text| before(text))
        {
            return true;
        }
        // WITH PASSWORD 'x', and a line of netrc.
        if before("with ") && is_quote(self.at(behind)) {
            return true;
        }
        let mut back = from;
        while back > 0 && from - back < 80 && self.bytes[back - 1] != b'\n' {
            back -= 1;
        }
        (back..from).any(|place| self.word("login ", place).is_some())
    }

    // The value

    /// The rule of before, which nothing of the new ones may be less than.
    fn plain_value(&mut self, from: usize) {
        let mut next = self.skip(from, 3, is_quote);
        next = self.skip(next, 4, is_space);
        if next >= self.count {
            return;
        }
        if matches!(self.bytes[next], b'=' | b':') {
            next += 1;
        } else {
            match self.word("is", next) {
                Some(end)
                    if !is_word(self.at(next.wrapping_sub(1)))
                        && (end >= self.count || !is_word(self.bytes[end])) =>
                {
                    next = end;
                }
                _ => return,
            }
        }
        next = self.skip(next, 4, is_space);
        next = self.skip(next, 3, is_quote);
        let end = self.value_end(next);
        if self.length(next, end, 6)
            && !matches!(self.bytes[next], b'$' | b'<')
            && !self.has("⟦", next)
            && self.sign_at(next) < end
            && self.open_at(next) >= end
        {
            self.found.push((next, end));
        }
    }

    /// So many characters, however many bytes each has.
    fn length(&self, from: usize, end: usize, least: usize) -> bool {
        let bytes = self.bytes.get(from..end).unwrap_or_default();
        bytes
            .iter()
            .filter(|byte| **byte & 0xc0 != 0x80)
            .take(least)
            .count()
            >= least
    }

    /// The value from here, behind what may stand in front of it.
    fn take(&mut self, from: usize, kind: Kind, link: Link) {
        let (mut next, mut lines) = (from, 0);
        // Blanks, a line break or two, a tag, and the marks of YAML and Markdown.
        for _ in 0..12 {
            if next >= self.count {
                break;
            }
            let byte = self.bytes[next];
            if matches!(byte, b' ' | b'\t') {
                next = self.skip(next, usize::MAX, |byte| matches!(byte, b' ' | b'\t'));
                continue;
            }
            if matches!(byte, b'\n' | b'\r') {
                if lines >= 2 || !matches!(link, Link::Sign | Link::Tight) {
                    return;
                }
                lines += usize::from(byte == b'\n');
                next += 1;
                continue;
            }
            if byte == b'\\' && self.at(next + 1) == b'\n' {
                next += 2;
                continue;
            }
            if byte == b'<' && link != Link::Tag && self.at(next + 1) == b'/' {
                if let Some(behind) = self.tags(next) {
                    next = behind;
                    continue;
                }
            }
            let one = self.at(next + 1);
            if matches!(byte, b'|' | b'>')
                && (one == b'\n' || one == b'-' && self.at(next + 2) == b'\n')
            {
                next += if one == b'\n' { 1 } else { 2 };
            } else if byte == b'-' && one == b' ' && lines > 0 {
                next += 2;
            } else if self.has("!!str ", next) {
                next += 6;
            } else if let Some(end) = self
                .run_of(next + 1, 1, 20, is_word)
                .filter(|end| byte == b'&' && lines == 0 && self.at(*end) == b' ')
            {
                next = end;
            } else if byte == b'*'
                && one == b'*'
                && (link != Link::Tight || self.at(next + 2) == b' ')
            {
                next += 2;
            } else {
                break;
            }
        }
        if next >= self.count {
            return;
        }
        // What wraps it: Some("x"), b'x', ["x"], (x), {"value": "x"}.
        for text in ["Some(", "Ok(", "str(", "String(", "bytes(", "Secret("] {
            if self.has(text, next) && is_quote(self.at(next + text.len())) {
                next += text.len();
                break;
            }
        }
        let mut close = 0;
        if matches!(self.bytes[next], b'[' | b'(' | b'{') {
            close = match self.bytes[next] {
                b'[' => b']',
                b'(' => b')',
                _ => b'}',
            };
            let inside = self.blanks(next + 1);
            if self.bytes[next] == b'{' && (is_quote(self.at(inside)) || self.at(inside) == b'\\') {
                let behind = self.skip(inside, 2, |byte| is_quote(byte) || byte == b'\\');
                let Some(mut word) = self.word("value", behind) else {
                    return;
                };
                while word < self.count
                    && word < behind + 10
                    && (is_quote(self.bytes[word]) || matches!(self.bytes[word], b'\\' | b' '))
                {
                    word += 1;
                }
                if self.at(word) != b':' {
                    return;
                }
                next = self.blanks(word + 1);
                close = 0;
            } else {
                next = inside;
            }
        }
        if next >= self.count {
            return;
        }
        if b"bBrRuUfF$@".contains(&self.bytes[next]) && matches!(self.at(next + 1), b'"' | b'\'') {
            next += 1;
        }
        let is_escaped = self.bytes[next] == b'\\' && matches!(self.at(next + 1), b'"' | b'\'');
        next += usize::from(is_escaped);
        if next >= self.count {
            return;
        }
        let quote = self.bytes[next];
        if is_quote(quote) {
            return self.take_quoted(next, quote, is_escaped, kind, link);
        }
        let mut end = self.value_end(next);
        if link == Link::Tag || close != 0 {
            // To the next tag, or to what closes it.
            let (place, stop) = match close {
                b']' => (12, b']'),
                b')' => (13, b')'),
                b'}' => (14, b'}'),
                _ => (11, b'<'),
            };
            end = end.min(self.sign(place, stop, next));
        } else if kind == Kind::Password
            && link == Link::Tight
            && self.at(end) == b';'
            && self.at(end + 1) > b' '
        {
            // A password may have a semicolon in it. What follows one in a line of settings
            // goes with it.
            end = self.space_at(end);
        }
        if self.accepts(next, end, kind, link, false) {
            self.found.push((next, end));
        }
    }

    fn take_quoted(&mut self, next: usize, quote: u8, is_escaped: bool, kind: Kind, link: Link) {
        let mut begin = next;
        while begin < self.count && begin < next + 4 && self.bytes[begin] == quote {
            begin += 1;
        }
        let is_triple = begin - next >= 3;
        let is_plain = matches!(quote, b'"' | b'\'');
        let end = if is_escaped {
            // To the next escaped one, whatever kind.
            let mut stop = begin;
            while stop < self.count
                && stop - begin < 4096
                && !matches!(self.bytes[stop], b'\\' | b'\n')
            {
                stop += 1;
            }
            stop
        } else if is_plain {
            let stop = self.quote_end(quote, begin);
            if quote == b'"' && !is_triple {
                stop.min(self.line_end(begin))
            } else {
                stop
            }
        } else {
            self.value_end(begin)
        };
        // One that closes what is before it opens nothing.
        if begin < self.count && b"),];:} ".contains(&self.bytes[begin]) {
            return;
        }
        let link = if is_plain { Link::Tight } else { link };
        if end > begin && self.accepts(begin, end, kind, link, is_plain) {
            self.found.push((begin, end));
        }
    }

    fn blanks(&self, from: usize) -> usize {
        self.skip(from, 24, is_space)
    }

    fn accepts(
        &mut self,
        from: usize,
        end: usize,
        kind: Kind,
        link: Link,
        is_quoted: bool,
    ) -> bool {
        if end <= from || self.is_reference(from, end) {
            return false;
        }
        let has_sign = self.sign_at(from) < end;
        if !is_quoted && self.is_code(from, end) {
            return false;
        }
        match kind {
            Kind::Password if is_quoted || link == Link::Tight => {
                self.length(from, end, if has_sign { 4 } else { 3 })
                    && !self.is_placeholder(from, end)
            }
            Kind::Password => has_sign && self.length(from, end, 6),
            // So many of something are no secret.
            Kind::Secret if self.is_number(from, end) => false,
            Kind::Secret => {
                has_sign && self.length(from, end, 6)
                    || is_quoted
                        && self.length(from, end, 16)
                        && !self.any(from, end.min(from + 64), |byte| byte == b' ')
            }
            Kind::Weak => {
                has_sign
                    && self.digit_at(from) < end
                    && self.length(from, end, 6)
                    && !self.is_number(from, end)
            }
        }
    }

    /// `$NAME`, `${NAME}`, `$(command)` and `<what to put there>` name a secret and are none.
    fn is_reference(&self, from: usize, end: usize) -> bool {
        match self.bytes[from] {
            b'$' => {
                if matches!(self.at(from + 1), b'{' | b'(') {
                    return true;
                }
                let mut next = from + 1;
                while next < end
                    && next - from < 64
                    && (is_word(self.bytes[next]) || self.bytes[next] == b':')
                {
                    next += 1;
                }
                next > from + 1 && (next == end || next + 1 >= end && !is_sign(self.bytes[end - 1]))
            }
            b'<' => {
                let mut next = from + 1;
                while next < self.count
                    && next - from < 64
                    && !matches!(self.bytes[next], b'>' | b'\n')
                {
                    next += 1;
                }
                self.at(next) == b'>'
            }
            _ => self.has("⟦secret", from),
        }
    }

    /// A call, or a type with another in it.
    fn is_code(&mut self, from: usize, end: usize) -> bool {
        let mut next = from;
        while next < end
            && next - from < 80
            && (is_word(self.bytes[next]) || matches!(self.bytes[next], b'.' | b':'))
        {
            next += 1;
        }
        if next <= from || next >= end {
            return false;
        }
        match self.bytes[next] {
            b'(' => self.close_at(next) < end || next + 1 == end,
            // A place in a list.
            b'[' if self.bytes[end - 1] == b']' => true,
            b'<' => {
                let mut close = next;
                while close < end && close - next < 64 && self.bytes[close] != b'>' {
                    close += 1;
                }
                close < end && self.bytes[close] == b'>'
            }
            _ => false,
        }
    }

    fn is_number(&self, from: usize, end: usize) -> bool {
        self.bytes[from..end]
            .iter()
            .all(|byte| is_digit(*byte) || matches!(byte, b'.' | b',' | b'_' | b'%'))
    }

    /// Words that stand where a value comes and are none.
    fn is_placeholder(&self, from: usize, end: usize) -> bool {
        let mut last = end;
        while last > from && b"?!.:)]}".contains(&self.bytes[last - 1]) {
            last -= 1;
        }
        const WORDS: &[&str] = &[
            "string",
            "str",
            "text",
            "none",
            "null",
            "nil",
            "true",
            "false",
            "undefined",
            "required",
            "optional",
            "bool",
            "int",
            "any",
            "password",
            "hidden",
            "yes",
            "no",
            "void",
            "self",
            "object",
            "number",
        ];
        last == from || WORDS.iter().any(|word| self.word(word, from) == Some(last))
    }
}
