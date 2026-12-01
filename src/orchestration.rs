//! The journal of what master did with its agents: who was spawned from where,
//! what each was asked to do, and how it went. A client reads it through
//! `orchestration.history`. It holds prompts, so its file is private to the user.

use std::collections::{HashMap, VecDeque};
use std::io::{self, Write as _};
use std::path::{Path, PathBuf};

use crate::api::schema::{AgentStatus, OrchestrationEntry, OrchestrationKind};

const MAX_ENTRIES: usize = 2000;
/// Lines on disk before the file is rewritten with the entries still kept.
const MAX_FILE_LINES: usize = MAX_ENTRIES * 2;
const MAX_TEXT_BYTES: usize = 8 * 1024;
/// Reads are many and say little, so few are kept and none reach the disk.
const MAX_READS: usize = 64;
const READ_BATCH_MS: u64 = 2000;
const FILE_NAME: &str = "orchestration.jsonl";

/// Focus and mouse reports are not typing.
pub(crate) fn is_typing(bytes: &[u8]) -> bool {
    !matches!(
        bytes,
        [] | b"\x1b[I" | b"\x1b[O" | [0x1b, b'[', b'<', ..] | [0x1b, b'[', b'M', ..]
    )
}

/// Whether a draft may stand in a program's input after `bytes` were typed
/// into it. Errs on the side of a draft: only Enter and control C end one.
pub(crate) fn draft_after(draft: bool, bytes: &[u8]) -> bool {
    match bytes {
        [] => draft,
        // Focus and mouse reports are not typing.
        b"\x1b[I" | b"\x1b[O" => draft,
        [0x1b, b'[', b'<', ..] | [0x1b, b'[', b'M', ..] => draft,
        [0x03] | b"\x1b[99;5u" => false,
        b"\r" | b"\x1b[13u" => false,
        // A key press and its release in the kitty protocol.
        b"\x1b[13;1:3u" => draft,
        _ => true,
    }
}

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

#[derive(Default)]
pub(crate) struct Journal {
    entries: VecDeque<OrchestrationEntry>,
    reads: VecDeque<OrchestrationEntry>,
    next_seq: u64,
    last_status: HashMap<String, AgentStatus>,
    file: Option<PathBuf>,
    file_lines: usize,
    /// Agents that wait and whose question master was not told yet.
    pub(crate) needs: Vec<String>,
}

impl Journal {
    /// Continues the journal in `dir`. Lines it cannot read are skipped.
    pub(crate) fn open(dir: &Path) -> Self {
        let path = dir.join(FILE_NAME);
        let text = match std::fs::read(&path) {
            Ok(bytes) => String::from_utf8_lossy(&bytes).into_owned(),
            Err(_) => String::new(),
        };
        let mut journal = Self {
            file: Some(path),
            ..Self::default()
        };
        for line in text.lines() {
            journal.file_lines += 1;
            if let Ok(entry) = serde_json::from_str::<OrchestrationEntry>(line) {
                journal.next_seq = journal.next_seq.max(entry.seq);
                journal.keep(entry);
            }
        }
        // A crash can leave half a line behind. The next one starts clean.
        if !text.is_empty() && !text.ends_with('\n') {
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
        self.next_seq += 1;
        let entry = OrchestrationEntry {
            seq: self.next_seq,
            at_ms: now_ms(),
            kind,
            pane_id: pane_id.to_owned(),
            parent_pane_id,
            name,
            from_pane_id,
            text: text.map(cut),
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
            name: None,
            from_pane_id: Some(from_pane_id.to_owned()),
            text: None,
        });
        while self.reads.len() > MAX_READS {
            self.reads.pop_front();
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
            .filter(|entry| entry.seq > after_seq)
            .collect::<Vec<_>>();
        found.sort_by_key(|entry| entry.seq);
        found[found.len().saturating_sub(limit)..]
            .iter()
            .map(|entry| (*entry).clone())
            .collect()
    }

    fn keep(&mut self, entry: OrchestrationEntry) {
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
            for entry in &self.entries {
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
    fn a_draft_ends_with_enter_and_not_before() {
        let after = |keys: &[&[u8]]| keys.iter().fold(false, |d, k| draft_after(d, k));
        assert!(!after(&[]));
        assert!(after(&[b"h", b"i"]));
        assert!(!after(&[b"h", b"i", b"\r"]));
        assert!(after(&[b"h", b"\x1b\r"]), "a new line is not a send");
        assert!(after(&[b"\x1b[A"]), "a recalled message is a draft");
        assert!(after(&[b"\x1b[200~two\r\x1b[201~"]));
        assert!(!after(&[b"x", b"\x03"]));
        assert!(!after(&[b"\x1b[I", b"\x1b[<0;1;1M"]));
        assert!(after(&[b"x", b"\x1b[O"]));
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
        assert_eq!(seqs, [1, 2, 3]);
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
