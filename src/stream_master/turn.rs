//! What the master does, from Claude's stream: working or idle, the reply that
//! grows, the steps, and a question that waits for the person.

use serde_json::{json, Value};

/// Claude Code's own turning words, one per turn.
const WORDS: &[&str] = &[
    "Gestating",
    "Pondering",
    "Brewing",
    "Cogitating",
    "Mulling",
    "Percolating",
    "Musing",
    "Simmering",
    "Noodling",
    "Ruminating",
    "Churning",
    "Conjuring",
    "Crafting",
    "Forging",
    "Hatching",
    "Incubating",
    "Marinating",
    "Spinning",
    "Tinkering",
    "Whirring",
];

/// One line of what was said and done, as the screen shows it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum Said {
    Person(String),
    Reply(String),
    Step(String),
    Note(String),
}

#[derive(Debug, Clone, PartialEq)]
pub(crate) struct Asking {
    pub(crate) request_id: String,
    pub(crate) input: Value,
    /// Which question of the call is shown.
    pub(crate) index: usize,
    pub(crate) cursor: usize,
    pub(crate) picked: Vec<usize>,
    /// "Type something." was chosen, and this is what was typed.
    pub(crate) typing: Option<String>,
    pub(crate) answers: serde_json::Map<String, Value>,
}

pub(crate) struct Question<'a> {
    pub(crate) header: &'a str,
    pub(crate) text: &'a str,
    pub(crate) options: Vec<(&'a str, &'a str)>,
    pub(crate) multi: bool,
}

impl Asking {
    pub(crate) fn question(&self) -> Option<Question<'_>> {
        let question = self.input["questions"].as_array()?.get(self.index)?;
        Some(Question {
            header: question["header"].as_str().unwrap_or(""),
            text: question["question"].as_str().unwrap_or(""),
            options: question["options"]
                .as_array()
                .map(|options| {
                    options
                        .iter()
                        .map(|option| {
                            (
                                option["label"].as_str().unwrap_or(""),
                                option["description"].as_str().unwrap_or(""),
                            )
                        })
                        .collect()
                })
                .unwrap_or_default(),
            multi: question["multiSelect"].as_bool().unwrap_or(false),
        })
    }
}

/// What a key of the person did to a question.
#[derive(Debug, PartialEq)]
pub(crate) enum Answered {
    Nothing,
    /// The control response to send, and the question is gone.
    Done(Value),
}

#[derive(Debug, Default)]
pub(crate) struct Turn {
    pub(crate) working: bool,
    pub(crate) word: &'static str,
    pub(crate) began_ms: u64,
    pub(crate) session_id: Option<String>,
    pub(crate) said: Vec<Said>,
    /// The text of the message that streams now.
    pub(crate) growing: String,
    pub(crate) asking: Option<Asking>,
    turns: usize,
}

const MOST_SAID: usize = 200;

impl Turn {
    pub(crate) fn person_said(&mut self, text: String, now_ms: u64) {
        self.push(Said::Person(text));
        self.start(now_ms);
    }

    /// A message that waited was taken in by the running turn.
    pub(crate) fn waited_went_in(&mut self, text: String) {
        self.push(Said::Person(text));
    }

    fn start(&mut self, now_ms: u64) {
        if !self.working {
            self.working = true;
            self.word = WORDS[self.turns % WORDS.len()];
            self.turns += 1;
            self.began_ms = now_ms;
        }
    }

    fn push(&mut self, said: Said) {
        self.said.push(said);
        if self.said.len() > MOST_SAID {
            self.said.drain(..self.said.len() - MOST_SAID);
        }
    }

    /// Takes one line of Claude's output. Returns a control response to send
    /// back, for a request this answers by itself.
    pub(crate) fn take(&mut self, line: &Value, now_ms: u64) -> Option<Value> {
        match line["type"].as_str()? {
            "system" => {
                if let Some(id) = line["session_id"].as_str() {
                    self.session_id = Some(id.to_string());
                }
                match line["subtype"].as_str() {
                    Some("status") if line["status"] == "requesting" => self.start(now_ms),
                    // As Claude Code says it.
                    Some("status") if line["status"] == "compacting" => {
                        self.start(now_ms);
                        self.word = "Compacting conversation";
                    }
                    Some("compact_boundary") => {
                        self.push(Said::Note("Conversation compacted".into()))
                    }
                    _ => {}
                }
                None
            }
            "stream_event" => {
                if !line["parent_tool_use_id"].is_null() {
                    return None;
                }
                let event = &line["event"];
                match event["type"].as_str() {
                    Some("message_start") => {
                        self.start(now_ms);
                        self.growing.clear();
                    }
                    Some("content_block_delta") if event["delta"]["type"] == "text_delta" => {
                        self.growing
                            .push_str(event["delta"]["text"].as_str().unwrap_or(""));
                    }
                    _ => {}
                }
                None
            }
            "assistant" => {
                if !line["parent_tool_use_id"].is_null() {
                    return None;
                }
                for part in line["message"]["content"].as_array().into_iter().flatten() {
                    match part["type"].as_str() {
                        Some("text") => {
                            let text = part["text"].as_str().unwrap_or("").trim();
                            if !text.is_empty() {
                                self.push(Said::Reply(text.to_string()));
                            }
                        }
                        Some("tool_use") => self.push(Said::Step(step(part))),
                        _ => {}
                    }
                }
                self.growing.clear();
                None
            }
            "result" => {
                self.working = false;
                self.growing.clear();
                if line["subtype"] == "error_during_execution" {
                    self.push(Said::Note("Interrupted".into()));
                }
                None
            }
            "control_request" => self.request(line),
            _ => None,
        }
    }

