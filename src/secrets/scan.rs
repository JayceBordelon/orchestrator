//! Finds what is secret in one pass over the bytes. No input takes longer than its
//! length says: what is far ahead is looked for once and remembered.

use std::sync::LazyLock;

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
    ("passkey", Kind::Secret),
];
const PASSWORDS_SHORT: &[(&str, Kind)] = &[
    ("pass", Kind::Weak),
    ("pwd", Kind::Weak),
    ("pw", Kind::Weak),
    ("psk", Kind::Weak),
    ("pincode", Kind::Weak),
    ("phpsessid", Kind::Weak),
];
const SESSIONS_SHORT: &[(&str, Kind)] = &[
    ("session", Kind::Weak),
    ("sid", Kind::Weak),
    ("sessid", Kind::Weak),
    ("sessionid", Kind::Weak),
];
const RECOVERY: &[(&str, Kind)] = &[
    ("recovery code", Kind::Weak),
    ("recovery codes", Kind::Weak),
];

/// Commands, their flags, and whether a name and a colon stand before the password.
const COMMANDS: &[(&str, &[&str], bool)] = &[
    ("curl", &["-u ", "--user ", "-U ", "--proxy-user "], true),
    ("wget", &["--user "], true),
    ("ftp", &["-u "], true),
    ("smbclient", &["-U "], true),
    ("mysql", &["-p"], false),
    ("mysqldump", &["-p"], false),
    ("mongo", &["-p "], false),
    ("sshpass", &["-p ", "-p"], false),
    ("login", &["-p ", "-P "], false),
    ("redis-cli", &["-a "], false),
    ("zip", &["-P "], false),
    ("7z", &["-p"], false),
    ("rar", &["-hp", "-p"], false),
    (
        "openssl",
        &["-k ", "-passin pass:", "-passout pass:", "-pass pass:"],
        false,
    ),
    ("ldapsearch", &["-w "], false),
    ("add-generic-password", &["-w "], false),
    ("htpasswd", &["-b "], false),
    ("sqlcmd", &["-P "], false),
    ("rcon", &["-p "], false),
    ("xfreerdp", &["/p:"], false),
    ("ipmitool", &["-P "], false),
];
const IDS: &[&str] = &[
    "toolu_",
    "msg_",
    "req_",
    "call_",
    "chatcmpl-",
    "term_",
    "wf_",
    "run_",
    "ssh-",
    "sha256-",
    "sha512-",
    "sha1-",
    "session_",
    "file-",
    "file_",
];
const ENDINGS: &[&str] = &[
    "json", "jsonl", "yaml", "yml", "toml", "env", "txt", "pem", "md", "rs", "swift", "py", "js",
    "ts", "tsx", "go", "conf", "cfg", "ini", "plist", "csv", "log", "crt", "cer", "p12", "pfx",
    "jks", "gpg", "asc", "pub", "sqlite", "java", "lock", "xml", "html", "kdbx", "sock", "zip",
    "tar", "gz",
];
/// Words too, so only in a folder.
const IN_FOLDERS: &[&str] = &[
    "key", "token", "db", "sh", "rb", "kt", "c", "h", "enc", "keychain",
];

/// Names in other languages.
const OTHER_PASSWORDS: &[&str] = &[
    "contraseña",
    "contrasenya",
    "mot de passe",
    "passwort",
    "kennwort",
    "wachtwoord",
    "senha",
    "palavra-passe",
    "parola",
    "hasło",
    "heslo",
    "jelszó",
    "salasana",
    "lösenord",
    "adgangskode",
    "passord",
    "şifre",
    "geslo",
    "lozinka",
    "slaptažodis",
    "parool",
    "pasahitza",
    "kata sandi",
    "mật khẩu",
    "κωδικός",
    "пароль",
    "Пароль",
    "парола",
    "лозинка",
    "סיסמה",
    "كلمة السر",
    "كلمة المرور",
    "पासवर्ड",
    "รหัสผ่าน",
    "密码",
    "密碼",
    "口令",
    "パスワード",
    "暗証番号",
    "비밀번호",
    "암호",
];
const OTHER_SECRETS: &[&str] = &[
    "geheimnis",
    "geheimschlüssel",
    "api-schlüssel",
    "clé secrète",
    "clé api",
    "clave secreta",
    "clave api",
    "jeton",
    "токен",
    "секрет",
    "令牌",
    "密钥",
    "トークン",
    "토큰",
    "chiave segreta",
    "chave secreta",
    "chave api",
];

