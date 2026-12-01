//! What each agent was asked to do and how far it is. The runtime keeps it, so it
//! outlives sessions, compaction and restarts, and wakes an agent that stands still
//! with work left.

use std::collections::HashMap;
use std::io::{self, Write as _};
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::api::schema::{
    AgentProgress, AgentProgressParams, AgentStatus, TaskChange, TaskInfo, TaskNote,
    TaskOpenParams, TaskWait,
};

const FILE_NAME: &str = "tasks.json";
const CLOSED_FILE_NAME: &str = "tasks-closed.jsonl";
const MAX_TEXT_BYTES: usize = 4 * 1024;
const MAX_NOTES: usize = 50;
const MAX_ASSIGNMENTS: usize = 200;
const MAX_TASKS: usize = 500;
/// An agent that just ended its turn may start its next by itself.
fn grace_ms() -> u64 {
    // For tests on a real runtime.
    #[cfg(debug_assertions)]
    if let Ok(Ok(grace)) = std::env::var("ORCHESTRATOR_RT_TASK_GRACE_MS").map(|text| text.parse()) {
        return grace;
    }
    60_000
}

pub(crate) const WAKE_EVERY_MS: u64 = 20 * 60_000;
pub(crate) const MAX_WAKES: u32 = 6;
/// A number that has not moved for this long while the agent works says so.
pub(crate) const STALE_PROGRESS_MS: u64 = 15 * 60_000;

