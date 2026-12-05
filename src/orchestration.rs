//! The journal of what master did with its agents: who was spawned from where,
//! what each was asked to do, and how it went. A client reads it through
//! `orchestration.history`. It holds prompts, so its file is private to the user.

use std::collections::{HashMap, VecDeque};
use std::io::{self, Write as _};
use std::path::{Path, PathBuf};

use crate::api::schema::{AgentStatus, AnswerSource, OrchestrationEntry, OrchestrationKind};

const MAX_ENTRIES: usize = 2000;
/// Lines on disk before the file is rewritten with the entries still kept.
const MAX_FILE_LINES: usize = MAX_ENTRIES * 2;
const MAX_TEXT_BYTES: usize = 8 * 1024;
/// Reads are many and say little, so few are kept and none reach the disk.
const MAX_READS: usize = 64;
/// An agent can edit thousands of times and a client reads each within moments, so only
/// the newest are kept and none reach the disk.
const MAX_EDITS: usize = 512;
/// Characters of one answer.
const MAX_ANSWER: usize = 200;
const READ_BATCH_MS: u64 = 2000;
const FILE_NAME: &str = "orchestration.jsonl";

/// A short name for a screen, so a question can be named on a command line.
pub(crate) fn screen_fingerprint(screen: &str) -> String {
    // FNV-1a, which stays the same between builds.
    let hash = screen
        .bytes()
        .fold(0xcbf2_9ce4_8422_2325_u64, |hash, byte| {
            (hash ^ u64::from(byte)).wrapping_mul(0x0000_0100_0000_01b3)
        });
    format!("{hash:016x}")
}

/// The keys that choose an option of the menu a screen shows. A numbered menu takes
/// the option's digit. One without numbers, as Claude Code's folder trust question,
/// does nothing on a digit: it moves by arrows from the marked row, and Enter takes
/// the row.
pub(crate) fn answer_keys(screen: &str, option: u8) -> Result<Vec<String>, String> {
    let lines: Vec<&str> = screen.lines().collect();
    let inner = |line: &str| {
        line.trim_matches(|c: char| c == '\u{2502}' || c == '\u{2503}')
            .to_string()
    };
    let marked = |line: &str| {
        let text = inner(line);
        let text = text.trim_start();
        text.starts_with("\u{276f} ") || text.starts_with("\u{203a} ")
    };
    // The input box is a marked row between two rules, and no menu.
    let rule =
        |line: Option<&&str>| line.is_some_and(|line| line.trim_start().starts_with('\u{2500}'));
    let Some(at) = (0..lines.len()).rev().find(|&at| {
        marked(lines[at]) && !(at > 0 && rule(lines.get(at - 1)) && rule(lines.get(at + 1)))
    }) else {
        return Ok(vec![option.to_string()]);
    };
    let label = inner(lines[at]);
    let label = label.trim_start().chars().skip(2).collect::<String>();
    if label
        .trim_start()
        .split_once('.')
        .is_some_and(|(number, _)| !number.is_empty() && number.chars().all(|c| c.is_ascii_digit()))
    {
        return Ok(vec![option.to_string()]);
    }
    // Its rows stand together, set in, between empty lines.
    // What a tool printed under a prompt is set in too, and is no option.
    let is_row = |line: &str| {
        let text = inner(line);
        !text.trim().is_empty()
            && text.starts_with(' ')
            && !text.trim_start().starts_with('\u{23bf}')
    };
    let mut first = at;
    while first > 0 && is_row(lines[first - 1]) {
        first -= 1;
    }
    let mut last = at;
    while last + 1 < lines.len() && is_row(lines[last + 1]) {
        last += 1;
    }
    let count = last - first + 1;
    // One row alone is a prompt that was sent, not a choice.
    if count < 2 {
        return Ok(vec![option.to_string()]);
    }
    let now = at - first;
    let wanted = usize::from(option).saturating_sub(1);
    if option == 0 || wanted >= count {
        return Err(format!(
            "the question has {count} options, there is no option {option}"
        ));
    }
    let step = if wanted > now { "Down" } else { "Up" };
    let mut keys = vec![step.to_string(); wanted.abs_diff(now)];
    keys.push("Enter".to_string());
    Ok(keys)
}

