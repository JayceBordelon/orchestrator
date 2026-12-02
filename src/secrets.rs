//! Text without the secrets in it, by the same rules as the app's Settings. The scan is
//! `SecretScan.swift` and `SecretText.swift` of the app, kept alike by one list of cases
//! that both tests read (`tests/fixtures/mask-cases.jsonl`). What is masked here is not
//! put back. Hiding is a help and no guarantee.

mod scan;
mod text;

pub(crate) fn masked(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut at = 0;
    for (count, (start, end)) in scan::found(text.as_bytes()).into_iter().enumerate() {
        let start = whole(text, start, at);
        let end = whole(text, end, start);
        out.push_str(&text[at..start]);
        out.push_str(&format!("⟦secret {}⟧", count + 1));
        at = end;
    }
    out.push_str(&text[at..]);
    out
}

/// No part of a character is left, and nothing is shown twice.
fn whole(text: &str, place: usize, least: usize) -> usize {
    let mut place = place.clamp(least, text.len());
    while !text.is_char_boundary(place) {
        place += 1;
    }
    place
}

#[cfg(test)]
mod tests;
