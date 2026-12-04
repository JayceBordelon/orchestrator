//! The master's screen, in the shapes of Claude Code that the runtime's detection
//! and the app read: the turning word while it works, the prompt box when it
//! waits, and the question menu while it asks.

use super::turn::{Said, Turn};

/// Plain lines, top to bottom, exactly `height` of them.
pub(crate) fn lines(
    turn: &Turn,
    draft: &str,
    waiting: &[String],
    width: usize,
    height: usize,
    now_ms: u64,
) -> Vec<String> {
    let width = width.max(20);
    let rule = "─".repeat(width);
    let mut bottom = Vec::new();
    if let Some(asking) = &turn.asking {
        if let Some(question) = asking.question() {
            bottom.push(rule.clone());
            bottom.push(format!(" ☐ {}", question.header));
            bottom.push(String::new());
            for line in wrap(question.text, width.saturating_sub(2)) {
                bottom.push(format!("│ {line}"));
            }
            bottom.push(String::new());
            let count = question.options.len();
            for (at, (label, description)) in question.options.iter().enumerate() {
                let mark = if asking.cursor == at { "❯" } else { " " };
                let ticked = if question.multi {
                    if asking.picked.contains(&at) {
                        "[✔] "
                    } else {
                        "[ ] "
                    }
                } else {
                    ""
                };
                bottom.push(format!("{mark} {}. {ticked}{label}", at + 1));
                if !description.is_empty() {
                    for line in wrap(description, width.saturating_sub(5)) {
                        bottom.push(format!("     {line}"));
                    }
                }
            }
            let mark = if asking.cursor == count { "❯" } else { " " };
            match &asking.typing {
                Some(typed) => bottom.push(format!("{mark} {}. {typed}", count + 1)),
                None => bottom.push(format!("{mark} {}. Type something.", count + 1)),
            }
            bottom.push(String::new());
            bottom.push("Enter to select · ↑/↓ to navigate · Esc to cancel".to_string());
        }
    } else {
        if turn.working {
            let seconds = now_ms.saturating_sub(turn.began_ms) / 1000;
            bottom.push(format!("✻ {}… ({seconds}s · esc to interrupt)", turn.word));
            bottom.push(String::new());
        }
        // What waits, under the turning word, as Claude Code shows its queue.
        for text in waiting {
            for (at, line) in wrap(text, width.saturating_sub(4)).into_iter().enumerate() {
                bottom.push(format!("{}{line}", if at == 0 { "  > " } else { "    " }));
            }
        }
        if !waiting.is_empty() {
            bottom.push(String::new());
        }
        bottom.push(rule.clone());
        let mut first = true;
        for line in wrap(draft, width.saturating_sub(2)) {
            bottom.push(format!("{} {line}", if first { "❯" } else { " " }));
            first = false;
        }
        if first {
            bottom.push("❯ ".to_string());
        }
        bottom.push(rule);
        bottom.push(if turn.working && !waiting.is_empty() {
            "  ⏵⏵ bypass permissions on · esc to interrupt · ctrl+x ctrl+s to send now · ↑ to edit queued".to_string()
        } else if turn.working {
            "  ⏵⏵ bypass permissions on · esc to interrupt".to_string()
        } else {
            "  ⏵⏵ bypass permissions on".to_string()
        });
    }

    let mut top = Vec::new();
    for said in &turn.said {
        push_said(&mut top, said, width);
    }
    if !turn.growing.is_empty() {
        push_said(&mut top, &Said::Reply(turn.growing.clone()), width);
    }
    let room = height.saturating_sub(bottom.len());
    let mut out: Vec<String> = top.split_off(top.len().saturating_sub(room));
    while out.len() < room {
        out.insert(0, String::new());
    }
    out.extend(bottom);
    out.truncate(height);
    out
}

fn push_said(top: &mut Vec<String>, said: &Said, width: usize) {
    let (lead, text) = match said {
        Said::Person(text) => ("> ", text.as_str()),
        Said::Reply(text) => ("⏺ ", text.as_str()),
        Said::Step(text) => ("⏺ ", text.as_str()),
        Said::Note(text) => ("  ⎿ ", text.as_str()),
    };
    top.push(String::new());
    for (at, line) in wrap(text, width.saturating_sub(lead.chars().count()))
        .into_iter()
        .enumerate()
    {
        let lead = if at == 0 {
            lead.to_string()
        } else {
            " ".repeat(lead.chars().count())
        };
        top.push(format!("{lead}{line}"));
    }
}