/// What master is told when an agent waits for the user. It names the agent
/// and the question and holds no text of the agent.
pub(crate) fn need_prompt(pane_id: &str, name: Option<&str>, fingerprint: &str) -> String {
    let name = name.unwrap_or(pane_id);
    format!(
        "[Orchestrator] {name} ({pane_id}) asks for a decision. Read it with `orchestrator agent read {pane_id} \
         --source detection`, tell the user what is asked, and wait for their answer. Never choose \
         for them. Pass their answer on with `orchestrator agent answer {pane_id} <1-9> --question \
         {fingerprint}`."
    )
}

/// What went into the question of an agent, and where it came from.
pub(crate) struct Answer {
    pub(crate) what: String,
    pub(crate) source: AnswerSource,
    pub(crate) from_pane_id: Option<String>,
    pub(crate) by: Option<String>,
}

#[derive(Default)]
pub(crate) struct Journal {
    entries: VecDeque<OrchestrationEntry>,
    reads: VecDeque<OrchestrationEntry>,
    edits: VecDeque<OrchestrationEntry>,
    next_seq: u64,
    last_status: HashMap<String, AgentStatus>,
    /// The step in which an agent made a pane that still stands. Kept however long
    /// ago it was, because what an agent may do with another hangs on it.
    made: HashMap<String, OrchestrationEntry>,
    file: Option<PathBuf>,
    file_lines: usize,
    /// Agents that wait and whose question master was not told yet.
    pub(crate) needs: Vec<String>,
}

impl Journal {
    /// Continues the journal in `dir`. Lines it cannot read are skipped.
    pub(crate) fn open(dir: &Path) -> Self {
        Self::open_at(dir, now_ms())
    }

    /// A number is never given twice, not after a restart, an upgrade or for a copy
    /// of an older state, because a client asks for what came after the last it saw.
    /// Reads take numbers and are not in the file, so each start goes on at the time,
    /// and beyond what the file holds by more than the reads of any run, because a
    /// clock can be set back.
    fn open_at(dir: &Path, now: u64) -> Self {
        const READS_OF_A_RUN: u64 = 1_000_000;
        let path = dir.join(FILE_NAME);
        let text = match std::fs::read(&path) {
            Ok(bytes) => String::from_utf8_lossy(&bytes).into_owned(),
            Err(_) => String::new(),
        };
        let mut journal = Self {
            file: Some(path),
            ..Self::default()
        };
        let mut unmasked = false;
        for line in text.lines() {
            journal.file_lines += 1;
            if let Ok(mut entry) = serde_json::from_str::<OrchestrationEntry>(line) {
                journal.next_seq = journal.next_seq.max(entry.seq);
                // Written before it was masked, or by rules that knew less.
                if let Some(text) = &entry.text {
                    let masked = kept(text);
                    unmasked |= masked != *text;
                    entry.text = Some(masked);
                }
                journal.keep(entry);
            }
        }
        if journal.next_seq > 0 {
            journal.next_seq += READS_OF_A_RUN;
        }
        journal.next_seq = journal.next_seq.max(now);
        // A crash can leave half a line behind. The next one starts clean.
        if unmasked || !text.is_empty() && !text.ends_with('\n') {
            journal.rewrite();
        }
        journal
    }

    pub(crate) fn record(
        &mut self,
        kind: OrchestrationKind,
        pane_id: &str,
        parent_pane_id: Option<String>,
        name: Option<String>,
        text: Option<&str>,
    ) {
        self.record_from(kind, pane_id, parent_pane_id, name, text, None);
    }

    /// Like `record`, with the pane it came from.
    pub(crate) fn record_from(
        &mut self,
        kind: OrchestrationKind,
        pane_id: &str,
        parent_pane_id: Option<String>,
        name: Option<String>,
        text: Option<&str>,
        from_pane_id: Option<String>,
    ) {
        self.record_by(
            kind,
            pane_id,
            parent_pane_id,
            name,
            text,
            from_pane_id,
            None,
        );
    }

    /// Like `record_from`, with the processes of one that is not one pane's alone.
    #[allow(clippy::too_many_arguments)]
    pub(crate) fn record_by(
        &mut self,
        kind: OrchestrationKind,
        pane_id: &str,
        parent_pane_id: Option<String>,
        name: Option<String>,
        text: Option<&str>,
        from_pane_id: Option<String>,
        by: Option<String>,
    ) {
        self.next_seq += 1;
        let entry = OrchestrationEntry {
            seq: self.next_seq,
            at_ms: now_ms(),
            kind,
            pane_id: pane_id.to_owned(),
            parent_pane_id,
            source: None,
            by,
            name,
            from_pane_id,
            text: text.map(kept),
        };
        self.append(&entry);
        self.keep(entry);
    }

