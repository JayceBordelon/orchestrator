//! One message of the person to Claude, as a stream-json user line.
//!
//! A paste that is nothing but an absolute path to a file is an attachment, as
//! in Claude Code: a picture goes as an image with a line that names its file,
//! another file as its path.

use base64::Engine;
use serde_json::{json, Value};

/// Claude takes pictures up to about this size.
const MOST_PICTURE_BYTES: u64 = 5 * 1024 * 1024;

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum Part {
    Pasted(String),
    Typed(String),
}

/// The parts of what was typed before Enter, in order.
#[derive(Debug, Default, Clone)]
pub(crate) struct Draft {
    pub(crate) parts: Vec<Part>,
}

impl Draft {
    pub(crate) fn is_empty(&self) -> bool {
        self.parts.iter().all(|part| match part {
            Part::Pasted(text) | Part::Typed(text) => text.is_empty(),
        })
    }

    pub(crate) fn type_text(&mut self, text: &str) {
        match self.parts.last_mut() {
            Some(Part::Typed(last)) => last.push_str(text),
            _ => self.parts.push(Part::Typed(text.to_string())),
        }
    }

    pub(crate) fn paste(&mut self, text: &str) {
        self.parts.push(Part::Pasted(text.to_string()));
    }

    pub(crate) fn backspace(&mut self) {
        while let Some(last) = self.parts.last_mut() {
            match last {
                Part::Typed(text) if !text.is_empty() => {
                    text.pop();
                    return;
                }
                // A paste goes whole.
                Part::Pasted(text) if !text.is_empty() => {
                    self.parts.pop();
                    return;
                }
                _ => {
                    self.parts.pop();
                }
            }
        }
    }

    /// What the person wrote without the files, and the files, as the app shows
    /// a message that waits.
    pub(crate) fn split(&self) -> (String, Vec<String>) {
        let mut text = String::new();
        let mut files = Vec::new();
        for part in &self.parts {
            match part {
                Part::Pasted(pasted) => match attachment(pasted) {
                    Some(path) => files.push(path.display().to_string()),
                    None => text.push_str(pasted),
                },
                Part::Typed(typed) => text.push_str(typed),
            }
        }
        (text.trim().to_string(), files)
    }

    /// What the prompt box shows.
    pub(crate) fn shown(&self) -> String {
        let mut pictures = 0;
        self.parts
            .iter()
            .map(|part| match part {
                Part::Pasted(text) if attachment(text).is_some() => {
                    pictures += 1;
                    format!("[File #{pictures}] ")
                }
                Part::Pasted(text) | Part::Typed(text) => text.clone(),
            })
            .collect()
    }
}

/// The file a paste names, when that is all it holds.
fn attachment(text: &str) -> Option<&std::path::Path> {
    let path = std::path::Path::new(text.trim());
    (!text.trim().is_empty() && !text.trim().contains('\n') && path.is_absolute() && path.is_file())
        .then_some(path)
}

fn picture_type(path: &std::path::Path) -> Option<&'static str> {
    let extension = path.extension()?.to_str()?.to_ascii_lowercase();
    Some(match extension.as_str() {
        "png" => "image/png",
        "jpg" | "jpeg" => "image/jpeg",
        "gif" => "image/gif",
        "webp" => "image/webp",
        _ => return None,
    })
}

/// The content blocks of the message. None when nothing is in it.
pub(crate) fn content(draft: &Draft) -> Option<Value> {
    let mut blocks = Vec::new();
    let mut text = String::new();
    let mut sources = Vec::new();
    let mut pictures = 0;
    for part in &draft.parts {
        match part {
            Part::Pasted(pasted) => match attachment(pasted) {
                Some(path) => match picture(path) {
                    Some(block) => {
                        pictures += 1;
                        blocks.push(block);
                        text.push_str(&format!("[Image #{pictures}] "));
                        sources.push(format!("[Image: source: {}]", path.display()));
                    }
                    None => {
                        text.push_str(&path.display().to_string());
                        text.push(' ');
                    }
                },
                None => text.push_str(pasted),
            },
            Part::Typed(typed) => text.push_str(typed),
        }
    }
    let text = text.trim().to_string();
    if text.is_empty() && blocks.is_empty() {
        return None;
    }
    if blocks.is_empty() {
        return Some(Value::String(text));
    }
    if !text.is_empty() {
        blocks.push(json!({"type": "text", "text": text}));
    }
    blocks.push(json!({"type": "text", "text": sources.join("\n")}));
    Some(Value::Array(blocks))
}

fn picture(path: &std::path::Path) -> Option<Value> {
    let media = picture_type(path)?;
    let size = std::fs::metadata(path).ok()?.len();
    if size == 0 || size > MOST_PICTURE_BYTES {
        return None;
    }
    let bytes = std::fs::read(path).ok()?;
    let data = base64::engine::general_purpose::STANDARD.encode(bytes);
    Some(json!({"type": "image", "source": {"type": "base64", "media_type": media, "data": data}}))
}

/// The line of one message. Its uuid is how Claude names it when it says what
/// became of it.
pub(crate) fn user_line(content: Value, uuid: &str) -> Value {
    json!({"type": "user", "uuid": uuid, "message": {"role": "user", "content": content}, "parent_tool_use_id": null})
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn plain_text_is_a_string() {
        let mut draft = Draft::default();
        draft.paste("hello there");
        assert_eq!(content(&draft), Some(Value::String("hello there".into())));
        assert_eq!(content(&Draft::default()), None);
    }

    #[test]
    fn a_picture_alone_in_a_paste_goes_as_an_image_with_its_file() {
        let dir = std::env::temp_dir().join(format!("stream-msg-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let png = dir.join("a.png");
        std::fs::write(&png, [0x89, b'P', b'N', b'G']).unwrap();
        let notes = dir.join("notes.txt");
        std::fs::write(&notes, "x").unwrap();
        let mut draft = Draft::default();
        draft.paste(png.to_str().unwrap());
        draft.paste(notes.to_str().unwrap());
        draft.paste("what is this?");
        let blocks = content(&draft).unwrap();
        let blocks = blocks.as_array().unwrap();
        assert_eq!(blocks[0]["type"], "image");
        assert_eq!(blocks[0]["source"]["media_type"], "image/png");
        let said = blocks[1]["text"].as_str().unwrap();
        assert!(said.starts_with("[Image #1] "), "{said}");
        assert!(said.contains("notes.txt what is this?"), "{said}");
        assert_eq!(
            blocks[2]["text"],
            format!("[Image: source: {}]", png.display())
        );
        assert_eq!(draft.shown().matches("[File #").count(), 2);
        let (text, files) = draft.split();
        assert_eq!(text, "what is this?");
        assert_eq!(files.len(), 2);
        draft.backspace();
        draft.backspace();
        assert_eq!(draft.parts.len(), 1);
        let _ = std::fs::remove_dir_all(dir);
    }
}
