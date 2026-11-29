use unicode_segmentation::UnicodeSegmentation;
use unicode_width::{UnicodeWidthChar, UnicodeWidthStr};

pub(crate) fn display_width(text: &str) -> usize {
    UnicodeWidthStr::width(text)
}

/// Makes text from another program safe to draw into one row of cells:
/// tabs become spaces up to the next 4 column stop, and line breaks and other
/// control characters are dropped, since a terminal would act on them and
/// move the cursor out of the cell grid. So are the invisible ones that
/// reorder or break a row.
pub(crate) fn sanitize_line(text: &str) -> String {
    let mut output = String::with_capacity(text.len());
    let mut width = 0usize;
    for ch in text.chars() {
        if ch == '\t' {
            let pad = 4 - width % 4;
            output.extend(std::iter::repeat_n(' ', pad));
            width += pad;
        } else if !is_unprintable(ch) {
            output.push(ch);
            width += UnicodeWidthChar::width(ch).unwrap_or(0);
        }
    }
    output
}

/// Control characters, line separators, bidi marks and overrides, and the
/// zero width characters that join nothing. Joiners and variation selectors
/// are part of the character they follow, so they stay.
pub(crate) fn is_unprintable(ch: char) -> bool {
    ch.is_control()
        || matches!(
            ch,
            '\u{ad}'
                | '\u{61c}'
                | '\u{200b}'
                | '\u{200e}'
                | '\u{200f}'
                | '\u{2028}'..='\u{202e}'
                | '\u{2060}'..='\u{2069}'
                | '\u{feff}'
        )
}

/// Columns the text takes when it is drawn one grapheme at a time, as the
/// cell grid does.
pub(crate) fn drawn_width(text: &str) -> usize {
    text.graphemes(true).map(UnicodeWidthStr::width).sum()
}

pub(crate) fn truncate_end(text: &str, max_width: usize) -> String {
    if drawn_width(text) <= max_width {
        return text.to_string();
    }
    if max_width == 0 {
        return String::new();
    }
    if max_width == 1 {
        return "…".to_string();
    }

    let (prefix, _) = split_at_width(text, max_width.saturating_sub(1));
    format!("{prefix}…")
}

/// The graphemes that fit in `max_width` columns, and the rest.
pub(crate) fn split_at_width(text: &str, max_width: usize) -> (&str, &str) {
    let mut width = 0usize;
    for (at, grapheme) in text.grapheme_indices(true) {
        width += UnicodeWidthStr::width(grapheme);
        if width > max_width {
            return text.split_at(at);
        }
    }
    (text, "")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn truncate_end_uses_display_width() {
        let text = truncate_end("提交 build 的反馈", 16);

        assert_eq!(text, "提交 build 的反…");
        assert!(display_width(&text) <= 16);
    }
}