    /// A client came to a terminal.
    pub(crate) fn record_attached(
        &mut self,
        pane_id: &str,
        source: AnswerSource,
        by: Option<String>,
        text: &str,
    ) {
        self.next_seq += 1;
        let entry = OrchestrationEntry {
            seq: self.next_seq,
            at_ms: now_ms(),
            kind: OrchestrationKind::Attached,
            pane_id: pane_id.to_owned(),
            parent_pane_id: None,
            source: Some(source),
            by,
            name: None,
            from_pane_id: None,
            text: Some(text.to_owned()),
        };
        self.append(&entry);
        self.keep(entry);
    }

    /// Something went into the question of an agent: what, and below it what the
    /// screen asked.
    pub(crate) fn record_answer(&mut self, pane_id: &str, answer: Answer, screen: &str) {
        self.next_seq += 1;
        // One line, so it can not shift what was asked below it.
        let what = answer.what.replace(|ch: char| ch.is_control(), " ");
        // Masked whole and then cut, because half a secret is not known as one.
        let what = crate::secrets::masked(window(&what));
        let what = what.chars().take(MAX_ANSWER).collect::<String>();
        let screen = crate::secrets::masked(screen);
        let screen = &screen[screen.len() - tail(&screen)..];
        let entry = OrchestrationEntry {
            seq: self.next_seq,
            at_ms: now_ms(),
            kind: OrchestrationKind::Answered,
            pane_id: pane_id.to_owned(),
            parent_pane_id: None,
            source: Some(answer.source),
            by: answer.by,
            name: None,
            from_pane_id: answer.from_pane_id,
            text: Some(cut(&format!("{what}\n{}", screen.trim()))),
        };
        self.append(&entry);
        self.keep(entry);
    }

    /// Reads in quick succession are one read.
    pub(crate) fn record_read(&mut self, pane_id: &str, from_pane_id: &str) {
        let now = now_ms();
        let repeated = self.reads.iter().any(|entry| {
            entry.pane_id == pane_id
                && entry.from_pane_id.as_deref() == Some(from_pane_id)
                && now.saturating_sub(entry.at_ms) < READ_BATCH_MS
        });
        if repeated || pane_id == from_pane_id {
            return;
        }
        self.next_seq += 1;
        self.reads.push_back(OrchestrationEntry {
            seq: self.next_seq,
            at_ms: now,
            kind: OrchestrationKind::Read,
            pane_id: pane_id.to_owned(),
            parent_pane_id: None,
            source: None,
            by: None,
            name: None,
            from_pane_id: Some(from_pane_id.to_owned()),
            text: None,
        });
        while self.reads.len() > MAX_READS {
            self.reads.pop_front();
        }
    }

    /// An agent edited the file at `path`, which is absolute. Kept in memory only and
    /// never batched, because each edit is a fact a client joins to a change on disk.
    pub(crate) fn record_edit(&mut self, pane_id: &str, path: &str) {
        self.next_seq += 1;
        self.edits.push_back(OrchestrationEntry {
            seq: self.next_seq,
            at_ms: now_ms(),
            kind: OrchestrationKind::Edited,
            pane_id: pane_id.to_owned(),
            parent_pane_id: None,
            source: None,
            by: None,
            name: None,
            from_pane_id: None,
            text: Some(path.to_owned()),
        });
        while self.edits.len() > MAX_EDITS {
            self.edits.pop_front();
        }
    }

    /// An agent asks for its window on `dir`, or with none to close it. Kept in memory
    /// only, beside the edits: it is about what the app shows now, not a step of the work.
    pub(crate) fn record_ide(&mut self, pane_id: &str, dir: Option<&str>) {
        self.next_seq += 1;
        self.edits.push_back(OrchestrationEntry {
            seq: self.next_seq,
            at_ms: now_ms(),
            kind: OrchestrationKind::Ide,
            pane_id: pane_id.to_owned(),
            parent_pane_id: None,
            source: None,
            by: None,
            name: None,
            from_pane_id: None,
            text: dir.map(str::to_owned),
        });
        while self.edits.len() > MAX_EDITS {
            self.edits.pop_front();
        }
    }