/// By words, never cut. Control characters out.
pub(crate) fn wrap(text: &str, width: usize) -> Vec<String> {
    let width = width.max(8);
    let mut out = Vec::new();
    for raw in text.lines() {
        let clean: String = raw
            .chars()
            .map(|c| if c == '\t' { ' ' } else { c })
            .filter(|c| !c.is_control())
            .collect();
        let mut line = String::new();
        for word in clean.split(' ') {
            let fits = line.chars().count() + usize::from(!line.is_empty()) + word.chars().count()
                <= width;
            if !line.is_empty() && !fits {
                out.push(std::mem::take(&mut line));
            }
            if !line.is_empty() {
                line.push(' ');
            }
            line.push_str(word);
            while line.chars().count() > width {
                let head: String = line.chars().take(width).collect();
                let tail: String = line.chars().skip(width).collect();
                out.push(head);
                line = tail;
            }
        }
        out.push(line);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn text(lines: &[String]) -> String {
        lines.join("\n")
    }

    #[test]
    fn idle_shows_the_prompt_box_and_working_the_word() {
        let mut turn = Turn::default();
        let idle = lines(&turn, "", &[], 60, 12, 0);
        assert_eq!(idle.len(), 12);
        assert!(idle.iter().any(|line| line == "❯ "));
        assert!(!text(&idle).contains("esc to interrupt"));
        turn.person_said("hello".into(), 0);
        let working = lines(&turn, "", &[], 60, 12, 3_000);
        assert!(
            working
                .iter()
                .any(|line| line == "✻ Gestating… (3s · esc to interrupt)"),
            "{}",
            text(&working)
        );
        assert!(working.iter().any(|line| line == "> hello"));
    }

    #[test]
    fn a_question_has_the_menu_of_claude_code() {
        let mut turn = Turn::default();
        turn.take(&json!({"type": "control_request", "request_id": "r", "request": {
            "subtype": "can_use_tool", "tool_name": "AskUserQuestion", "input": {"questions": [
                {"question": "Which accent?", "header": "Accent", "options": [
                    {"label": "Ember", "description": "A warm orange red"}, {"label": "Tide", "description": ""}]}]}}}), 0);
        let screen = text(&lines(&turn, "", &[], 80, 20, 0));
        assert!(screen.contains(" ☐ Accent\n\n│ Which accent?\n\n❯ 1. Ember\n     A warm orange red\n  2. Tide\n  3. Type something.\n\nEnter to select · ↑/↓ to navigate · Esc to cancel"), "{screen}");
    }

    /// The runtime reads this screen as it reads Claude Code's own: idle, working,
    /// blocked, and a question gets its digit.
    #[test]
    fn the_runtime_reads_the_host_as_claude_code() {
        use crate::detect::{detect_agent, Agent, AgentState};
        let state = |screen: &str| detect_agent(Some(Agent::Claude), screen).state;
        let mut turn = Turn::default();
        turn.take(&json!({"type": "result", "subtype": "success"}), 0);
        assert_eq!(
            state(&text(&lines(&turn, "", &[], 100, 30, 0))),
            AgentState::Idle
        );
        assert_eq!(
            state(&text(&lines(&turn, "half typed", &[], 100, 30, 0))),
            AgentState::Idle
        );
        turn.person_said("go".into(), 0);
        assert_eq!(
            state(&text(&lines(&turn, "", &[], 100, 30, 61_000))),
            AgentState::Working
        );
        turn.take(&json!({"type": "control_request", "request_id": "r", "request": {
            "subtype": "can_use_tool", "tool_name": "AskUserQuestion", "input": {"questions": [
                {"question": "Which?", "header": "Pick", "options": [
                    {"label": "One", "description": "the first"}, {"label": "Two", "description": ""}]}]}}}), 0);
        let asking = text(&lines(&turn, "", &[], 100, 30, 0));
        assert_eq!(state(&asking), AgentState::Blocked);
        assert_eq!(
            crate::orchestration::answer_keys(&asking, 2).unwrap(),
            ["2"]
        );
    }

    /// Queued messages stand under the turning word with Claude Code's hints, and
    /// the runtime still reads the screen as working.
    #[test]
    fn what_waits_is_shown_with_the_keys_of_claude_code() {
        use crate::detect::{detect_agent, Agent, AgentState};
        let mut turn = Turn::default();
        turn.person_said("go".into(), 0);
        let waiting = vec!["and then this".to_string()];
        let screen = text(&lines(&turn, "", &waiting, 100, 30, 2_000));
        assert!(
            screen.contains("✻ Gestating… (2s · esc to interrupt)\n\n  > and then this\n"),
            "{screen}"
        );
        assert!(
            screen.contains("esc to interrupt · ctrl+x ctrl+s to send now · ↑ to edit queued"),
            "{screen}"
        );
        assert_eq!(
            detect_agent(Some(Agent::Claude), &screen).state,
            AgentState::Working
        );
    }

    #[test]
    fn wrap_keeps_words() {
        assert_eq!(wrap("aaa bbb ccc", 8), vec!["aaa bbb", "ccc"]);
        assert_eq!(wrap("a\u{1b}b", 8), vec!["ab"]);
    }
}
