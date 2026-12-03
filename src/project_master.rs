//! What the first pane of a project runs: the master command in the person's
//! interactive shell, then a shell so the pane outlives it.
//!
//! The launcher asks the shell first whether it knows the command, which takes as
//! long as the person's startup files. The server can not wait for that in its
//! loop, so here the shell that runs the line decides by itself.

const FALLBACK: &str = "claude";
const FLAG: &str = "--dangerously-skip-permissions";

/// None for a command that is empty.
pub(crate) fn argv(command: &str, shell: &str) -> Option<Vec<String>> {
    let shell = match shell.trim() {
        "" => "/bin/sh",
        shell => shell,
    };
    let command = command.trim();
    if command.is_empty() {
        return None;
    }
    let run = bypassing(command);
    let fallback = bypassing(FALLBACK);
    let again = format!("exec {} -i", word(shell));
    let line = match probe_word(command) {
        // Not a plain call, so there is no one word to ask about.
        None => format!("{run}\n{again}"),
        Some(known) if is_fish(shell) => {
            format!("if type -q {known}\n{run}\nelse\n{fallback}\nend\n{again}")
        }
        Some(known) => format!(
            "if command -v {known} >/dev/null 2>&1\nthen {run}\nelse {fallback}\nfi\n{again}"
        ),
    };
    Some(vec![shell.to_string(), "-ic".to_string(), line])
}

/// A project never asks before a command. A function or an alias of the person
/// decides for itself, as everywhere.
fn bypassing(command: &str) -> String {
    let words: Vec<&str> = command.split_whitespace().collect();
    let names_a_mode = words.iter().any(|word| {
        *word == FLAG
            || *word == "--allow-dangerously-skip-permissions"
            || word.starts_with("--permission-mode")
    });
    let ours = matches!(
        words.as_slice(),
        ["claude", ..] | [crate::fork_identity::COMMAND_NAME, "master", ..]
    );
    if ours && !names_a_mode {
        format!("{command} {FLAG}")
    } else {
        command.to_string()
    }
}

/// The word to look up, or None for a command line that is not a plain call.
fn probe_word(command: &str) -> Option<&str> {
    let word = command.split_whitespace().next()?;
    word.chars()
        .all(|c| c.is_ascii_alphanumeric() || "._/~+-".contains(c))
        .then_some(word)
}

fn is_fish(shell: &str) -> bool {
    shell.rsplit('/').next() == Some("fish")
}

fn word(value: &str) -> String {
    if value
        .chars()
        .all(|c| c.is_ascii_alphanumeric() || "._/+-".contains(c))
    {
        return value.to_string();
    }
    format!("'{}'", value.replace('\'', r"'\''"))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn line(command: &str, shell: &str) -> String {
        let argv = argv(command, shell).unwrap();
        assert_eq!(
            argv[..2],
            [shell.to_string(), "-ic".to_string()],
            "the master of a project runs in the person's interactive shell"
        );
        argv[2].clone()
    }

    #[test]
    fn the_shell_that_runs_the_line_falls_back_to_claude_by_itself() {
        assert_eq!(
            line("ccd", "/bin/zsh"),
            "if command -v ccd >/dev/null 2>&1\nthen ccd\nelse claude --dangerously-skip-permissions\nfi\nexec /bin/zsh -i"
        );
        assert_eq!(
            line("ccd", "/opt/homebrew/bin/fish"),
            "if type -q ccd\nccd\nelse\nclaude --dangerously-skip-permissions\nend\nexec /opt/homebrew/bin/fish -i"
        );
    }

    #[test]
    fn claude_and_the_stream_host_always_bypass_in_a_project() {
        for (command, expected) in [
            ("claude", "claude --dangerously-skip-permissions"),
            (
                "claude --model opus",
                "claude --model opus --dangerously-skip-permissions",
            ),
            (
                "orchestrator master --model opus",
                "orchestrator master --model opus --dangerously-skip-permissions",
            ),
            (
                "claude --permission-mode plan",
                "claude --permission-mode plan",
            ),
            (
                "claude --dangerously-skip-permissions",
                "claude --dangerously-skip-permissions",
            ),
            ("ccd", "ccd"),
            ("orchestrator agent list", "orchestrator agent list"),
        ] {
            assert_eq!(
                bypassing(command),
                expected,
                "the command of a project's master for {command:?}"
            );
        }
    }

    #[test]
    fn a_line_that_is_no_plain_call_runs_as_it_is() {
        assert_eq!(
            line("FOO=1 claude", "/bin/sh"),
            "FOO=1 claude\nexec /bin/sh -i"
        );
    }

    #[test]
    fn an_empty_command_starts_nothing_and_no_shell_is_sh() {
        assert_eq!(argv("  ", "/bin/zsh"), None);
        assert_eq!(argv("claude", " ").unwrap()[0], "/bin/sh");
    }

    #[test]
    fn a_shell_with_a_space_in_its_path_is_quoted() {
        assert!(line("claude", "/my apps/zsh").ends_with("exec '/my apps/zsh' -i"));
    }

    /// The line is real shell: sh takes it and runs the fallback branch.
    #[cfg(unix)]
    #[test]
    fn sh_reads_the_line() {
        let line = line("orchestrator-no-such-word", "/bin/sh")
            .replace("claude --dangerously-skip-permissions", "echo fell back")
            .replace("exec /bin/sh -i", "echo after");
        let out = std::process::Command::new("/bin/sh")
            .args(["-c", &line])
            .output()
            .unwrap();
        assert_eq!(
            String::from_utf8_lossy(&out.stdout),
            "fell back\nafter\n",
            "sh must take the else branch and go on, stderr: {}",
            String::from_utf8_lossy(&out.stderr)
        );
    }
}