    /// Records a status only when it is a step of the work.
    pub(crate) fn record_status(
        &mut self,
        pane_id: &str,
        status: AgentStatus,
        name: Option<String>,
    ) {
        let previous = self.last_status.insert(pane_id.to_owned(), status);
        if previous == Some(status) {
            return;
        }
        let kind = match status {
            AgentStatus::Blocked => OrchestrationKind::Asked,
            AgentStatus::Working => OrchestrationKind::Working,
            AgentStatus::Idle | AgentStatus::Done
                if matches!(previous, Some(AgentStatus::Working | AgentStatus::Blocked)) =>
            {
                OrchestrationKind::Finished
            }
            AgentStatus::Idle | AgentStatus::Done | AgentStatus::Unknown => return,
        };
        self.record(kind, pane_id, None, name, None);
    }

    pub(crate) fn record_closed(&mut self, pane_id: &str) {
        self.last_status.remove(pane_id);
        let closed_before = self
            .entries
            .iter()
            .rev()
            .find(|entry| entry.pane_id == pane_id)
            .is_some_and(|entry| entry.kind == OrchestrationKind::Closed);
        if !closed_before {
            self.record(OrchestrationKind::Closed, pane_id, None, None, None);
        }
    }

    /// Entries after `after_seq`, oldest first, the newest `limit` of them.
    pub(crate) fn after(&self, after_seq: u64, limit: usize) -> Vec<OrchestrationEntry> {
        let mut found = self
            .entries
            .iter()
            .chain(&self.reads)
            .chain(&self.edits)
            .filter(|entry| entry.seq > after_seq)
            .collect::<Vec<_>>();
        found.sort_by_key(|entry| entry.seq);
        found[found.len().saturating_sub(limit)..]
            .iter()
            .map(|entry| (*entry).clone())
            .collect()
    }

    /// The pane whose agent made this one by a split.
    pub(crate) fn maker_of(&self, pane_id: &str) -> Option<&str> {
        self.made.get(pane_id)?.from_pane_id.as_deref()
    }

    /// A new pane was made by nobody until its split is recorded.
    pub(crate) fn forget_maker(&mut self, pane_id: &str) {
        self.made.remove(pane_id);
    }

    fn keep(&mut self, entry: OrchestrationEntry) {
        match entry.kind {
            OrchestrationKind::Spawned if entry.from_pane_id.is_some() => {
                self.made.insert(entry.pane_id.clone(), entry.clone());
            }
            OrchestrationKind::Spawned | OrchestrationKind::Closed => {
                self.made.remove(&entry.pane_id);
            }
            _ => {}
        }
        self.entries.push_back(entry);
        while self.entries.len() > MAX_ENTRIES {
            self.entries.pop_front();
        }
    }

    fn append(&mut self, entry: &OrchestrationEntry) {
        let Some(path) = self.file.clone() else {
            return;
        };
        if self.file_lines >= MAX_FILE_LINES {
            self.rewrite();
        }
        let written = serde_json::to_string(entry)
            .map_err(io::Error::other)
            .and_then(|line| {
                let mut file = private_file(&path, true)?;
                file.write_all(format!("{line}\n").as_bytes())
            });
        match written {
            Ok(()) => self.file_lines += 1,
            Err(err) => tracing::warn!(err = %err, "orchestration journal not written"),
        }
    }

    fn rewrite(&mut self) {
        let Some(path) = self.file.clone() else {
            return;
        };
        let temp = path.with_extension("jsonl.tmp");
        let result = (|| -> io::Result<()> {
            let _ = std::fs::remove_file(&temp);
            let mut file = private_file(&temp, false)?;
            let first = self.entries.front().map_or(u64::MAX, |entry| entry.seq);
            let mut made: Vec<_> = self.made.values().filter(|made| made.seq < first).collect();
            made.sort_by_key(|made| made.seq);
            for entry in made.into_iter().chain(&self.entries) {
                let line = serde_json::to_string(entry).map_err(io::Error::other)?;
                file.write_all(format!("{line}\n").as_bytes())?;
            }
            std::fs::rename(&temp, &path)
        })();
        match result {
            Ok(()) => self.file_lines = self.entries.len(),
            Err(err) => tracing::warn!(err = %err, "orchestration journal not compacted"),
        }
    }
}

