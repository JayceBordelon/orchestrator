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

/// One list for the app and for the runtime.
#[test]
fn the_list_of_both_masks() {
    let path = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/tests/fixtures/mask-cases.jsonl"
    );
    let list = std::fs::read_to_string(path).expect("the list of cases");
    let (mut lines, mut hidden, mut as_is) = (0, 0, 0);
    let mut wrong = Vec::new();
    for line in list.lines() {
        // A field this does not know is none of its business.
        let case: serde_json::Value = serde_json::from_str(line).expect("a case");
        let text = case["text"].as_str().expect("the text");
        let shown = masked(text);
        lines += 1;
        match case["want"].as_str() {
            Some("shown") => {
                as_is += 1;
                if shown != text {
                    wrong.push(format!("hides {text:?} -> {shown:?}"));
                }
            }
            Some("hidden") => {
                hidden += 1;
                let secret: Vec<char> = case["secret"]
                    .as_str()
                    .expect("the secret")
                    .chars()
                    .collect();
                let rest = without_marks(&shown);
                let left = secret
                    .windows(secret.len().min(6))
                    .any(|part| rest.contains(&part.iter().collect::<String>()));
                if left {
                    wrong.push(format!("shows {}: {text:?} -> {shown:?}", case["kind"]));
                }
            }
            want => assert_eq!(want, Some("either"), "{line}"),
        }
    }
    assert!(
        lines >= 400,
        "a list that was not found must not pass: {lines}"
    );
    assert!(hidden > 250 && as_is > 80, "{hidden} hidden, {as_is} shown");
    assert!(
        wrong.is_empty(),
        "{} of {lines}\n{}",
        wrong.len(),
        wrong.join("\n")
    );
}

/// The mark has a word of its own, and a text may bring one that is not ours.
fn without_marks(shown: &str) -> String {
    let mut out = shown.to_string();
    for count in 1..=shown.matches("⟦secret ").count() {
        out = out.replacen(&format!("⟦secret {count}⟧"), "", 1);
    }
    out
}

#[test]
fn no_text_is_slow_and_none_panics() {
    // An eighth of one is enough to see what grows faster than its length.
    const MEGABYTE: usize = 1 << 20;
    const SIZE: usize = if cfg!(debug_assertions) {
        MEGABYTE / 8
    } else {
        MEGABYTE
    };
    let parts = [
        "token",
        "password: ",
        "sk-",
        "a",
        "eyJ",
        "://",
        "Bearer ",
        "a.b-c_",
        "eyJ-",
        "eyJ-eyJ_",
        "eyJaaaaaaaaaaaa.",
        "token=",
        "token:",
        "token:a",
        "secret is ",
        "-----BEGIN ",
        "-----BEGIN PRIVATE KEY-----",
        "-----BEGIN A",
        "-----END ",
        "⟦secret ",
        "⟦secret",
        "password\"",
        "://a:",
        "://a:b",
        "a:b@",
        "x://y:z@",
        "é",
        "🚀",
        "\u{2003}",
        "api_",
        "credentials",
        "token:[",
        "token:(",
        "token:{\"value",
        "password=\\\"",
        "password=\"",
        "password='",
        "<password>",
        "<password><b>",
        "password(",
        "password (a",
        "token: <",
        "token=$",
        "token: a<",
        "token: a(",
        "--token ",
        "set -x token ",
        "login token ",
        "login ",
        "curl -u ",
        "curl -u a:",
        "authorization: ",
        "authorization: a ",
        "bearer ",
        "bearer:",
        "-----END ",
        "-----END PRIVATE KEY-----",
        "aaaaaaaaaaaaaaaaaaaaaaaa\n-----END PRIVATE KEY-----",
        "Private-Lines: 1\n",
        "://a@",
        "://@@@@@@",
        "://a:b/",
        "://a:b/@",
        ":\\/\\/a:b@",
        "?key=",
        "&sig=a",
        "hooks.slack.com/services/",
        "glpat-",
        "xapp-",
        "pypi-",
        "SG.",
        "hvs.",
        "sk-",
        "eyJ..",
        "\u{1b}[",
        "\u{1b}[31m",
        "\u{200B}token:",
        "password:\n",
        "password: |\n",
        "password \"value",
        "password\",\"value\":\"",
        "пароль: ",
        "token: \"a",
        "token is ",
        "token:is now ",
        "password;",
        "password=a;",
        "|password|",
        "token   ",
        "Some(\"",
        "password=Some(",
        "a.b.c(",
        "token: a.b.c(",
        "ghp_abcdefghijklmnopqrst ",
        "token: x1!aaaa ",
        "(",
        "token=aaaaa",
        "ſ",
        "- ",
        "eyJ.",
    ];
    let mut all: Vec<String> = parts
        .iter()
        .map(|part| part.repeat(SIZE / part.len()))
        .collect();
    all.push(
        (1..=1400)
            .map(|count| format!("⟦secret{} ", "*".repeat(count)))
            .collect(),
    );
    all.push(format!("token={}", "a".repeat(SIZE)));
    all.push("token:".repeat(SIZE / 12) + &" ".repeat(SIZE / 2));
    // A build that is not optimized is far slower, as in the app's test.
    let limit = if cfg!(debug_assertions) { 15.0 } else { 0.2 };
    let mut slowest = (0.0, String::new());
    for text in all {
        let began = used();
        masked(&text);
        let took = (used() - began) / (text.len() as f64 / MEGABYTE as f64);
        let start: String = text.chars().take(24).collect();
        assert!(took < limit, "{took} s a megabyte: {start:?}");
        if took > slowest.0 {
            slowest = (took, start);
        }
    }
    println!("slowest {} s a megabyte, {:?}", slowest.0, slowest.1);
}

/// What this thread has used, so that others on the machine do not count.
#[cfg(unix)]
fn used() -> f64 {
    let mut time = libc::timespec {
        tv_sec: 0,
        tv_nsec: 0,
    };
    // SAFETY: the clock is of this thread and the place is ours.
    assert_eq!(
        unsafe { libc::clock_gettime(libc::CLOCK_THREAD_CPUTIME_ID, &mut time) },
        0
    );
    time.tv_sec as f64 + time.tv_nsec as f64 / 1e9
}

#[cfg(not(unix))]
fn used() -> f64 {
    static START: std::sync::OnceLock<std::time::Instant> = std::sync::OnceLock::new();
    START
        .get_or_init(std::time::Instant::now)
        .elapsed()
        .as_secs_f64()
}