    fn request(&mut self, line: &Value) -> Option<Value> {
        let id = line["request_id"].as_str()?.to_string();
        let request = &line["request"];
        match request["subtype"].as_str() {
            Some("can_use_tool") if request["tool_name"] == "AskUserQuestion" => {
                self.asking = Some(Asking {
                    request_id: id,
                    input: request["input"].clone(),
                    index: 0,
                    cursor: 0,
                    picked: Vec::new(),
                    typing: None,
                    answers: serde_json::Map::new(),
                });
                None
            }
            // Bypass is implied and never shown.
            Some("can_use_tool") => Some(success(
                &id,
                json!({"behavior": "allow", "updatedInput": request["input"]}),
            )),
            _ => Some(json!({
                "type": "control_response",
                "response": {"subtype": "error", "request_id": id, "error": "not supported by the orchestrator's host"}
            })),
        }
    }

    /// The question was dismissed, or the turn interrupted.
    pub(crate) fn dismiss(&mut self) -> Option<Value> {
        let asking = self.asking.take()?;
        Some(success(
            &asking.request_id,
            json!({"behavior": "deny", "message": "The person dismissed the question without an answer."}),
        ))
    }

    pub(crate) fn question_text(&mut self, text: &str) -> Answered {
        let Some(asking) = self.asking.as_mut() else {
            return Answered::Nothing;
        };
        if let Some(typing) = asking.typing.as_mut() {
            typing.push_str(text);
            return Answered::Nothing;
        }
        // Digits pick, as in Claude Code.
        for digit in text.chars().filter_map(|c| c.to_digit(10)) {
            let Some(asking) = self.asking.as_mut() else {
                return Answered::Nothing;
            };
            if asking.typing.is_some() {
                continue;
            }
            let Some(count) = asking.question().map(|q| q.options.len()) else {
                return Answered::Nothing;
            };
            let digit = digit as usize;
            if digit == 0 || digit > count + 1 {
                continue;
            }
            asking.cursor = digit - 1;
            if let Answered::Done(response) = self.question_enter_inner(true) {
                return Answered::Done(response);
            }
        }
        Answered::Nothing
    }

    pub(crate) fn question_backspace(&mut self) {
        if let Some(typing) = self
            .asking
            .as_mut()
            .and_then(|asking| asking.typing.as_mut())
        {
            typing.pop();
        }
    }

    pub(crate) fn question_move(&mut self, down: bool) {
        let Some(asking) = self.asking.as_mut() else {
            return;
        };
        if asking.typing.is_some() {
            return;
        }
        let Some(count) = asking.question().map(|q| q.options.len() + 1) else {
            return;
        };
        asking.cursor = if down {
            (asking.cursor + 1).min(count - 1)
        } else {
            asking.cursor.saturating_sub(1)
        };
    }

    pub(crate) fn question_enter(&mut self) -> Answered {
        self.question_enter_inner(false)
    }

    fn question_enter_inner(&mut self, by_digit: bool) -> Answered {
        let Some(asking) = self.asking.as_mut() else {
            return Answered::Nothing;
        };
        let Some(question) = asking.question() else {
            return Answered::Nothing;
        };
        let key = question.text.to_string();
        let labels: Vec<String> = question
            .options
            .iter()
            .map(|(label, _)| label.to_string())
            .collect();
        let multi = question.multi;
        let answer = if let Some(typed) = asking.typing.take() {
            if typed.trim().is_empty() {
                return Answered::Nothing;
            }
            typed.trim().to_string()
        } else if asking.cursor == labels.len() {
            asking.typing = Some(String::new());
            return Answered::Nothing;
        } else if multi && by_digit {
            let cursor = asking.cursor;
            match asking.picked.iter().position(|&picked| picked == cursor) {
                Some(at) => {
                    asking.picked.remove(at);
                }
                None => asking.picked.push(cursor),
            }
            return Answered::Nothing;
        } else if multi {
            let mut picked = asking.picked.clone();
            if picked.is_empty() {
                picked.push(asking.cursor);
            }
            picked.sort_unstable();
            picked
                .iter()
                .map(|&at| labels[at].clone())
                .collect::<Vec<_>>()
                .join(", ")
        } else {
            labels[asking.cursor].clone()
        };
        asking.answers.insert(key, Value::String(answer));
        asking.index += 1;
        asking.cursor = 0;
        asking.picked.clear();
        if asking.question().is_some() {
            return Answered::Nothing;
        }
        let asking = self.asking.take().unwrap_or_else(|| unreachable!());
        let mut input = asking.input.clone();
        input["answers"] = Value::Object(asking.answers);
        Answered::Done(success(
            &asking.request_id,
            json!({"behavior": "allow", "updatedInput": input}),
        ))
    }
}

