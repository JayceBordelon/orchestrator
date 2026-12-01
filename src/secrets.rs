//! Text without the secrets in it, by the rules of the app's Settings
//! (`Secrets.swift`). What is masked here is not put back.

use std::sync::LazyLock;

use regex::Regex;

/// Each hides its first group, or all of it.
static SHAPES: LazyLock<Vec<Regex>> = LazyLock::new(|| {
    [
        // Whole keys.
        r"-----BEGIN [A-Z ]*PRIVATE KEY-----(?s:.*?)(?:-----END [A-Z ]*PRIVATE KEY-----|\z)",
        // Known shapes.
        r"(?-u:\b)(?:sk-[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|glpat-[A-Za-z0-9_-]{16,}|xox[abeoprs]-[A-Za-z0-9-]{10,}|A[KS]IA[A-Z0-9]{16}|AIza[A-Za-z0-9_-]{30,}|npm_[A-Za-z0-9]{30,}|hf_[A-Za-z0-9]{20,}|vc[a-z]_[A-Za-z0-9]{20,}|[sr]k_(?:live|test)_[A-Za-z0-9]{16,}|ya29\.[A-Za-z0-9_-]{20,})",
        r"(?-u:\b)eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}(?:\.[A-Za-z0-9_-]*)?",
        // The name and password in an address.
        r"://([^\s/:@]+:[^\s/@]+)@",
        // After a word that says so.
        r"(?i)(?-u:\b)bearer ([A-Za-z0-9._~+/=-]{8,})",
        r"(?i)(?-u:\b)basic ([A-Za-z0-9+/=]{12,})",
    ]
    .iter()
    .filter_map(|shape| Regex::new(shape).ok())
    .collect()
});

/// A name that says secret, up to its value.
static NAMED: LazyLock<Option<Regex>> = LazyLock::new(|| {
    Regex::new(
        r#"(?i)(?:password|passwd|passphrase|private[_-]?key|secret|api[_-]?key|access[ _-]?key|token|credential)s?["'`*]{0,3}\s{0,4}(?:=|:|\bis\b)\s{0,4}["'`*]{0,3}"#,
    )
    .ok()
});

pub(crate) fn masked(text: &str) -> String {
    let mut found: Vec<(usize, usize)> = SHAPES
        .iter()
        .flat_map(|shape| shape.captures_iter(text))
        .filter_map(|found| found.get(1).or_else(|| found.get(0)))
        .map(|found| (found.start(), found.end()))
        .collect();
    if let Some(named) = NAMED.as_ref() {
        // A value can be a name too, as in `token: secret=x1`, so it is not eaten.
        let mut end = 0;
        for name in named.find_iter(text) {
            let start = name.end();
            if start >= end {
                end = text[start..]
                    .find(|ch: char| ch.is_whitespace() || "\"'`,;*".contains(ch))
                    .map_or(text.len(), |length| start + length);
            }
            let value = &text[start..end];
            if value.chars().take(6).count() == 6 && is_value(value) {
                found.push((start, end));
            }
        }
    }
    found.sort_unstable();
    let mut out = String::new();
    let (mut at, mut count) = (0, 0);
    for (start, end) in found {
        if end <= at {
            continue;
        }
        if start >= at {
            out.push_str(&text[at..start]);
            count += 1;
            out.push_str(&format!("⟦secret {count}⟧"));
        }
        at = end;
    }
    out.push_str(&text[at..]);
    out
}

/// Prose like "token: the one in 1Password" names no secret. A value has a digit or
/// a sign among its letters.
fn is_value(text: &str) -> bool {
    let sign = text
        .chars()
        .any(|ch| ch.is_numeric() || "!@#$%^&+=_~".contains(ch));
    sign && !text.starts_with(['$', '<', '⟦']) && !text.contains('(')
}

#[cfg(test)]
mod tests {
    use super::masked;

    #[test]
    fn what_the_app_hides_is_hidden() {
        for (text, secret) in [
            ("key sk-abcdefghijklmnop1234", "sk-abcdefghijklmnop1234"),
            ("ghp_abcdefghijklmnopqrst", "ghp_abcdefghijklmnopqrst"),
            ("xoxb-1234567890-ab", "xoxb-1234567890-ab"),
            ("AKIAABCDEFGHIJKLMNOP", "AKIAABCDEFGHIJKLMNOP"),
            ("(hf_abcdefghijklmnopqrst)", "hf_abcdefghijklmnopqrst"),
            ("eyJabcdefghijk.abcdefghijkl.xyz", "eyJabcdefghijk"),
            ("https://me:pa55@host/x", "me:pa55"),
            ("Authorization: Bearer abcdef123456", "abcdef123456"),
            ("basic QWxhZGRpbjpvcGVu", "QWxhZGRpbjpvcGVu"),
            ("password: hunter2x", "hunter2x"),
            ("\"api_key\" = 'abc123xyz'", "abc123xyz"),
            ("the token is abc123xyz", "abc123xyz"),
            ("token: secret=abc123", "abc123"),
            ("-----BEGIN RSA PRIVATE KEY-----\nMIIabc\nno end", "MIIabc"),
            ("日本 password=x1!aaaa 🚀", "x1!aaaa"),
        ] {
            let shown = masked(text);
            assert!(
                !shown.contains(secret) && shown.contains("⟦secret "),
                "{shown}"
            );
        }
    }

    #[test]
    fn prose_is_not_hidden() {
        for plain in [
            "Token: the one in 1Password",
            "The secret is out",
            "token=$TOKEN",
            "commit 4011c663",
            "skip-ahead-and-go-on-from-here",
            "a.b-c_d",
            "passwords are hard",
            "https://host:8080/x@y",
            "1. Yes\n2. No",
            "",
        ] {
            assert_eq!(masked(plain), plain);
        }
    }

    #[test]
    fn no_text_is_slow_and_none_panics() {
        for part in [
            "token:",
            "token=",
            "-----BEGIN ",
            "eyJa.",
            "://a:",
            "é",
            "⟦secret ",
            "secret is ",
        ] {
            let text = part.repeat(16 * 1024 / part.len());
            let began = std::time::Instant::now();
            masked(&text);
            assert!(
                began.elapsed() < std::time::Duration::from_secs(5),
                "{part}"
            );
        }
    }
}
