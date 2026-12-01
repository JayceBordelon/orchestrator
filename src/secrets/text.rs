//! Text as it is read when secrets are looked for: without what a terminal colors or a
//! screen does not show, in plain letters, marks and spaces. Knows where it was.

use std::collections::HashMap;
use std::sync::LazyLock;

pub(super) struct SecretText {
    pub(super) bytes: Vec<u8>,
    /// Where each byte was, nothing where nothing changed.
    places: Option<Vec<usize>>,
}

impl SecretText {
    pub(super) fn new(raw: &[u8]) -> Self {
        if !raw.iter().any(|byte| *byte >= 0x80 || *byte == 0x1b) {
            return Self {
                bytes: raw.to_vec(),
                places: None,
            };
        }
        let mut bytes = Vec::with_capacity(raw.len());
        let mut places = Vec::with_capacity(raw.len() + 1);
        let mut index = 0;
        while index < raw.len() {
            let byte = raw[index];
            if byte < 0x80 {
                if byte == 0x1b {
                    if let Some(end) = color(raw, index) {
                        index = end;
                        continue;
                    }
                }
                bytes.push(byte);
                places.push(index);
                index += 1;
                continue;
            }
            let wide = match byte {
                0xf0.. => 4,
                0xe0.. => 3,
                _ => 2,
            }
            .min(raw.len() - index);
            let bits = match wide {
                2 => 0x1f,
                3 => 0x0f,
                _ => 0x07,
            };
            let mut value = u32::from(byte & bits);
            for next in raw.iter().skip(index + 1).take(wide.max(2) - 1) {
                value = value << 6 | u32::from(next & 0x3f);
            }
            match plain(value) {
                Plain::Same => {
                    for next in index..index + wide {
                        bytes.push(raw[next]);
                        places.push(next);
                    }
                }
                Plain::One(letter) => {
                    bytes.push(letter);
                    places.push(index);
                }
                Plain::Gone => {}
            }
            index += wide;
        }
        places.push(raw.len());
        Self {
            bytes,
            places: Some(places),
        }
    }

    /// What was there in the text itself. What goes with the last letter goes too.
    pub(super) fn place(&self, (start, end): (usize, usize)) -> (usize, usize) {
        match &self.places {
            Some(places) => (places[start], places[end]),
            None => (start, end),
        }
    }
}

/// Behind the color a terminal was told here.
fn color(raw: &[u8], at: usize) -> Option<usize> {
    if raw.get(at + 1) != Some(&0x5b) {
        return None;
    }
    let mut end = at + 2;
    while end < raw.len() && end - at < 40 && (0x20..=0x3f).contains(&raw[end]) {
        end += 1;
    }
    raw.get(end)
        .is_some_and(|byte| (0x40..=0x7e).contains(byte))
        .then_some(end + 1)
}

enum Plain {
    Same,
    One(u8),
    Gone,
}

static TWINS: LazyLock<HashMap<u32, u8>> = LazyLock::new(|| {
    let mut found = HashMap::from([(0x17f, b's'), (0x212a, b'k')]);
    let letters = "аеорсухіѕјԁАЕОРСХКМТВНІ".chars();
    for (from, to) in letters.zip("aeopcyxisjdAEOPCXKMTBHI".bytes()) {
        found.insert(u32::from(from), to);
    }
    for (marks, to) in [
        ("“”„«»「」", 0x22),
        ("‘’‚", 0x27),
        ("–—−", 0x2d),
        ("│┃┆┊║", 0x7c),
        ("→⇒⟶⟹←⇐≔≡➜➔", 0x3d),
        ("∶﹕꞉ː︰", 0x3a),
        ("•·‣", 0x2d),
    ] {
        for mark in marks.chars() {
            found.insert(u32::from(mark), to);
        }
    }
    found
});

static DIGIT: LazyLock<Option<regex::Regex>> =
    LazyLock::new(|| regex::Regex::new(r"^\p{Nd}$").ok());

fn plain(value: u32) -> Plain {
    match value {
        0xad | 0x300..=0x36f | 0x200b..=0x200f | 0x2060..=0x2064 | 0xfe00..=0xfe0f | 0xfeff => {
            return Plain::Gone
        }
        0x85 | 0x2028 | 0x2029 => return Plain::One(0x0a),
        0xa0 | 0x1680 | 0x2000..=0x200a | 0x202f | 0x205f | 0x3000 => return Plain::One(0x20),
        0xff01..=0xff5e => return Plain::One((value - 0xfee0) as u8),
        _ => {}
    }
    if let Some(twin) = TWINS.get(&value) {
        return Plain::One(*twin);
    }
    // A digit of another script.
    // Those of Unicode 17 the app knows, and the tables here do not yet.
    let digit = (0x11de0..=0x11de9).contains(&value)
        || value >= 0x660
            && char::from_u32(value).is_some_and(|ch| {
                ch.is_numeric()
                    && DIGIT
                        .as_ref()
                        .is_some_and(|digit| digit.is_match(ch.encode_utf8(&mut [0; 4])))
            });
    if digit {
        Plain::One(0x30)
    } else {
        Plain::Same
    }
}
