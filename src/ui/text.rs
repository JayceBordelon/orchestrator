use unicode_segmentation::UnicodeSegmentation;
use unicode_width::UnicodeWidthStr;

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
