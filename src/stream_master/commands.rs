//! The skills and slash commands this Claude offers, as the app's `/` menu shows them.
//!
//! Claude Code names them in three places of the stream: the answer to the host's
//! `initialize` (each command with its description, argument hint, aliases and
//! whether it is built in), `system/commands_changed` (the same list again when a
//! skill changed on disk), and every `system/init` (which names are skills, and which
//! commands only work in the terminal). The host keeps them together and writes them
//! to `master-commands.json` beside the live file whenever they change.

use std::collections::BTreeSet;
use std::io::{self, Write};
use std::path::{Path, PathBuf};

use serde_json::{json, Value};

/// Commands that do nothing useful in the app, or nothing at all headless. The ones
/// Claude Code says only work in the terminal (`terminal_slash_commands`) go too.
const LEFT_OUT: &[&str] = &[
    // Claude Code's own plumbing.
    "__remote-workflow",
    "workflow-launch-exec",
    "heapdump",
    // Renamed or removed, Claude Code says so in the description.
    "extra-usage",
    "agents",
    // The terminal's look and keys.
    "color",
    "focus",
    "doctor",
    "reload-plugins",
    // A wizard with its own request ids and files, made for the terminal.
    "auto-mode-setup",
];

/// The commands of the session.
#[derive(Debug, Default)]
pub(crate) struct Commands {
    /// The list as Claude gave it last, with descriptions.
    listed: Vec<Value>,
    /// The names that are skills, from the last init.
    skills: BTreeSet<String>,
    /// The names that only work in Claude Code's terminal.
    terminal: BTreeSet<String>,
    /// Every name of the last init, for when no list with descriptions came.
    names: Vec<String>,
    /// What was written last, so only a change is written.
    written: Option<Value>,
}

impl Commands {
    /// Takes one line of the stream. True when what the app sees changed.
    pub(crate) fn take(&mut self, line: &Value) -> bool {
        let before = self.document();
        if line["type"] == "control_response" {
            if let Some(list) = line["response"]["response"]["commands"].as_array() {
                self.listed = list.clone();
            }
        } else if line["type"] == "system" && line["subtype"] == "commands_changed" {
            if let Some(list) = line["commands"].as_array() {
                self.listed = list.clone();
            }
        } else if line["type"] == "system" && line["subtype"] == "init" {
            let set = |key: &str| -> BTreeSet<String> {
                line[key]
                    .as_array()
                    .map(|all| {
                        all.iter()
                            .filter_map(|v| v.as_str().map(str::to_string))
                            .collect()
                    })
                    .unwrap_or_default()
            };
            self.skills = set("skills");
            self.terminal = set("terminal_slash_commands");
            self.names = line["slash_commands"]
                .as_array()
                .map(|all| {
                    all.iter()
                        .filter_map(|v| v.as_str().map(str::to_string))
                        .collect()
                })
                .unwrap_or_default();
        } else {
            return false;
        }
        self.document() != before
    }

    /// What the app reads: every command it may offer, in Claude's order.
    pub(crate) fn document(&self) -> Value {
        let mut commands = Vec::new();
        let mut seen = BTreeSet::new();
        for raw in &self.listed {
            let Some(name) = raw["name"].as_str() else {
                continue;
            };
            if let Some(entry) = self.entry(name, raw) {
                seen.insert(name.to_string());
                commands.push(entry);
            }
        }
        // A name the init has but the list not (no list yet, or a newer init).
        for name in &self.names {
            if seen.contains(name) {
                continue;
            }
            if let Some(entry) = self.entry(name, &Value::Null) {
                commands.push(entry);
            }
        }
        json!({"version": 1, "commands": commands})
    }

    fn entry(&self, name: &str, raw: &Value) -> Option<Value> {
        if name.is_empty() || self.left_out(name) {
            return None;
        }
        let builtin = raw["builtin"].as_bool().unwrap_or(false);
        let described = raw["description"].as_str().unwrap_or("");
        let (source, plugin, description) = source(name, described, builtin);
        // Before the first init nothing says which are skills. Those from folders and
        // plugins mostly are, and both run the same way.
        let skill = self.skills.contains(name)
            || (self.skills.is_empty() && matches!(source, "user" | "project" | "plugin"));
        let kind = if skill { "skill" } else { "command" };
        let aliases: Vec<&str> = raw["aliases"]
            .as_array()
            .map(|all| all.iter().filter_map(Value::as_str).collect())
            .unwrap_or_default();
        Some(json!({
            "name": name,
            "description": description,
            "argument_hint": raw["argumentHint"].as_str().unwrap_or("").trim(),
            "aliases": aliases,
            "kind": kind,
            "source": source,
            "plugin": plugin,
        }))
    }

