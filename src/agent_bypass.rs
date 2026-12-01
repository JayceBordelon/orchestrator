//! One setting: agents run without asking before each command.
//!
//! Everything that starts an agent goes through here: `agent start`, also when
//! another agent calls it, a resume after a restart, and the orchestrator's own
//! command. It only ever adds, so a launch that names a mode of its own keeps it.

const CLAUDE_FLAG: &str = "--dangerously-skip-permissions";

fn names_a_mode(args: &[String]) -> bool {
    args.iter().any(|arg| {
        arg == CLAUDE_FLAG
            || arg == "--allow-dangerously-skip-permissions"
            || arg == "--permission-mode"
            || arg.starts_with("--permission-mode=")
    })
}

/// The command of an agent with the setting applied.
pub(crate) fn argv(mut argv: Vec<String>, bypass: bool) -> Vec<String> {
    let is_claude = argv.first().is_some_and(|command| command == "claude");
    if bypass && is_claude && !names_a_mode(&argv[1..]) {
        argv.insert(1, CLAUDE_FLAG.to_string());
    }
    argv
}

/// The same for a command line the shell reads. A function or an alias of the
/// person decides for itself.
pub(crate) fn command_line(command: &str, bypass: bool) -> String {
    let words: Vec<String> = command.split_whitespace().map(str::to_string).collect();
    match words.split_first() {
        Some((first, rest)) if bypass && first == "claude" && !names_a_mode(rest) => {
            command.replacen("claude", &format!("claude {CLAUDE_FLAG}"), 1)
        }
        _ => command.to_string(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn words(line: &str) -> Vec<String> {
        line.split(' ').map(str::to_string).collect()
    }

    #[test]
    fn a_launch_gets_the_flag_once_and_only_when_it_is_on() {
        for line in ["claude", "claude --resume abc", "claude --model opus hello"] {
            let off = argv(words(line), false);
            assert_eq!(off, words(line));
            let on = argv(words(line), true);
            assert_eq!(on[..2], ["claude".to_string(), CLAUDE_FLAG.to_string()]);
            assert_eq!(on[2..], words(line)[1..]);
            assert_eq!(argv(on.clone(), true), on, "never twice");
        }
    }

    #[test]
    fn a_mode_that_was_named_stays() {
        for line in [
            "claude --dangerously-skip-permissions",
            "claude --permission-mode plan",
            "claude --permission-mode=acceptEdits --resume x",
            "claude --allow-dangerously-skip-permissions",
        ] {
            assert_eq!(argv(words(line), true), words(line));
            assert_eq!(command_line(line, true), line);
        }
    }

    #[test]
    fn other_programs_are_left_alone() {
        for line in [
            "codex resume x",
            "my-claude",
            "gemini",
            "/usr/bin/env claude",
        ] {
            assert_eq!(argv(words(line), true), words(line));
            assert_eq!(command_line(line, true), line);
        }
        assert!(argv(Vec::new(), true).is_empty());
    }

    #[test]
    fn a_command_line_keeps_its_quotes() {
        assert_eq!(
            command_line("claude --append-system-prompt 'a  b'", true),
            "claude --dangerously-skip-permissions --append-system-prompt 'a  b'"
        );
        assert_eq!(command_line("ccd", true), "ccd");
        assert_eq!(command_line("claude", false), "claude");
        assert_eq!(command_line("", true), "");
    }
}