fn private_file(path: &Path, append: bool) -> io::Result<std::fs::File> {
    let mut options = std::fs::OpenOptions::new();
    options.create(true).write(true).append(append);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt as _;
        options.mode(0o600);
    }
    options.open(path)
}

/// The length of the end of a screen that a step has room for.
fn tail(screen: &str) -> usize {
    let mut start = screen.len().saturating_sub(MAX_TEXT_BYTES / 2);
    while !screen.is_char_boundary(start) {
        start += 1;
    }
    screen.len() - start
}

/// Text as it is kept: without secrets, and not longer than it may be. What a person
/// wrote goes out as it is, only the record of it is masked.
fn kept(text: &str) -> String {
    cut(&crate::secrets::masked(window(text)))
}

/// More than is kept, so what is cut off is no half of a secret that is kept.
fn window(text: &str) -> &str {
    let mut end = text.len().min(MAX_TEXT_BYTES * 8);
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    &text[..end]
}

fn cut(text: &str) -> String {
    if text.len() <= MAX_TEXT_BYTES {
        return text.to_owned();
    }
    let mut end = MAX_TEXT_BYTES;
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    text[..end].to_owned()
}

fn now_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |elapsed| elapsed.as_millis() as u64)
}

#[cfg(test)]
mod tests {
    const TRUST: &str = include_str!("../tests/fixtures/claude-screens/folder-trust.txt");

    /// Claude Code's folder trust question has no numbers: a digit did nothing there,
    /// so master had to send Down and Enter by hand (Dec 2).
    #[test]
    fn an_answer_to_a_menu_without_numbers_moves_by_arrows_and_takes_the_row() {
        assert_eq!(super::answer_keys(TRUST, 1).unwrap(), ["Enter"]);
        assert_eq!(super::answer_keys(TRUST, 2).unwrap(), ["Down", "Enter"]);
        assert!(super::answer_keys(TRUST, 3).is_err());
        let lower = TRUST.replace(" \u{276f} No, exit\n   Yes", "   No, exit\n \u{276f} Yes");
        assert_eq!(super::answer_keys(&lower, 1).unwrap(), ["Up", "Enter"]);
    }

    /// A numbered menu still takes the digit, as Claude Code's permission questions do.
    #[test]
    fn an_answer_to_a_numbered_menu_is_its_digit() {
        let screen = " Do you want to proceed?\n \u{276f} 1. Yes\n   2. Yes, and don't ask again\n   3. No\n";
        assert_eq!(super::answer_keys(screen, 2).unwrap(), ["2"]);
        assert_eq!(super::answer_keys("no menu here", 3).unwrap(), ["3"]);
    }

    use super::*;