/// A live agent, as the runtime sees it now.
#[derive(Debug, Clone)]
pub(crate) struct Seen {
    pub(crate) agent: String,
    pub(crate) pane_id: String,
    pub(crate) status: AgentStatus,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum Act {
    /// A prompt to the agent that stands.
    Wake {
        agent: String,
        pane_id: String,
        text: String,
    },
    /// A prompt to the orchestrator.
    Tell { key: String, text: String },
    /// A notification to the person, after all wakes.
    Notify { agent: String, body: String },
}

#[derive(Debug, PartialEq, Eq)]
pub(crate) struct Refusal(pub(crate) &'static str, pub(crate) String);

fn refuse<T>(code: &'static str, text: impl Into<String>) -> Result<T, Refusal> {
    Err(Refusal(code, text.into()))
}

#[derive(Debug, Default, Serialize, Deserialize)]
#[serde(default)]
struct Stored {
    tasks: Vec<TaskInfo>,
    /// What the orchestrator was told, so a restart does not tell it again.
    told: HashMap<String, String>,
    /// The most an agent ever had done. Only more than that is progress.
    best: HashMap<String, u32>,
}

#[derive(Default)]
pub(crate) struct Book {
    stored: Stored,
    dir: Option<PathBuf>,
    /// Since when an agent stands or is gone. Not kept, so a restart waits again.
    standing: HashMap<String, u64>,
    gone: HashMap<String, u64>,
}

impl Book {
    /// `old_tasks` is the folder of the script that kept them before, read once.
    pub(crate) fn open(dir: &Path, old_tasks: Option<&Path>) -> Self {
        let path = dir.join(FILE_NAME);
        let mut book = Self {
            dir: Some(dir.to_owned()),
            ..Self::default()
        };
        match std::fs::read(&path) {
            Ok(bytes) => match serde_json::from_slice(&bytes) {
                Ok(stored) => book.stored = stored,
                Err(err) => {
                    // Never over what can not be read.
                    let kept = path.with_extension("json.unreadable");
                    let _ = std::fs::rename(&path, &kept);
                    tracing::warn!(%err, kept = %kept.display(), "tasks not readable, kept aside");
                }
            },
            Err(err) if err.kind() == io::ErrorKind::NotFound => {
                if let Some(old) = old_tasks {
                    book.stored.tasks = imported(old);
                    book.save();
                }
            }
            Err(err) => tracing::warn!(%err, "tasks not read"),
        }
        book
    }

    pub(crate) fn tasks(&self) -> &[TaskInfo] {
        &self.stored.tasks
    }

    pub(crate) fn get(&self, agent: &str) -> Option<&TaskInfo> {
        self.stored.tasks.iter().find(|task| task.agent == agent)
    }

    pub(crate) fn progress(&self, agent: &str) -> Option<&AgentProgress> {
        self.get(agent)?.progress.as_ref()
    }

    fn get_mut(&mut self, agent: &str) -> Option<&mut TaskInfo> {
        self.stored
            .tasks
            .iter_mut()
            .find(|task| task.agent == agent)
    }

    /// The agent says how far it is. Whatever it was woken for is answered by that.
    pub(crate) fn report(
        &mut self,
        agent: &str,
        pane_id: &str,
        params: AgentProgressParams,
        now: u64,
    ) -> Result<AgentProgress, Refusal> {
        if params.total == 0 || params.done > params.total {
            return refuse(
                "invalid_progress",
                "done can not be more than total, and total not 0",
            );
        }
        if params.assignments.len() > MAX_ASSIGNMENTS {
            return refuse("invalid_progress", "too many assignments");
        }
        let mut assignments = params.assignments;
        for assignment in &mut assignments {
            assignment.text = cut(&assignment.text);
        }
        let progress = AgentProgress {
            done: params.done,
            total: params.total,
            now: cut(&params.now),
            at_ms: now,
            assignments,
        };
        if self.get(agent).is_none() {
            if self.stored.tasks.len() >= MAX_TASKS {
                return refuse("too_many_tasks", "too many tasks are open");
            }
            self.stored.tasks.push(TaskInfo::reported(agent, now));
        }
        let moved = self.progress(agent).is_none_or(|last| {
            (last.done, last.total, &last.now) != (progress.done, progress.total, &progress.now)
        });
        let last = self.progress(agent).map_or(0, |last| last.done);
        let best = self.stored.best.entry(agent.to_owned()).or_insert(last);
        let further = progress.done > *best;
        *best = progress.done.max(*best);
        if let Some(task) = self.get_mut(agent) {
            task.pane_id = Some(pane_id.to_owned());
            task.progress = Some(progress.clone());
            // No words and no other numbers win more wakes, and nothing wins them sooner.
            if further {
                task.wakes = 0;
                task.notified = false;
            }
        }
        if moved {
            self.standing.remove(agent);
            self.stored.told.remove(agent);
        }
        self.save();
        Ok(progress)
    }

    pub(crate) fn open_task(
        &mut self,
        params: TaskOpenParams,
        parent: Option<String>,
        pane_id: Option<String>,
        now: u64,
    ) -> Result<TaskInfo, Refusal> {
        let agent = params.agent.trim().to_owned();
        if !is_name(&agent) {
            return refuse(
                "invalid_agent_name",
                format!("not an agent name: {agent:?}"),
            );
        }
        if params.goal.trim().is_empty() {
            return refuse("invalid_task", "a task needs a goal");
        }
        if self.get(&agent).is_some_and(|task| !task.reported_only()) {
            return refuse(
                "task_is_open",
                format!("{agent} already has an open task, close or drop it first"),
            );
        }
        let parent = params.parent.or(parent);
        if parent.as_deref() == Some(&agent) {
            return refuse("invalid_task", "an agent is not its own parent");
        }
        // What the agent already said stays.
        let before = self
            .stored
            .tasks
            .iter()
            .position(|task| task.agent == agent)
            .map(|at| self.stored.tasks.remove(at));
        if self.stored.tasks.len() >= MAX_TASKS {
            return refuse("too_many_tasks", "too many tasks are open");
        }
        let task = TaskInfo {
            goal: cut(&params.goal),
            done_when: params.done_when.as_deref().map(cut),
            brief: params.brief.as_deref().map(cut),
            parent,
            pane_id: pane_id.or_else(|| before.as_ref().and_then(|task| task.pane_id.clone())),
            progress: before.and_then(|task| task.progress),
            ..TaskInfo::reported(&agent, now)
        };
        self.stored.tasks.push(task.clone());
        self.save();
        Ok(task)
    }

    pub(crate) fn change(
        &mut self,
        agent: &str,
        change: TaskChange,
        now: u64,
    ) -> Result<TaskInfo, Refusal> {
        let Some(task) = self.get_mut(agent) else {
            return refuse("task_not_found", format!("no open task for {agent}"));
        };
        match change {
            TaskChange::Note { text } => {
                task.notes.push(TaskNote {
                    at_ms: now,
                    text: cut(&text),
                });
                let many = task.notes.len().saturating_sub(MAX_NOTES);
                task.notes.drain(..many);
            }
            TaskChange::Wait { minutes, what } => {
                if minutes == 0 || minutes > 24 * 60 {
                    return refuse("invalid_wait", "a wait is 1 to 1440 minutes");
                }
                task.wait = Some(TaskWait {
                    until_ms: now + u64::from(minutes) * 60_000,
                    what: cut(&what),
                });
            }
            TaskChange::Ask { question } => task.question = Some(cut(&question)),
            TaskChange::WaitUser { question } => task.waiting_for_user = Some(cut(&question)),
            TaskChange::Resume => {
                task.wait = None;
                task.question = None;
                task.waiting_for_user = None;
            }
        }
        let task = task.clone();
        self.standing.remove(agent);
        self.stored.told.remove(agent);
        self.save();
        Ok(task)
    }

    /// Why a task is not finished. Empty when it may be closed.
    pub(crate) fn not_finished(&self, agent: &str, status: Option<AgentStatus>) -> Vec<String> {
        let Some(task) = self.get(agent) else {
            return Vec::new();
        };
        let mut why = Vec::new();
        let children: Vec<&str> = self
            .stored
            .tasks
            .iter()
            .filter(|task| task.parent.as_deref() == Some(agent))
            .map(|task| task.agent.as_str())
            .collect();
        if !children.is_empty() {
            why.push(format!("its own agents are open: {}", children.join(", ")));
        }
        if task.waiting_for_user.is_some() {
            why.push("it waits for the user".into());
        }
        if task.question.is_some() {
            why.push("it has a question".into());
        }
        match &task.progress {
            None => why.push("it never reported n/m".into()),
            Some(progress) if progress.done < progress.total => {
                why.push(format!("progress is {}/{}", progress.done, progress.total));
            }
            Some(_) => {}
        }
        match status {
            Some(AgentStatus::Working) => why.push("it is working".into()),
            Some(AgentStatus::Blocked) => why.push("it is blocked".into()),
            Some(AgentStatus::Unknown) => why.push("its state is not known".into()),
            Some(AgentStatus::Idle | AgentStatus::Done) | None => {}
        }
        why
    }

    /// Files a task away. `finished` refuses what is not.
    pub(crate) fn close(
        &mut self,
        agent: &str,
        result: &str,
        finished: bool,
        status: Option<AgentStatus>,
        now: u64,
    ) -> Result<TaskInfo, Refusal> {
        if self.get(agent).is_none() {
            return refuse("task_not_found", format!("no open task for {agent}"));
        }
        if finished {
            let why = self.not_finished(agent, status);
            if !why.is_empty() {
                return refuse(
                    "task_not_finished",
                    format!("{agent} is not finished: {}", why.join("; ")),
                );
            }
        }
        let at = self
            .stored
            .tasks
            .iter()
            .position(|task| task.agent == agent);
        let Some(mut task) = at.map(|at| self.stored.tasks.remove(at)) else {
            return refuse("task_not_found", format!("no open task for {agent}"));
        };
        task.closed_ms = Some(now);
        task.result = Some(cut(result));
        self.file_away(&task);
        self.standing.remove(agent);
        self.gone.remove(agent);
        self.stored.told.remove(agent);
        self.stored.best.remove(agent);
        self.save();
        Ok(task)
    }

    /// A name moved with its agent.
    pub(crate) fn renamed(&mut self, old: &str, new: &str) {
        if old == new || self.get(new).is_some() {
            return;
        }
        let mut changed = false;
        for task in &mut self.stored.tasks {
            if task.agent == old {
                task.agent = new.to_owned();
                changed = true;
            }
            if task.parent.as_deref() == Some(old) {
                task.parent = Some(new.to_owned());
                changed = true;
            }
        }
        if changed {
            if let Some(best) = self.stored.best.remove(old) {
                self.stored.best.insert(new.to_owned(), best);
            }
            self.save();
        }
    }

    /// What must happen now. `did` says afterwards which of it did.
    pub(crate) fn due(&mut self, seen: &[Seen], now: u64) -> Vec<Act> {
        let mut acts = Vec::new();
        let mut dropped = Vec::new();
        for task in &self.stored.tasks {
            let name = &task.agent;
            let Some(live) = seen.iter().find(|live| live.agent == *name) else {
                self.standing.remove(name);
                let since = *self.gone.entry(name.clone()).or_insert(now);
                if now.saturating_sub(since) < grace_ms() {
                    continue;
                }
                if task.reported_only() {
                    dropped.push(name.clone());
                } else {
                    acts.extend(self.tell(
                        name,
                        "gone",
                        format!("{name} is gone and its task is open: {}", task.goal),
                    ));
                }
                continue;
            };
            self.gone.remove(name);
            if let Some(question) = &task.question {
                acts.extend(self.tell(name, question, format!("{name} asks you: {question}")));
                continue;
            }
            if !matches!(live.status, AgentStatus::Idle | AgentStatus::Done) {
                self.standing.remove(name);
                continue;
            }
            let held = task.waiting_for_user.is_some()
                || task.wait.as_ref().is_some_and(|wait| wait.until_ms > now);
            if held {
                self.standing.remove(name);
                continue;
            }
            let since = *self.standing.entry(name.clone()).or_insert(now);
            if now.saturating_sub(since) < grace_ms() {
                continue;
            }
            let Some(progress) = &task.progress else {
                continue;
            };
            if progress.done == progress.total {
                if !task.reported_only() {
                    acts.extend(self.tell(
                        name,
                        "done",
                        format!(
                            "{name} says it is done ({}/{}): {}. Check it and close its task.",
                            progress.done, progress.total, progress.now
                        ),
                    ));
                }
                continue;
            }
            if task
                .last_wake_ms
                .is_some_and(|last| now.saturating_sub(last) < WAKE_EVERY_MS)
            {
                continue;
            }
            if task.wakes < MAX_WAKES {
                acts.push(Act::Wake {
                    agent: name.clone(),
                    pane_id: live.pane_id.clone(),
                    text: wake_text(name, progress, task.wait.as_ref()),
                });
            } else if !task.notified {
                acts.push(Act::Notify {
                    agent: name.clone(),
                    body: format!(
                        "{}/{} and no sign of life: {}",
                        progress.done, progress.total, progress.now
                    ),
                });
            }
        }
        for name in dropped {
            self.stored.tasks.retain(|task| task.agent != name);
            self.gone.remove(&name);
            self.stored.best.remove(&name);
            self.save();
        }
        acts
    }

    fn tell(&self, agent: &str, about: &str, text: String) -> Option<Act> {
        let told = self.stored.told.get(agent).map(String::as_str);
        (told != Some(about)).then(|| Act::Tell {
            key: format!("{agent}\n{about}"),
            text: format!("[Orchestrator] {text}"),
        })
    }

    /// It was delivered, so it counts.
    pub(crate) fn did(&mut self, act: &Act, now: u64) {
        match act {
            Act::Wake { agent, .. } => {
                if let Some(task) = self.get_mut(agent) {
                    task.wakes += 1;
                    task.last_wake_ms = Some(now);
                }
            }
            Act::Notify { agent, .. } => {
                if let Some(task) = self.get_mut(agent) {
                    task.notified = true;
                }
            }
            Act::Tell { key, .. } => {
                if let Some((agent, about)) = key.split_once('\n') {
                    self.stored.told.insert(agent.to_owned(), about.to_owned());
                }
            }
        }
        self.save();
    }

    fn file_away(&self, task: &TaskInfo) {
        let Some(dir) = &self.dir else { return };
        let written = serde_json::to_string(task)
            .map_err(io::Error::other)
            .and_then(|line| {
                private(&dir.join(CLOSED_FILE_NAME), true)?
                    .write_all(format!("{line}\n").as_bytes())
            });
        if let Err(err) = written {
            tracing::warn!(%err, "closed task not written");
        }
    }

    fn save(&self) {
        let Some(dir) = &self.dir else { return };
        let path = dir.join(FILE_NAME);
        let temp = path.with_extension("json.tmp");
        let written = serde_json::to_vec_pretty(&self.stored)
            .map_err(io::Error::other)
            .and_then(|bytes| {
                let _ = std::fs::remove_file(&temp);
                let mut file = private(&temp, false)?;
                file.write_all(&bytes)?;
                file.sync_all()?;
                std::fs::rename(&temp, &path)
            });
        if let Err(err) = written {
            tracing::warn!(%err, "tasks not written");
        }
    }
}

fn wake_text(agent: &str, progress: &AgentProgress, wait: Option<&TaskWait>) -> String {
    let ran_out = match wait {
        Some(wait) => format!(" Your wait for {} ran out.", wait.what),
        None => String::new(),
    };
    format!(
        "[Orchestrator] Your progress is {}/{} and you stand still.{ran_out} Go on with the next part now. \
         If you wait for a job that runs by itself, keep a background command that wakes you and run \
         `orchestrator task wait {agent} <minutes> \"<what>\"`. If you need an answer, run \
         `orchestrator task ask {agent} \"<exact question and choices>\"`. If it is finished, report it \
         with `orchestrator progress`.",
        progress.done, progress.total
    )
}

pub(crate) fn is_name(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= 64
        && !name.starts_with(['-', '.'])
        && name
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | '.' | ':'))
}