    fn left_out(&self, name: &str) -> bool {
        LEFT_OUT.contains(&name) || self.terminal.contains(name)
    }

    /// The document when it changed since it was last written.
    pub(crate) fn to_write(&mut self) -> Option<Value> {
        let now = self.document();
        if now["commands"].as_array().is_none_or(Vec::is_empty)
            || self.written.as_ref() == Some(&now)
        {
            return None;
        }
        self.written = Some(now.clone());
        Some(now)
    }
}

/// Where a command comes from, its plugin, and its description without the mark
/// Claude Code puts in it for the terminal ("(project)" at the end, "(plugin)" at the
/// start).
fn source(name: &str, description: &str, builtin: bool) -> (&'static str, Option<String>, String) {
    let text = description.trim();
    if name.starts_with("mcp__") {
        return ("mcp", None, text.to_string());
    }
    for (mark, source) in [(" (project)", "project"), (" (user)", "user")] {
        if let Some(rest) = text.strip_suffix(mark) {
            return (source, None, rest.trim().to_string());
        }
        if text == mark.trim() {
            return (source, None, String::new());
        }
    }
    if let Some((plugin, _)) = name.split_once(':') {
        let mark = format!("({plugin})");
        let rest = text.strip_prefix(&mark).unwrap_or(text).trim().to_string();
        return ("plugin", Some(plugin.to_string()), rest);
    }
    if builtin {
        return ("builtin", None, text.to_string());
    }
    ("other", None, text.to_string())
}

/// The file of this master's commands, named as its live file is.
pub(crate) fn commands_file(project: Option<&str>) -> String {
    super::live_file(project)
        .replacen("master-live", "master-commands", 1)
        .replace(".jsonl", ".json")
}