    fn temp_dir(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "orchestrator-journal-{name}-{}",
            std::process::id()
        ));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn kinds(journal: &Journal) -> Vec<OrchestrationKind> {
        journal
            .after(0, 100)
            .iter()
            .map(|entry| entry.kind)
            .collect()
    }

    #[test]
    fn a_need_holds_no_text_of_the_agent() {
        let text = need_prompt("w1:p2", Some("tests"), &screen_fingerprint("1. Yes"));
        assert!(text.contains("w1:p2") && !text.contains("Yes") && !text.contains('\n'));
        assert_ne!(screen_fingerprint("a"), screen_fingerprint("b"));
    }

    #[test]
    fn reads_are_batched_ordered_and_never_written() {
        let dir = temp_dir("reads");
        let mut journal = Journal::open(&dir);
        journal.record_read("w1:p2", "w1:p1");
        journal.record_read("w1:p2", "w1:p1");
        journal.record_read("w1:p1", "w1:p1");
        journal.record_from(
            OrchestrationKind::Prompted,
            "w1:p2",
            None,
            None,
            Some("go"),
            Some("w1:p3".into()),
        );
        journal.record_read("w1:p3", "w1:p2");
        let entries = journal.after(0, 10);
        assert_eq!(
            entries.iter().map(|e| e.kind).collect::<Vec<_>>(),
            [
                OrchestrationKind::Read,
                OrchestrationKind::Prompted,
                OrchestrationKind::Read
            ]
        );
        assert_eq!(entries[1].from_pane_id.as_deref(), Some("w1:p3"));
        let file = std::fs::read_to_string(dir.join(FILE_NAME)).unwrap();
        assert_eq!(file.lines().count(), 1);
    }

    #[test]
    fn edits_are_ordered_with_the_rest_capped_and_never_written() {
        let dir = temp_dir("edits");
        let mut journal = Journal::open(&dir);
        journal.record_edit("w1:p2", "/abs/first.rs");
        journal.record_from(
            OrchestrationKind::Prompted,
            "w1:p2",
            None,
            None,
            Some("go"),
            None,
        );
        for n in 0..(MAX_EDITS + 10) {
            journal.record_edit("w1:p2", &format!("/abs/{n}.rs"));
        }
        let entries = journal.after(0, 10_000);
        let edits: Vec<_> = entries
            .iter()
            .filter(|entry| entry.kind == OrchestrationKind::Edited)
            .collect();
        assert_eq!(
            edits.len(),
            MAX_EDITS,
            "edits are capped at {MAX_EDITS}, got {}",
            edits.len()
        );
        assert!(
            edits
                .iter()
                .all(|entry| entry.text.as_deref() != Some("/abs/first.rs")),
            "the oldest edit is the one that went"
        );
        assert!(
            entries
                .iter()
                .any(|entry| entry.kind == OrchestrationKind::Prompted),
            "edits never push a step of the work out"
        );
        assert!(
            entries.windows(2).all(|pair| pair[0].seq < pair[1].seq),
            "seq is ordered across kinds"
        );
        let file = std::fs::read_to_string(dir.join(FILE_NAME)).unwrap();
        assert_eq!(file.lines().count(), 1, "only the prompt reached the file");
    }

    #[test]
    fn a_window_asked_for_is_kept_in_memory_with_its_directory_and_closing_has_none() {
        let dir = temp_dir("ide");
        let mut journal = Journal::open(&dir);
        journal.record_ide("w1:p2", Some("/code/shop-lane"));
        journal.record_ide("w1:p2", None);
        let entries = journal.after(0, 100);
        let asked: Vec<_> = entries
            .iter()
            .filter(|entry| entry.kind == OrchestrationKind::Ide)
            .collect();
        assert_eq!(asked.len(), 2);
        assert_eq!(asked[0].pane_id, "w1:p2");
        assert_eq!(asked[0].text.as_deref(), Some("/code/shop-lane"));
        assert_eq!(asked[1].text, None, "closing names no directory");
        assert!(asked[0].seq < asked[1].seq);
        assert_eq!(
            serde_json::to_string(&OrchestrationKind::Ide).unwrap(),
            "\"ide\""
        );
        assert!(
            !dir.join(FILE_NAME).exists()
                || std::fs::read_to_string(dir.join(FILE_NAME))
                    .unwrap()
                    .is_empty(),
            "nothing of it reaches the file"
        );
    }

    #[test]
    fn the_edited_kind_is_serialized_as_edited_and_an_older_client_reads_other() {
        assert_eq!(
            serde_json::to_string(&OrchestrationKind::Edited).unwrap(),
            "\"edited\""
        );
        // A client of before this kind existed has `Other` for what it does not know.
        let entry: OrchestrationEntry = serde_json::from_str(
            r#"{"seq":1,"at_ms":2,"kind":"from_a_newer_version","pane_id":"w1:p1"}"#,
        )
        .unwrap();
        assert_eq!(entry.kind, OrchestrationKind::Other);
        let edited: OrchestrationEntry = serde_json::from_str(
            r#"{"seq":1,"at_ms":2,"kind":"edited","pane_id":"w1:p1","text":"/a/b.rs"}"#,
        )
        .unwrap();
        assert_eq!(edited.kind, OrchestrationKind::Edited);
    }

    #[test]
    fn statuses_become_steps_once() {
        let mut journal = Journal::default();
        for status in [
            AgentStatus::Idle,
            AgentStatus::Working,
            AgentStatus::Working,
            AgentStatus::Blocked,
            AgentStatus::Unknown,
            AgentStatus::Working,
            AgentStatus::Done,
            AgentStatus::Idle,
        ] {
            journal.record_status("w1:p2", status, None);
        }
        use OrchestrationKind::*;
        assert_eq!(kinds(&journal), [Working, Asked, Working, Finished]);
    }

    #[test]
    fn a_closed_pane_is_recorded_once() {
        let mut journal = Journal::default();
        journal.record_closed("w1:p2");
        journal.record_closed("w1:p2");
        assert_eq!(kinds(&journal), [OrchestrationKind::Closed]);
    }

    #[test]
    fn the_journal_survives_a_restart_and_a_torn_line() {
        let dir = temp_dir("restart");
        let mut journal = Journal::open(&dir);
        journal.record(
            OrchestrationKind::Spawned,
            "w1:p2",
            Some("w1:p1".into()),
            None,
            None,
        );
        journal.record(OrchestrationKind::Prompted, "w1:p2", None, None, Some("go"));
        let path = dir.join(FILE_NAME);
        let mut text = std::fs::read_to_string(&path).unwrap();
        text.push_str("{\"seq\": 3, \"at");
        std::fs::write(&path, text).unwrap();

        let mut journal = Journal::open(&dir);
        journal.record_closed("w1:p2");
        let seqs = Journal::open(&dir)
            .after(0, 100)
            .iter()
            .map(|entry| entry.seq)
            .collect::<Vec<_>>();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt as _;
            let mode = std::fs::metadata(&path).unwrap().permissions().mode();
            assert_eq!(mode & 0o077, 0);
        }
        std::fs::remove_dir_all(&dir).unwrap();
        assert_eq!(seqs.len(), 3);
        assert_eq!(seqs[1], seqs[0] + 1, "by one within a run");
        assert!(seqs[2] > seqs[1], "never back over a restart");
    }

    /// No text of a secret is on disk, whichever step it came with and however long
    /// what stands before and behind it is.
    #[test]
    fn what_is_kept_is_masked_before_it_is_cut() {
        const SECRET: &str = "sk-abcdefghijklmnop1234QRST";
        let dir = temp_dir("masked");
        let on_disk = || std::fs::read_to_string(dir.join(FILE_NAME)).unwrap();
        // As a runtime of before wrote it.
        let old = OrchestrationEntry {
            seq: 1,
            at_ms: 1,
            kind: OrchestrationKind::Prompted,
            pane_id: "w1:p2".into(),
            parent_pane_id: None,
            source: None,
            by: None,
            name: None,
            from_pane_id: None,
            text: Some(format!("old {SECRET} old")),
        };
        let line = serde_json::to_string(&old).unwrap();
        std::fs::write(dir.join(FILE_NAME), format!("{line}\n")).unwrap();
        let mut journal = Journal::open(&dir);
        assert!(!on_disk().contains("sk-abc"), "{}", on_disk());
        assert!(on_disk().contains("old ⟦secret 1⟧ old"));

        for length in (0..MAX_TEXT_BYTES + 40).step_by(97) {
            let text = format!("{} {SECRET} tail", "x".repeat(length));
            for kind in [OrchestrationKind::Prompted, OrchestrationKind::Progress] {
                journal.record(kind, "w1:p2", None, None, Some(&text));
            }
        }
        // Wherever the end of the screen is cut, in the name, the sign or the value.
        for behind in 0..MAX_TEXT_BYTES / 2 + 60 {
            if !(MAX_TEXT_BYTES / 2 - 60..).contains(&behind) && behind % 131 != 0 {
                continue;
            }
            let screen = format!(
                "{} password: {SECRET}\n{}",
                "a".repeat(50),
                "b".repeat(behind)
            );
            let answer = Answer {
                what: format!("{}{SECRET}", "y ".repeat(behind % 110)),
                source: AnswerSource::Unknown,
                from_pane_id: None,
                by: None,
            };
            journal.record_answer("w1:p2", answer, &screen);
        }
        let kept = on_disk();
        for part in ["sk-abc", "abcdef", "ghijkl", "mnop12", "34QRST"] {
            assert!(!kept.contains(part), "{part}");
        }
        assert!(journal.after(0, 5000).iter().all(|entry| {
            entry
                .text
                .as_ref()
                .is_none_or(|text| text.len() <= MAX_TEXT_BYTES)
        }));
        std::fs::remove_dir_all(&dir).unwrap();
    }

    /// What a client asks after a start is what came since the last it saw.
    #[test]
    fn no_number_is_given_twice() {
        const HOUR: u64 = 3_600_000;
        let now = now_ms();
        // Clocks of the next start: later, the same, set back, and from before all.
        for (what, then) in [
            ("a restart", now + HOUR),
            ("at once", now),
            ("a clock set back", now - 500 * HOUR),
            ("no clock at all", 0),
        ] {
            let dir = temp_dir("twice");
            let mut journal = Journal::open_at(&dir, now);
            journal.record(OrchestrationKind::Prompted, "w1:p2", None, None, Some("go"));
            let copy = std::fs::read(dir.join(FILE_NAME)).unwrap();
            for n in 0..900 {
                journal.record_read(&format!("w1:p{n}"), "w1:p1");
            }
            journal.record(OrchestrationKind::Prompted, "w1:p3", None, None, Some("go"));
            journal.record_read("w1:p5000", "w1:p1");
            let seen = journal.after(0, 5000).last().unwrap().seq;
            drop(journal);

            let told = |journal: &mut Journal| {
                journal.record(OrchestrationKind::Asked, "w1:p2", None, None, None);
                journal.after(seen, 5000).len()
            };
            assert_eq!(told(&mut Journal::open_at(&dir, then)), 1, "{what}");
            // And again.
            assert_eq!(told(&mut Journal::open_at(&dir, then)), 2, "{what}");
            // An older copy of the state put back.
            std::fs::write(dir.join(FILE_NAME), copy).unwrap();
            assert_eq!(told(&mut Journal::open_at(&dir, then)), 1, "{what}, a copy");
            // The state of a runtime of before, with numbers from 1.
            std::fs::remove_file(dir.join(FILE_NAME)).unwrap();
            let mut old = Journal::open_at(&dir, 0);
            for _ in 0..5 {
                old.record(OrchestrationKind::Prompted, "w1:p2", None, None, None);
            }
            for n in 0..60 {
                old.record_read(&format!("w1:p{n}"), "w1:p1");
            }
            let seen = old.after(0, 5000).last().unwrap().seq;
            let mut new = Journal::open_at(&dir, then);
            new.record(OrchestrationKind::Asked, "w1:p2", None, None, None);
            assert_eq!(new.after(seen, 5000).len(), 1, "{what}, an upgrade");
            std::fs::remove_dir_all(&dir).unwrap();
        }
    }

    #[test]
    fn the_file_and_the_memory_stay_bounded() {
        let dir = temp_dir("bounded");
        let mut journal = Journal::open(&dir);
        for _ in 0..MAX_FILE_LINES + 10 {
            journal.record(OrchestrationKind::Prompted, "w1:p2", None, None, Some("x"));
        }
        let lines = std::fs::read_to_string(dir.join(FILE_NAME))
            .unwrap()
            .lines()
            .count();
        std::fs::remove_dir_all(&dir).unwrap();
        assert_eq!(journal.entries.len(), MAX_ENTRIES);
        assert!(lines <= MAX_FILE_LINES, "{lines}");
    }

    #[test]
    fn who_made_a_pane_is_known_however_long_ago_and_not_of_one_that_is_gone() {
        let dir = temp_dir("made");
        let mut journal = Journal::open(&dir);
        let spawned = |journal: &mut Journal, pane: &str, from: Option<&str>| {
            journal.record_from(
                OrchestrationKind::Spawned,
                pane,
                Some("w1:p1".into()),
                None,
                None,
                from.map(str::to_owned),
            );
        };
        spawned(&mut journal, "w1:p2", Some("w1:p7"));
        spawned(&mut journal, "w1:p3", Some("w1:p7"));
        spawned(&mut journal, "w1:p4", None);
        journal.record_closed("w1:p3");
        for _ in 0..MAX_FILE_LINES * 2 {
            journal.record(OrchestrationKind::Prompted, "w1:p9", None, None, None);
        }
        for journal in [journal, Journal::open(&dir)] {
            assert_eq!(journal.maker_of("w1:p2"), Some("w1:p7"));
            assert_eq!(journal.maker_of("w1:p3"), None, "closed");
            assert_eq!(journal.maker_of("w1:p4"), None, "by the person");
        }
        // A pane of that id is made anew, by the person.
        let mut journal = Journal::open(&dir);
        spawned(&mut journal, "w1:p2", None);
        assert_eq!(Journal::open(&dir).maker_of("w1:p2"), None);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn history_is_paged_and_long_text_is_cut_at_a_character() {
        let mut journal = Journal::default();
        let long = "ä".repeat(MAX_TEXT_BYTES);
        for _ in 0..3 {
            journal.record(OrchestrationKind::Prompted, "p", None, None, Some(&long));
        }
        let newest = journal.after(1, 1);
        assert_eq!((newest.len(), newest[0].seq), (1, 3));
        assert!(newest[0].text.as_ref().unwrap().len() <= MAX_TEXT_BYTES);
    }
}