struct Other {
    name: Vec<u8>,
    kind: Kind,
    /// A short word of plain letters stands by itself.
    is_whole: bool,
}

/// As `SecretText` reads them, by their first byte.
static OTHERS: LazyLock<Vec<Vec<Other>>> = LazyLock::new(|| {
    let mut found: Vec<Vec<Other>> = (0..256).map(|_| Vec::new()).collect();
    for (texts, kind) in [
        (OTHER_PASSWORDS, Kind::Password),
        (OTHER_SECRETS, Kind::Secret),
    ] {
        for text in texts {
            let name = SecretText::new(text.as_bytes()).bytes;
            let Some(first) = name.first().copied() else {
                continue;
            };
            let is_whole = name.len() < 8 && name.is_ascii();
            found[usize::from(first)].push(Other {
                name,
                kind,
                is_whole,
            });
        }
    }
    found
});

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
                    self.flag(at);
                }
                b':' => self.address(at),
                b'?' | b'&' | b'#' => self.query(at),
                b'$' => self.hash(at),
                b'"' => self.jwk(at),
                _ => {}
            }
            let lower = byte | 0x20;
            let starts = at == 0 || !is_word(self.bytes[at - 1]);
            if !(lower.is_ascii_lowercase() || byte >= 0x80 || is_digit(byte) && starts) {
                continue;
            }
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
                b'a' => {
                    self.header(at);
                    let range = self.word("api/webhooks/", at).and_then(|start| {
                        let end = self.any_run(start, 20, |byte| dashed(byte) || byte == b'/')?;
                        Some((start, end))
                    });
                    self.found.extend(range);
                }
                b'b' if starts => self.bearer(at),
                b'h' => self.hook(at),
                b'p' => self.putty(at),
                _ => {}
            }
            if let Some((end, kind)) = self.name(at, starts) {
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
            is_quote(bytes[at]) && bytes[at] != b'*'
                || matches!(bytes[at], b',' | b';')
                || is_space(bytes[at])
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

    /// Commands that take a password or a token behind a short flag, as in `curl -u me:x`.
    fn flag(&mut self, at: usize) {
        if at == 0
            || !is_space(self.bytes[at - 1])
            || !(is_letter(self.at(at + 1)) || self.at(at + 1) == b'-')
        {
            return;
        }
        for (name, flags, is_pair) in COMMANDS {
            let Some(flag) = flags.iter().find(|flag| self.has(flag, at)) else {
                continue;
            };
            let mut back = at;
            while back > 0 && at - back < 160 && self.bytes[back - 1] != b'\n' {
                back -= 1;
            }
            let is_there = (back..at).any(|place| {
                self.word(name, place).is_some() && (place == 0 || !is_word(self.bytes[place - 1]))
            });
            if !is_there {
                continue;
            }
            let mut start = at + flag.len();
            while is_quote(self.at(start)) {
                start += 1;
            }
            let end = self.value_end(start);
            if *is_pair {
                let colon = (start..end.min(start + 200))
                    .find(|place| matches!(self.bytes[*place], b':' | b'%'));
                let Some(colon) = colon.filter(|colon| end - colon > 4) else {
                    continue;
                };
                self.found.push((colon + 1, end));
            } else if end - start >= 4
                && !self.is_reference(start, end)
                && (self.sign_at(start) < end || end - start >= 8 && flag.len() > 2)
            {
                self.found.push((start, end));
            }
            return;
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
        let head = if self.has("-----BEGIN ", at) {
            self.titled(at + 11)
        } else if self.has("---- BEGIN SSH2 ENCRYPTED PRIVATE KEY ----", at) {
            Some(at + 43)
        } else {
            None
        };
        if let Some(head) = head {
            // From here each place is looked at once: what follows is behind it.
            let mut next = head;
            while next < self.count {
                if self.bytes[next] == b'-' {
                    if self.has("-----END ", next) {
                        if let Some(end) = self.titled(next + 9) {
                            return Some((at, end));
                        }
                    }
                    if self.has("---- END SSH2", next) {
                        return Some((at, next));
                    }
                }
                next += 1;
            }
            return Some((at, self.count));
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
            b'p' => {
                if starts && self.has("pypi-", at) {
                    return self.mixed(at + 5, 16, dashed);
                }
                if self.has("pk_live_", at) {
                    return None;
                }
            }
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
        if !starts {
            return None;
        }
        if self.has("xprv", at) || self.has("zprv", at) || self.has("APA91b", at) {
            return self.run_of(at + 4, 40, 400, dashed);
        }
        // A seed of a bot's or a wallet's key.
        let alone = |end: &usize| *end >= self.count || !is_word(self.bytes[*end]);
        let seed = match self.bytes[at] {
            b'S' => self.run_of(at, 56, 58, is_upper_or_digit),
            b'5' | b'K' | b'L' => self.run_of(at, 51, 52, is_alnum),
            _ => None,
        };
        if let Some(end) = seed.filter(|end| alone(end) && self.is_wild(at, *end)) {
            return Some(end);
        }
        self.shaped(at)
    }

    /// What a maker's tokens look like: a short word, a mark, perhaps more of those, and
    /// then letters of both sizes and digits that go in and out of each other.
    fn shaped(&self, at: usize) -> Option<usize> {
        if IDS.iter().any(|id| self.has(id, at)) {
            return None;
        }
        // A part of an address, of a path or of the name of a package is a hash.
        if at > 0 && b"-/.@+".contains(&self.bytes[at - 1]) {
            return None;
        }
        let (mut next, mut parts) = (at, 0);
        while parts < 3 {
            let start = next;
            next = self.skip(next, 12, is_alnum);
            let mark = self.at(next);
            if next <= start + 1
                || next >= self.count
                || !(matches!(mark, b'_' | b'-') || mark == b'.' && parts > 0)
            {
                break;
            }
            next += 1;
            parts += 1;
            let end = self.run_of(next, 20, 400, is_alnum);
            if let Some(end) = end.filter(|end| self.is_wild(next, *end)) {
                // Parts of the same kind behind it.
                let mut last = end;
                while matches!(self.at(last), b'_' | b'-' | b'.') {
                    let more = self.run_of(last + 1, 6, 400, is_alnum);
                    match more.filter(|more| self.is_wild(last + 1, *more)) {
                        Some(more) => last = more,
                        None => break,
                    }
                }
                let is_file = [".tar", ".zip", ".tgz", ".gz", ".whl", ".nar"]
                    .iter()
                    .any(|text| self.has(text, last) || self.has(text, end));
                return (!is_file).then_some(last);
            }
        }
        // Digits, then as many letters and more, as a bot of Telegram has.
        if is_digit(self.bytes[at]) {
            let colon = self.run_of(at, 8, 10, is_digit);
            if let Some(colon) = colon.filter(|colon| self.at(*colon) == b':') {
                let end = self.run_of(colon + 1, 30, 60, dashed);
                if let Some(end) = end.filter(|end| self.is_wild(colon + 1, *end)) {
                    return Some(end);
                }
            }
        }
        // Two or three parts with dots, the first and the last of them wild.
        let dot = self.run_of(at, 20, 120, dashed);
        if let Some(dot) = dot.filter(|dot| self.at(*dot) == b'.' && self.is_wild(at, *dot)) {
            if let Some(second) = self.run_of(dot + 1, 5, 400, dashed) {
                if self.at(second) == b'.' {
                    if let Some(third) = self.run_of(second + 1, 16, 400, dashed) {
                        return Some(third);
                    }
                }
                if second - dot > 20 && self.is_wild(dot + 1, second) {
                    return Some(second);
                }
            }
        }
        for text in ["dapi", "key-", "SK", "AC"] {
            if self.has(text, at) {
                let hex = |byte: u8| is_digit(byte) || (b'a'..=b'f').contains(&byte);
                let end = self.run_of(at + text.len(), 32, 40, hex);
                if let Some(end) =
                    end.filter(|end| *end >= self.count || !is_word(self.bytes[*end]))
                {
                    return Some(end);
                }
            }
        }
        None
    }

    /// Letters and digits that change from one to the other more than words do, with both
    /// sizes of letters or no word in them.
    fn is_wild(&self, from: usize, end: usize) -> bool {
        let (mut changes, mut upper, mut lower, mut digits, mut last) = (0, 0, 0, 0, 0);
        for byte in &self.bytes[from..end.min(from + 64)] {
            let kind = match byte {
                b'0'..=b'9' => {
                    digits += 1;
                    1
                }
                b'A'..=b'Z' => {
                    upper += 1;
                    2
                }
                b'a'..=b'z' => {
                    lower += 1;
                    3
                }
                _ => 0,
            };
            if last != 0 && kind != 0 && kind != last && (kind == 1 || last == 1 || kind == 2) {
                changes += 1;
            }
            last = kind;
        }
        digits > 0 && upper > 1 && lower > 1 && changes >= 4
            || digits > 3 && changes >= 6 && (upper > 0 || lower > 0)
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
        let Some(end) = [
            "key=",
            "sig=",
            "signature=",
            "x-amz-signature=",
            "x-goog-signature=",
            "code=",
        ]
        .iter()
        .find_map(|name| self.word(name, at + 1)) else {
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

    /// What a password is kept as: $2b$10$, $6$, $argon2id$.
    fn hash(&mut self, at: usize) {
        const HEADS: &[&str] = &[
            "$2a$", "$2b$", "$2y$", "$1$", "$5$", "$6$", "$y$", "$apr1$", "$argon2", "$pbkdf2",
            "$scrypt$",
        ];
        let Some(head) = HEADS.iter().find(|head| self.has(head, at)) else {
            return;
        };
        let start = at + head.len();
        let end = self.run_of(start, 16, 400, |byte| {
            is_base64(byte) || matches!(byte, b'$' | b'.' | b',' | b'-')
        });
        self.found.extend(end.map(|end| (start, end)));
    }

    /// The private parts of a key written as JSON.
    fn jwk(&mut self, at: usize) {
        let short = self.has("\"d\"", at) || self.has("\"k\"", at);
        if !short
            && !["\"dp\"", "\"dq\"", "\"qi\""]
                .iter()
                .any(|name| self.has(name, at))
        {
            return;
        }
        let mut next = at + if short { 3 } else { 4 };
        while next < self.count && next - at < 12 && matches!(self.bytes[next], b' ' | b':' | b'"')
        {
            next += 1;
        }
        let end = self.run_of(next, 24, 2000, dashed);
        if let Some(end) = end.filter(|end| self.is_wild(next, *end)) {
            self.found.push((next, end));
        }
    }

    fn hook(&mut self, at: usize) {
        let range = self
            .word("hooks.slack.com/services/", at)
            .or_else(|| self.word("hooks.zapier.com/hooks/catch/", at))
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
    fn name(&self, at: usize, starts: bool) -> Option<(usize, Kind)> {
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
                .or_else(|| self.other(at, is_part))
                .or_else(|| self.environment(at, starts))
        };
        match self.bytes[at] | 0x20 {
            _ if self.bytes[at] >= 0x80 => self.other(at, is_part),
            b'd' => first(&[], &["deploy", "decryption"], &[]),
            b'r' => first(&[], &["root", "recovery"], RECOVERY),
            b'v' => first(&[], &["vault"], &[]),
            b'p' => first(PASSWORDS, &["private", "pre-shared"], PASSWORDS_SHORT),
            b's' => first(
                &[("secret", Secret)],
                &[
                    "secret", "signing", "session", "shared", "storage", "service",
                ],
                SESSIONS_SHORT,
            ),
            b'a' => first(
                &[],
                &["api", "access", "auth", "account", "admin"],
                &[("auth", Weak)],
            ),
            b'e' => first(&[], &["encryption"], &[]),
            b'm' => first(&[("mnemonic", Password)], &["master"], &[]),
            b'l' => first(&[], &["license"], &[]),
            b't' => first(&[("token", Secret)], &[], &[]),
            b'c' => first(
                &[("credential", Secret)],
                &[],
                &[("creds", Secret), ("cookie", Weak)],
            ),
            b'j' => first(&[], &[], &[("jwt", Secret), ("jsessionid", Weak)]),
            b'o' => first(&[], &[], &[("otp", Weak)]),
            b'h' => first(&[], &["hmac"], &[]),
            b'a'..=b'z' => first(&[], &[], &[]),
            _ => None,
        }
    }

    /// A variable of the environment that is a key by its name: STRIPE_KEY, GITLAB_PAT.
    fn environment(&self, at: usize, starts: bool) -> Option<(usize, Kind)> {
        if !starts || !self.bytes[at].is_ascii_uppercase() {
            return None;
        }
        let end = self.skip(at, 64, |byte| is_upper_or_digit(byte) || byte == b'_');
        if end - at < 6 || !matches!(self.at(end), b'=' | b':' | b'"' | b' ') {
            return None;
        }
        ["_KEY", "_PAT", "_AUTH", "_CRED", "_DSN", "_APIKEY"]
            .iter()
            .any(|text| self.has_before(text, end))
            .then_some((end, Kind::Weak))
    }

    fn other(&self, at: usize, is_part: bool) -> Option<(usize, Kind)> {
        let list = &OTHERS[usize::from(self.bytes[at].to_ascii_lowercase())];
        list.iter().find_map(|item| {
            if item.is_whole && !is_part {
                return None;
            }
            let end = at + item.name.len();
            let here = self.bytes.get(at..end)?;
            let is_it = here.iter().zip(&item.name).all(|(found, wanted)| {
                found == wanted
                    || wanted.is_ascii_lowercase() && found.to_ascii_lowercase() == *wanted
            });
            (is_it && !(item.is_whole && is_alnum(self.at(end)))).then_some((end, item.kind))
        })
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
            return self.take(next + 2, kind, Link::Sign, from);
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
                self.take(behind, kind, Link::Tag, from);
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
                        return self.take(behind + 1, kind, Link::Sign, from);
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
            "==>", "-->", ":=", "=>", "->", "<-", "<=", "==", "::", "?=", "+=", "~=", "?:", "%3D",
            "%3A", "=", ":", "|", ">>", ">", "~",
        ] {
            if !self.has(text, next) {
                continue;
            }
            let is_arrow = matches!(self.bytes[next], b'-' | b'<');
            let is_faint = matches!(self.bytes[next], b'|' | b'>' | b'~');
            next += text.len();
            // A path of code, or what a function gives back.
            if kind == Kind::Weak && (is_arrow || text == "::") {
                return;
            }
            let after = next;
            if is_faint {
                next = self.skip(next, usize::MAX, blank);
                return self.take(next, kind, Link::Word, from);
            }
            if let Some(behind) = self.word("is", self.spaced(next)) {
                if is_space(self.at(behind)) {
                    next = behind;
                }
            }
            let tight = signed == gap && next == after && !is_space(self.at(next));
            let link = if tight { Link::Tight } else { Link::Sign };
            return self.take(next, kind, link, from);
        }
        if next <= gap {
            return;
        }
        for text in [
            "is set to",
            "was set to",
            "set to",
            "changed to",
            "will be",
            "equals",
            "is",
            "was",
        ] {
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
            return self.take(next, kind, Link::Word, from);
        }
        if self.at(next) == b'-' && self.at(next + 1) == b' ' {
            return self.take(next + 2, kind, Link::Word, from);
        }
        // In a bracket right behind it.
        if matches!(self.at(next), b'(' | b'[') && self.digit_at(next) < self.value_end(next) {
            return self.take(next, kind, Link::Word, from);
        }
        if self.bytes[gap] == b'\t' || self.is_command(start, next) {
            self.take(next, kind, Link::Space, from);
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
        if [
            "config set ",
            "configure set ",
            "secret set ",
            "secrets set ",
            "setenv ",
            "requirepass ",
            "setx ",
            "set -x ",
            "set -gx ",
            "set -ux ",
        ]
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
            && !self.is_ordinary(next, end, from)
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
    /// `name` is behind the name of it.
    fn take(&mut self, from: usize, kind: Kind, link: Link, name: usize) {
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
            return self.take_quoted(next, quote, is_escaped, kind, link, name);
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
        if self.accepts(next, end, kind, link, false, name) {
            self.found.push((next, end));
        }
    }

    #[allow(clippy::too_many_arguments)]
    fn take_quoted(
        &mut self,
        next: usize,
        quote: u8,
        is_escaped: bool,
        kind: Kind,
        link: Link,
        name: usize,
    ) {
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
        if end > begin && self.accepts(begin, end, kind, link, is_plain, name) {
            self.found.push((begin, end));
        }
    }

    fn blanks(&self, from: usize) -> usize {
        self.skip(from, 24, is_space)
    }

    #[allow(clippy::too_many_arguments)]
    fn accepts(
        &mut self,
        from: usize,
        end: usize,
        kind: Kind,
        link: Link,
        is_quoted: bool,
        name: usize,
    ) -> bool {
        if end <= from || self.is_reference(from, end) || self.is_ordinary(from, end, name) {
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

    /// A count, a time, a path, a piece of code, or what stands for a secret to come.
    /// `name` is behind the name of it.
    fn is_ordinary(&mut self, from: usize, end: usize, name: usize) -> bool {
        // More than one of them are counted.
        let is_many = name >= 6 && self.word("tokens", name - 6).is_some();
        if is_many && (self.is_number(from, end) || self.is_name(from, end)) {
            return true;
        }
        // The rest of a path of code, `::NAME`, and what something is compared with.
        if self.bytes[from] == b':' && self.is_name(from + 1, end) {
            return true;
        }
        let is_sign = self.bytes[from] == b'=';
        if (is_sign || self.has_before("== ", from))
            && self.is_name(from + usize::from(is_sign), end)
        {
            return true;
        }
        self.is_time(from, end)
            || self.is_path(from, end)
            || self.is_type(from, end)
            || self.is_blank(from, end)
    }

    /// Letters and _ alone, as a name in code.
    fn is_name(&self, from: usize, end: usize) -> bool {
        let mut next = from;
        while next < end
            && next - from < 64
            && (is_letter(self.bytes[next]) || matches!(self.bytes[next], b'_' | b'.'))
        {
            next += 1;
        }
        next + 1 >= end && (next == end || b".:)]}?!".contains(&self.bytes[next]))
    }

    fn is_time(&self, from: usize, end: usize) -> bool {
        if !(4..=32).contains(&(end - from)) || !is_digit(self.bytes[from]) {
            return false;
        }
        let (mut marks, mut run) = (0, 0);
        for byte in &self.bytes[from..end] {
            match byte {
                b'0'..=b'9' => run += 1,
                b':' | b'-' | b'.' | b'+' | b'T' | b'Z' | b'/' => {
                    marks += usize::from(matches!(byte, b':' | b'-'));
                    if run > 4 {
                        return false;
                    }
                    run = 0;
                }
                _ => return false,
            }
        }
        marks > 0 && run <= 6
    }

    fn is_path(&self, from: usize, end: usize) -> bool {
        let bytes = self.bytes;
        let mut last = end;
        while last > from && matches!(bytes[last - 1], b'.' | b':') {
            last -= 1;
        }
        if last <= from || last - from > 400 || self.has("//", from) {
            return false;
        }
        let mut start = from;
        // $HOME/x, ${DIR}/x, C:\\x, a file at an address without a name or a question.
        if matches!(bytes[from], b'$' | b'%') {
            while start < last && !matches!(bytes[start], b'/' | b'\\') {
                start += 1;
            }
            let is_name = bytes[from..start]
                .iter()
                .all(|byte| is_word(*byte) || b"${}%".contains(byte));
            if start >= last || !is_name {
                return false;
            }
        }
        if last - from > 3 && self.at(from + 1) == b':' && self.at(from + 2) == b'\\'
            || self.has("\\\\", from)
        {
            start = from + 2;
        }
        let mut is_rooted = start > from
            || bytes[from] == b'/'
            || ["~/", "./", "../"].iter().any(|root| self.has(root, from));
        let mut is_address = false;
        let mark = (from..last.min(from + 16)).find(|place| self.has("://", *place));
        if let Some(mark) = mark {
            let is_scheme = bytes[from..mark]
                .iter()
                .all(|byte| is_alnum(*byte) || *byte == b'+');
            if mark > from + 1 && is_letter(bytes[from]) && is_scheme {
                is_address = true;
                is_rooted = true;
                start = mark + 3;
            }
        }
        let (mut dot, mut slashes, mut part) = (None, 0, start);
        let (mut has_upper, mut has_wild, mut is_empty) = (false, false, false);
        for next in start..=last {
            if next == last || matches!(bytes[next], b'/' | b'\\') {
                has_wild = has_wild || next - part >= 12 && self.is_wild(part, next);
                is_empty = is_empty || next == part;
                part = next + 1;
                if next == last {
                    break;
                }
                slashes += 1;
                dot = None;
                continue;
            }
            let byte = bytes[next];
            if byte == b'.' {
                dot = Some(next);
            }
            has_upper = has_upper || byte.is_ascii_uppercase();
            // Nothing else is in the names of files people make.
            if !(is_word(byte) || b".-~:".contains(&byte) || byte == b'%' && is_address) {
                return false;
            }
        }
        let more: &[&str] = if slashes > 0 { IN_FOLDERS } else { &[] };
        let is_file = dot.is_some_and(|dot| {
            dot > from
                && ENDINGS.iter().chain(more).any(|ending| {
                    let behind = self.word(ending, dot + 1);
                    behind == Some(last) || behind.is_some_and(|place| self.at(place) == b':')
                })
        });
        if ["id_rsa", "id_ed25519", "id_ecdsa"]
            .iter()
            .any(|name| self.word(name, from) == Some(last))
        {
            return true;
        }
        if is_address {
            return !has_wild;
        }
        if is_rooted {
            return slashes > 0 && !has_wild && (is_file || slashes > 1 || last - from < 24)
                || is_file && slashes > 0;
        }
        // Folders by plain words: kv/data/app1. One slash alone may be in a password.
        let first = bytes[from..last].split(|byte| *byte == b'/').next();
        let is_plain =
            first.is_some_and(|first| first.len() > 1 && first.iter().all(|byte| is_letter(*byte)));
        is_file && (slashes > 0 || !has_wild)
            || slashes > 1
                && !has_upper
                && !has_wild
                && !is_empty
                && bytes[last - 1] != b'/'
                && is_plain
    }

    /// `&name`, `a::b`, `Vec<u8>`, `a::b(`.
    fn is_type(&mut self, from: usize, end: usize) -> bool {
        let mut next = from;
        while next < end && b"&*'".contains(&self.bytes[next]) {
            next += 1;
        }
        let is_taken = next > from && self.bytes[from] == b'&';
        if next >= end || !(is_letter(self.bytes[next]) || self.bytes[next] == b'_') {
            return false;
        }
        let start = next;
        let mut paths = 0;
        while next < end && next - start < 160 {
            if is_word(self.bytes[next]) || self.bytes[next] == b'.' {
                next += 1;
            } else if self.has("::", next) {
                next += 2;
                paths += 1;
            } else {
                break;
            }
        }
        let is_code = is_taken || paths > 0;
        if next >= end {
            return is_code;
        }
        // A macro.
        if self.bytes[next] == b'!' && matches!(self.at(next + 1), b'(' | b'[' | b'{') {
            return true;
        }
        match self.bytes[next] {
            b'(' => {
                (is_code || self.any(start, next, |byte| byte == b'.'))
                    && self.close_at(next) < self.line_end(next)
                    || paths > 0
            }
            b'<' => {
                let stop = end.min(next + 80);
                let is_types = self.is_types(next, stop);
                (is_code || self.bytes[start].is_ascii_uppercase())
                    && self.any(next, stop, |byte| byte == b'>')
                    && is_types
                    || paths > 0 && is_types
            }
            b'[' | b')' | b'}' | b']' | b'?' | b':' | b'|' => is_code,
            byte => paths > 0 && byte == b'.',
        }
    }

    /// Types in types and nothing else: no signs, no letters and digits as a secret has them.
    fn is_types(&self, from: usize, end: usize) -> bool {
        self.bytes[from..end]
            .iter()
            .all(|byte| is_word(*byte) || b"<>:,&'[]() ?*.;{}".contains(byte))
            && !self.is_wild(from, end)
    }

    /// What says that a secret is to be put there.
    fn is_blank(&self, from: usize, end: usize) -> bool {
        let bytes = &self.bytes[from..end];
        if self.word("your_", from).is_some()
            || self.word("your-", from).is_some()
            || self.word("example", from) == Some(end)
        {
            return bytes
                .iter()
                .all(|byte| is_letter(*byte) || b"_-.)]}".contains(byte));
        }
        // One letter again and again.
        bytes.len() <= 200
            && matches!(bytes[0], b'x' | b'X' | b'*' | b'.' | b'#')
            && bytes.iter().all(|byte| *byte == bytes[0] || *byte == b'-')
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
            b'(' => self.close_at(next) < self.line_end(next) || next + 1 == end,
            // A place in a list.
            b'[' if self.bytes[end - 1] == b']' => true,
            b'<' => {
                let mut close = next;
                while close < end && close - next < 64 && self.bytes[close] != b'>' {
                    close += 1;
                }
                close < end && self.bytes[close] == b'>' && self.is_types(next, close)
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