/// Written whole and then moved in place, so the app never reads half of it. Only
/// the person can read it.
pub(crate) fn write(path: &Path, document: &Value) -> io::Result<()> {
    let mut temporary = PathBuf::from(path);
    temporary.set_extension(format!("json.{}.tmp", std::process::id()));
    {
        let mut options = std::fs::OpenOptions::new();
        options.create(true).write(true).truncate(true);
        #[cfg(unix)]
        std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
        let mut file = options.open(&temporary)?;
        file.write_all(document.to_string().as_bytes())?;
        file.write_all(b"\n")?;
    }
    std::fs::rename(&temporary, path)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn initialize() -> Value {
        json!({"type": "control_response", "response": {"subtype": "success", "request_id": "host-init", "response": {"commands": [
            {"name": "greet", "description": "Greets a person by name. (project)", "argumentHint": "<name>"},
            {"name": "mine", "description": "A skill of the person (user)", "argumentHint": ""},
            {"name": "vercel:deploy", "description": "(vercel) Deploy the current project.", "argumentHint": ""},
            {"name": "compact", "description": "Free up context by summarizing the conversation so far", "argumentHint": "<optional custom summarization instructions>", "builtin": true},
            {"name": "code-review", "description": "Review the current diff", "argumentHint": "[low|high] ", "aliases": ["review"], "builtin": true},
            {"name": "heapdump", "description": "Dump the JS heap", "argumentHint": "", "builtin": true},
            {"name": "color", "description": "Set the prompt bar color", "argumentHint": "", "builtin": true},
            {"name": "mcp__docs__explain", "description": "Explain a concept", "argumentHint": ""}
        ]}}})
    }

    fn init() -> Value {
        json!({"type": "system", "subtype": "init",
            "slash_commands": ["greet", "mine", "vercel:deploy", "compact", "code-review", "heapdump", "color", "mcp__docs__explain", "doctor"],
            "skills": ["greet", "mine", "vercel:deploy", "code-review"],
            "terminal_slash_commands": ["doctor", "color"]})
    }

    fn by_name(document: &Value) -> std::collections::BTreeMap<String, Value> {
        document["commands"]
            .as_array()
            .unwrap()
            .iter()
            .map(|entry| (entry["name"].as_str().unwrap().to_string(), entry.clone()))
            .collect()
    }

    #[test]
    fn the_initialize_answer_gives_each_command_its_source_and_hint() {
        let mut commands = Commands::default();
        assert!(commands.take(&initialize()));
        assert!(commands.take(&init()));
        let all = by_name(&commands.document());
        let greet = &all["greet"];
        assert_eq!(greet["source"], "project");
        assert_eq!(greet["kind"], "skill");
        assert_eq!(greet["description"], "Greets a person by name.");
        assert_eq!(greet["argument_hint"], "<name>");
        assert_eq!(all["mine"]["source"], "user");
        assert_eq!(all["mine"]["description"], "A skill of the person");
        let deploy = &all["vercel:deploy"];
        assert_eq!(deploy["source"], "plugin");
        assert_eq!(deploy["plugin"], "vercel");
        assert_eq!(deploy["description"], "Deploy the current project.");
        assert_eq!(all["compact"]["source"], "builtin");
        assert_eq!(all["compact"]["kind"], "command");
        assert_eq!(all["code-review"]["kind"], "skill");
        assert_eq!(all["code-review"]["aliases"], json!(["review"]));
        assert_eq!(all["code-review"]["argument_hint"], "[low|high]");
        assert_eq!(all["mcp__docs__explain"]["source"], "mcp");
    }

    #[test]
    fn what_makes_no_sense_in_the_app_is_left_out() {
        let mut commands = Commands::default();
        commands.take(&initialize());
        commands.take(&init());
        let all = by_name(&commands.document());
        for name in ["heapdump", "color", "doctor"] {
            assert!(!all.contains_key(name), "{name} is offered");
        }
        assert_eq!(all.len(), 6);
    }

    #[test]
    fn a_changed_skill_folder_brings_the_new_list_and_it_is_written_once() {
        let mut commands = Commands::default();
        assert_eq!(
            commands.to_write(),
            None,
            "nothing is written before Claude names any"
        );
        commands.take(&initialize());
        assert!(commands.to_write().is_some());
        assert_eq!(
            commands.to_write(),
            None,
            "the same list is not written again"
        );
        assert!(!commands.take(&json!({"type": "assistant", "message": {}})));
        let mut changed = initialize()["response"]["response"]["commands"].clone();
        changed
            .as_array_mut()
            .unwrap()
            .push(json!({"name": "later", "description": "Added while running (project)", "argumentHint": ""}));
        assert!(commands
            .take(&json!({"type": "system", "subtype": "commands_changed", "commands": changed})));
        let written = commands.to_write().expect("the new list is written");
        assert_eq!(by_name(&written)["later"]["source"], "project");
    }

    #[test]
    fn an_init_alone_still_offers_its_names() {
        let mut commands = Commands::default();
        commands.take(&init());
        let all = by_name(&commands.document());
        assert_eq!(all["greet"]["kind"], "skill");
        assert_eq!(all["greet"]["description"], "");
        assert!(!all.contains_key("doctor"));
    }

    #[test]
    fn the_file_is_named_as_the_live_file_and_written_whole() {
        assert_eq!(commands_file(None), "master-commands.json");
        assert_eq!(commands_file(Some("w2")), "master-commands-w2.json");
        assert_eq!(commands_file(Some("../x")), "master-commands.json");
        let dir = std::env::temp_dir().join(format!("stream-commands-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("master-commands.json");
        write(&path, &json!({"version": 1, "commands": []})).unwrap();
        let read: Value = serde_json::from_str(&std::fs::read_to_string(&path).unwrap()).unwrap();
        assert_eq!(read["version"], 1);
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(
                std::fs::metadata(&path).unwrap().permissions().mode() & 0o777,
                0o600
            );
        }
        assert_eq!(
            std::fs::read_dir(&dir).unwrap().count(),
            1,
            "no temporary file stays"
        );
        let _ = std::fs::remove_dir_all(dir);
    }
}