fn private(path: &Path, append: bool) -> io::Result<std::fs::File> {
    let mut options = std::fs::OpenOptions::new();
    options.create(true).write(true).append(append);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt as _;
        options.mode(0o600);
    }
    options.open(path)
}

/// One line without control characters, of a length that fits a screen.
fn cut(text: &str) -> String {
    let text: String = text
        .chars()
        .map(|c| if c.is_control() { ' ' } else { c })
        .collect();
    let text = text.trim();
    let mut end = text.len().min(MAX_TEXT_BYTES);
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    text[..end].to_owned()
}

/// The tasks a script kept before the runtime did, with what their agents said.
fn imported(dir: &Path) -> Vec<TaskInfo> {
    #[derive(Deserialize)]
    struct Old {
        agent: String,
        goal: String,
        #[serde(default)]
        notes: Vec<String>,
        opened: f64,
        done_when: Option<String>,
        brief: Option<String>,
        parent: Option<String>,
        pane: Option<String>,
        question: Option<String>,
        waiting_for_user: Option<String>,
        wait: Option<OldWait>,
        #[serde(default)]
        adopted: bool,
    }
    #[derive(Deserialize)]
    struct OldWait {
        until: f64,
        what: String,
    }
    #[derive(Deserialize)]
    struct OldProgress {
        done: u32,
        total: u32,
        now: String,
        at: f64,
    }
    let ms = |seconds: f64| (seconds.max(0.0) * 1000.0) as u64;
    let Ok(entries) = std::fs::read_dir(dir) else {
        return Vec::new();
    };
    let mut tasks: Vec<TaskInfo> = entries
        .flatten()
        .filter(|entry| entry.path().extension().is_some_and(|kind| kind == "json"))
        .filter_map(|entry| {
            let old: Old = serde_json::from_slice(&std::fs::read(entry.path()).ok()?).ok()?;
            if !is_name(&old.agent) {
                return None;
            }
            let said = dir
                .with_file_name("progress")
                .join(format!("{}.json", old.agent));
            let progress = std::fs::read(said)
                .ok()
                .and_then(|bytes| serde_json::from_slice::<OldProgress>(&bytes).ok())
                // What it said before the task was opened is about another.
                .filter(|said| said.at >= old.opened || old.adopted)
                .filter(|said| said.total > 0 && said.done <= said.total)
                .map(|said| AgentProgress {
                    done: said.done,
                    total: said.total,
                    now: cut(&said.now),
                    at_ms: ms(said.at),
                    assignments: Vec::new(),
                });
            let opened = ms(old.opened);
            let skip = old.notes.len().saturating_sub(MAX_NOTES);
            Some(TaskInfo {
                goal: cut(&old.goal),
                done_when: old.done_when.as_deref().map(cut),
                brief: old.brief.as_deref().map(cut),
                parent: old.parent.filter(|name| is_name(name)),
                pane_id: old.pane,
                question: old.question.as_deref().map(cut),
                waiting_for_user: old.waiting_for_user.as_deref().map(cut),
                wait: old.wait.map(|wait| TaskWait {
                    until_ms: ms(wait.until),
                    what: cut(&wait.what),
                }),
                notes: old
                    .notes
                    .iter()
                    .skip(skip)
                    .map(|text| TaskNote {
                        at_ms: opened,
                        text: cut(text),
                    })
                    .collect(),
                progress,
                ..TaskInfo::reported(&old.agent, opened)
            })
        })
        .collect();
    tasks.sort_by(|a, b| (a.opened_ms, &a.agent).cmp(&(b.opened_ms, &b.agent)));
    tasks
}

#[cfg(test)]
mod tests;