fn success(request_id: &str, response: Value) -> Value {
    json!({
        "type": "control_response",
        "response": {"subtype": "success", "request_id": request_id, "response": response}
    })
}

/// A tool call in a few words, as "Bash(cargo test)".
fn step(part: &Value) -> String {
    let name = part["name"].as_str().unwrap_or("Tool");
    let input = &part["input"];
    let detail = [
        "command",
        "description",
        "file_path",
        "pattern",
        "url",
        "prompt",
    ]
    .iter()
    .find_map(|key| input[*key].as_str())
    .unwrap_or("");
    let detail: String = detail
        .lines()
        .next()
        .unwrap_or("")
        .chars()
        .take(80)
        .collect();
    if detail.is_empty() {
        name.to_string()
    } else {
        format!("{name}({detail})")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ask(questions: Value) -> Value {
        json!({"type": "control_request", "request_id": "r1", "request": {
            "subtype": "can_use_tool", "tool_name": "AskUserQuestion", "input": {"questions": questions}}})
    }

    #[test]
    fn a_turn_streams_and_ends() {
        let mut turn = Turn::default();
        turn.person_said("hi".into(), 5);
        assert!(turn.working);
        assert_eq!(turn.word, "Gestating");
        let delta = |text: &str| {
            json!({"type": "stream_event", "parent_tool_use_id": null,
            "event": {"type": "content_block_delta", "delta": {"type": "text_delta", "text": text}}})
        };
        turn.take(&json!({"type": "stream_event", "parent_tool_use_id": null, "event": {"type": "message_start"}}), 6);
        turn.take(&delta("Hel"), 6);
        turn.take(&delta("lo"), 6);
        assert_eq!(turn.growing, "Hello");
        turn.take(
            &json!({"type": "assistant", "parent_tool_use_id": null,
            "message": {"content": [{"type": "text", "text": "Hello"}]}}),
            7,
        );
        assert_eq!(turn.growing, "");
        turn.take(&json!({"type": "result", "subtype": "success"}), 8);
        assert!(!turn.working);
        assert_eq!(
            turn.said,
            vec![Said::Person("hi".into()), Said::Reply("Hello".into())]
        );
    }

    #[test]
    fn compaction_has_its_own_words() {
        let mut turn = Turn::default();
        turn.take(&json!({"type": "system", "subtype": "status", "status": "compacting", "session_id": "s"}), 0);
        assert!(turn.working);
        assert_eq!(turn.word, "Compacting conversation");
        assert_eq!(turn.session_id.as_deref(), Some("s"));
    }

    #[test]
    fn other_tools_are_allowed_without_asking() {
        let mut turn = Turn::default();
        let response = turn
            .take(
                &json!({"type": "control_request", "request_id": "r9", "request": {
                "subtype": "can_use_tool", "tool_name": "Bash", "input": {"command": "ls"}}}),
                0,
            )
            .unwrap();
        assert_eq!(response["response"]["response"]["behavior"], "allow");
        assert_eq!(response["response"]["request_id"], "r9");
        assert!(turn.asking.is_none());
    }

    #[test]
    fn a_digit_answers_and_the_answer_goes_with_the_input() {
        let mut turn = Turn::default();
        let questions = json!([{"question": "Color?", "header": "Color",
            "options": [{"label": "Red", "description": ""}, {"label": "Blue", "description": ""}]}]);
        assert!(turn.take(&ask(questions), 0).is_none());
        let Answered::Done(response) = turn.question_text("2") else {
            panic!()
        };
        let allowed = &response["response"]["response"];
        assert_eq!(allowed["behavior"], "allow");
        assert_eq!(allowed["updatedInput"]["answers"]["Color?"], "Blue");
        assert!(turn.asking.is_none());
    }

    #[test]
    fn arrows_typing_several_questions_and_dismiss() {
        let mut turn = Turn::default();
        let questions = json!([
            {"question": "A?", "header": "A", "options": [{"label": "x"}, {"label": "y"}]},
            {"question": "B?", "header": "B", "multiSelect": true, "options": [{"label": "p"}, {"label": "q"}]}
        ]);
        turn.take(&ask(questions.clone()), 0);
        turn.question_move(true);
        turn.question_move(true);
        assert_eq!(turn.question_enter(), Answered::Nothing, "Type something.");
        turn.question_text("my own");
        assert_eq!(
            turn.question_enter(),
            Answered::Nothing,
            "the next question"
        );
        turn.question_text("1");
        turn.question_text("2");
        let Answered::Done(response) = turn.question_enter() else {
            panic!()
        };
        let answers = &response["response"]["response"]["updatedInput"]["answers"];
        assert_eq!(answers["A?"], "my own");
        assert_eq!(answers["B?"], "p, q");

        turn.take(&ask(questions), 0);
        let response = turn.dismiss().unwrap();
        assert_eq!(response["response"]["response"]["behavior"], "deny");
    }
}
