//! The calls about progress and tasks, and the waking of agents that stand still.

use std::time::{Duration, Instant};

use crate::api::schema::{
    AgentIdeParams, AgentProgressParams, AgentPromptParams, OrchestrationKind, ResponseResult, Role, TaskChange,
    TaskCloseParams, TaskOpenParams, TaskUpdateParams,
};
use crate::app::App;
use crate::tasks::{Act, Refusal, Seen};

use super::responses::{encode_error, encode_success};

/// How often the book is looked at while a task is open.
const LOOK_EVERY: Duration = Duration::from_secs(5);
/// How often the tasks of the scripts of before are.
const TAKE_OVER_EVERY: Duration = Duration::from_secs(60);

/// Who asks, as the kernel knows it.
#[derive(PartialEq)]
enum Caller {
    Orchestrator,
    /// Its name, or its pane while it has none, and its pane.
    Agent(String, String),
    /// The person's own shell, in no pane.
    Person,
    /// In no pane, and nothing says that a person started it. Reads and notes.
    Nobody,
}

impl App {
    fn caller_of(&self, seen: &crate::peer::Seen) -> Caller {
        let Some(pane) = self.pane_of_seen(seen) else {
            return match self.is_person(Some(seen)) {
                true => Caller::Person,
                false => Caller::Nobody,
            };
        };
        if self.is_master(&pane) {
            return Caller::Orchestrator;
        }
        Caller::Agent(self.agent_key(&pane), pane)
    }

    /// The opener and the sender. What is asked must be allowed to each.
    fn task_callers(&self, peer: &Option<crate::peer::Peer>) -> Vec<Caller> {
        match peer {
            Some(peer) => peer.each().map(|seen| self.caller_of(seen)).collect(),
            // No kernel names a process there.
            None if cfg!(not(unix)) => vec![Caller::Person],
            None => vec![Caller::Nobody],
        }
    }

    /// Who asks, when there is only one answer to that.
    fn task_caller(&self, peer: &Option<crate::peer::Peer>) -> Option<Caller> {
        let mut callers = self.task_callers(peer).into_iter();
        let first = callers.next()?;
        callers.all(|caller| caller == first).then_some(first)
    }

    /// An agent's name, or its pane while it has none.
    fn agent_key(&self, public_pane: &str) -> String {
        self.agent_name_for_public_pane(public_pane)
            .unwrap_or_else(|| public_pane.to_owned())
    }

    fn live_agents(&self) -> Vec<Seen> {
        let masters = self.master_public_panes();
        self.collect_agent_infos_light()
            .into_iter()
            .filter(|info| !masters.contains(&info.pane_id))
            .map(|info| Seen {
                agent: info.name.unwrap_or_else(|| info.pane_id.clone()),
                pane_id: info.pane_id,
                status: info.agent_status,
            })
            .collect()
    }

    /// The master that hears of a task: the one of its agent's own project, and
    /// the home master for an agent that is gone. The key begins with the agent.
    fn master_of_told(&self, key: &str) -> Option<String> {
        let agent = key.split('\n').next().unwrap_or_default();
        let pane = self
            .live_agent(agent)
            .map(|live| live.pane_id)
            .or_else(|| self.tasks.get(agent).and_then(|task| task.pane_id.clone()));
        pane.and_then(|pane| self.master_of(&pane))
            .or_else(|| self.master_public_pane())
    }

    fn live_agent(&self, agent: &str) -> Option<Seen> {
        self.live_agents()
            .into_iter()
            .find(|live| live.agent == agent)
    }

    pub(super) fn handle_agent_progress(
        &mut self,
        id: String,
        params: AgentProgressParams,
    ) -> String {
        let Some(pane) = self.pane_of_process(&params.caller_pid) else {
            return encode_error(
                id,
                "not_an_agent",
                "progress is reported from inside an agent's pane",
            );
        };
        let agent = self.agent_key(&pane);
        match self.tasks.report(&agent, &pane, params, now_ms()) {
            Ok(progress) => {
                self.orchestration.record(
                    OrchestrationKind::Progress,
                    &pane,
                    None,
                    Some(agent.clone()),
                    Some(&format!(
                        "{}/{} {}",
                        progress.done, progress.total, progress.now
                    )),
                );
                if let Some((ws_idx, pane_id)) = self.parse_pane_id(&pane) {
                    self.emit_pane_updated(ws_idx, pane_id);
                }
                encode_success(id, ResponseResult::AgentProgress { agent, progress })
            }
            Err(refusal) => refused(id, refusal),
        }
    }

    /// `ide open` and `ide close`: the app shows or closes the window of an agent. An
    /// agent asks for its own, and its parent, the orchestrator and the person for it.
    pub(super) fn handle_agent_ide(&mut self, id: String, params: AgentIdeParams) -> String {
        let pane = match &params.agent {
            Some(agent) => {
                let Some(live) = self.live_agent(agent) else {
                    return encode_error(id, "no_such_agent", &format!("no agent {agent} runs"));
                };
                let mut callers = self.task_callers(&params.caller_pid).into_iter();
                let allowed = callers.all(|caller| match caller {
                    Caller::Orchestrator | Caller::Person => true,
                    Caller::Agent(_, pane) => pane == live.pane_id || self.is_parent(&pane, agent),
                    Caller::Nobody => false,
                });
                if !allowed {
                    return not_yours(id, agent);
                }
                live.pane_id
            }
            None => match self.pane_of_process(&params.caller_pid) {
                Some(pane) => pane,
                None => {
                    return encode_error(
                        id,
                        "not_an_agent",
                        "a window is asked for from inside an agent's pane, or with --agent",
                    )
                }
            },
        };
        let dir = match (params.close, params.dir.as_deref()) {
            (true, _) => None,
            (false, Some(dir)) if !dir.is_empty() => Some(dir),
            (false, _) => Some("."),
        };
        self.show_ide(&pane, dir);
        encode_success(id, ResponseResult::Ok {})
    }

    /// Tells the clients that an agent's window is asked for, or to be closed.
    fn show_ide(&mut self, pane: &str, dir: Option<&str>) {
        self.orchestration.record_ide(pane, dir);
        if let Some((ws_idx, pane_id)) = self.parse_pane_id(pane) {
            self.emit_pane_updated(ws_idx, pane_id);
        }
    }

    pub(super) fn handle_agent_role(
        &mut self,
        id: String,
        params: crate::api::schema::AgentRoleParams,
    ) -> String {
        if params.rules && params.pid.is_some() {
            return encode_error(id, "invalid_params", "rules are for the caller itself");
        }
        if params.rules {
            if let Some(pane) = self.pane_of_process(&params.caller_pid) {
                self.ruled_panes.insert(pane);
            }
        }
        let asked = match params.pid {
            Some(pid) => crate::peer::Peer::of(pid),
            None => params.caller_pid,
        };
        let (role, agent) = match self.task_caller(&asked) {
            Some(Caller::Orchestrator) => (Role::Orchestrator, None),
            Some(Caller::Agent(agent, _)) => (Role::Agent, Some(agent)),
            Some(Caller::Person | Caller::Nobody) | None => (Role::Outside, None),
        };
        // Only a project's own master is told its project.
        let project = (role == Role::Orchestrator)
            .then(|| self.pane_of_process(&asked))
            .flatten()
            .and_then(|pane| self.project_of_master(&pane));
        encode_success(
            id,
            ResponseResult::AgentRole {
                role,
                agent,
                project,
            },
        )
    }

    /// An agent with a task that did not get the rules when it started, because its
    /// program has no such hook, is told of them with its first prompt.
    pub(super) fn with_rules(&mut self, mut params: AgentPromptParams) -> AgentPromptParams {
        let Ok(target) = self.resolve_agent_target(&params.target) else {
            return params;
        };
        let Some(pane) = self.public_pane_id(target.ws_idx, target.pane_id) else {
            return params;
        };
        let has_task = self
            .tasks
            .get(&self.agent_key(&pane))
            .is_some_and(|task| !task.reported_only());
        if has_task && !params.text.is_empty() && self.ruled_panes.insert(pane) {
            params.text = format!(
                "[Orchestrator] You are an agent in the orchestrator's runtime. Run `orchestrator rules` \
                 before you start, and follow them.\n\n{}",
                params.text
            );
        }
        params
    }

    pub(super) fn handle_task_list(&self, id: String) -> String {
        encode_success(
            id,
            ResponseResult::TaskList {
                tasks: self.tasks.tasks().to_vec(),
            },
        )
    }

    pub(super) fn handle_task_open(&mut self, id: String, mut params: TaskOpenParams) -> String {
        let live = self.live_agent(&params.agent);
        let parent = match self.task_caller(&params.caller_pid) {
            // For an agent whose pane it made, and as its parent, whatever it says.
            Some(Caller::Agent(agent, pane)) => {
                let made = live
                    .as_ref()
                    .is_some_and(|live| self.made_by(&live.pane_id, &pane));
                if !made || params.parent.as_ref().is_some_and(|said| *said != agent) {
                    return not_yours(id, &params.agent);
                }
                params.parent = None;
                Some(agent)
            }
            Some(Caller::Orchestrator | Caller::Person) => None,
            Some(Caller::Nobody) | None => return not_yours(id, &params.agent),
        };
        let pane = live.map(|live| live.pane_id);
        let ide = params.ide.take();
        match self.tasks.open_task(params, parent, pane.clone(), now_ms()) {
            Ok(task) => {
                if let (Some(pane), Some(dir)) = (pane, ide) {
                    self.show_ide(&pane, Some(if dir.is_empty() { "." } else { &dir }));
                }
                encode_success(id, ResponseResult::TaskInfo { task })
            }
            Err(refusal) => refused(id, refusal),
        }
    }

    pub(super) fn handle_task_update(&mut self, id: String, params: TaskUpdateParams) -> String {
        let callers = self.task_callers(&params.caller_pid);
        let answers = matches!(params.change, TaskChange::Resume)
            && !callers
                .iter()
                .any(|caller| matches!(caller, Caller::Agent(agent, _) if *agent == params.agent));
        let allowed = callers.into_iter().all(|caller| match caller {
            Caller::Orchestrator | Caller::Person => true,
            Caller::Nobody => matches!(params.change, TaskChange::Note { .. }),
            // An agent never says for itself that the user was asked.
            Caller::Agent(agent, pane) => {
                let own = agent == params.agent;
                let parent = self.is_parent(&pane, &params.agent);
                parent || (own && !matches!(params.change, TaskChange::WaitUser { .. }))
            }
        });
        if !allowed {
            return not_yours(id, &params.agent);
        }
        if answers {
            self.tasks.was_answered(&params.agent);
        }
        match self.tasks.change(&params.agent, params.change, now_ms()) {
            Ok(task) => encode_success(id, ResponseResult::TaskInfo { task }),
            Err(refusal) => refused(id, refusal),
        }
    }

    /// Whether the agent in `pane` made the pane of `agent`. The journal knows, and
    /// nothing that a task says counts.
    fn is_parent(&self, pane: &str, agent: &str) -> bool {
        let theirs = match self.live_agent(agent) {
            Some(live) => Some(live.pane_id),
            None => self.tasks.get(agent).and_then(|task| task.pane_id.clone()),
        };
        theirs.is_some_and(|theirs| self.made_by(&theirs, pane))
    }

    /// Both may have moved since, so they are compared as the panes they are now.
    fn made_by(&self, pane: &str, maker: &str) -> bool {
        self.orchestration.maker_of(pane).is_some_and(|made| {
            made == maker
                || self
                    .parse_pane_id(made)
                    .is_some_and(|made| Some(made) == self.parse_pane_id(maker))
        })
    }

    pub(super) fn handle_task_close(&mut self, id: String, params: TaskCloseParams) -> String {
        let mut callers = self.task_callers(&params.caller_pid).into_iter();
        let allowed = callers.all(|caller| match caller {
            Caller::Orchestrator | Caller::Person => true,
            Caller::Agent(_, pane) => self.is_parent(&pane, &params.agent),
            Caller::Nobody => false,
        });
        if !allowed {
            return not_yours(id, &params.agent);
        }
        let live = self.live_agent(&params.agent);
        let status = live.as_ref().map(|live| live.status);
        match self.tasks.close(
            &params.agent,
            &params.result,
            !params.drop,
            status,
            now_ms(),
        ) {
            Ok(task) => {
                // Only a finished agent's pane is closed, and only by its name.
                if let (false, Some(live)) = (params.drop, live) {
                    self.handle_pane_close(
                        "server:task".into(),
                        crate::api::schema::PaneTarget {
                            pane_id: live.pane_id,
                        },
                    );
                }
                encode_success(id, ResponseResult::TaskInfo { task })
            }
            Err(refusal) => refused(id, refusal),
        }
    }

    /// When the book must be looked at again. None while there is nothing in it and
    /// no script of before may write some.
    pub(crate) fn next_task_look(&self, now: Instant) -> Option<Instant> {
        let every = if !self.tasks.tasks().is_empty() {
            LOOK_EVERY
        } else if self.old_tasks.is_some() {
            TAKE_OVER_EVERY
        } else {
            return None;
        };
        Some(self.last_task_look.map_or(now, |last| last + every))
    }

    /// Wakes agents that stand still and tells the orchestrator what it must know.
    /// Returns notifications, which only the server can show.
    pub(crate) fn look_at_tasks(&mut self, now: Instant) -> Vec<Act> {
        if self.next_task_look(now).is_none_or(|due| now < due) {
            return Vec::new();
        }
        self.last_task_look = Some(now);
        if let Some(old) = self.old_tasks.clone() {
            if self
                .last_take_over
                .is_none_or(|last| now.saturating_duration_since(last) >= TAKE_OVER_EVERY)
            {
                self.last_take_over = Some(now);
                self.tasks.take_over(&old);
            }
        }
        let seen = self.live_agents();
        let mut notifications = Vec::new();
        // The orchestrator gets one prompt at a time.
        let mut told = false;
        for act in self.tasks.due(&seen, now_ms()) {
            let done = match &act {
                // An agent that a sleep cut off is told to go on by that, not twice.
                Act::Wake { pane_id, .. } if self.after_sleep.has_in_hand(pane_id) => false,
                Act::Wake { pane_id, text, .. } => self.prompt_pane(pane_id.clone(), text.clone()),
                Act::Tell { key, text } => {
                    !told
                        && self.master_of_told(key).is_some_and(|master| {
                            told = self.prompt_pane(master, text.clone());
                            told
                        })
                }
                Act::Notify { .. } => {
                    notifications.push(act.clone());
                    false
                }
            };
            if done {
                self.tasks.did(&act, now_ms());
            }
        }
        notifications
    }

    pub(crate) fn tasks_did(&mut self, act: &Act) {
        self.tasks.did(act, now_ms());
    }

    /// Not over a half typed message, because Enter would send it, and not into a
    /// question, because Enter would answer it.
    pub(super) fn prompt_pane(&mut self, pane: String, text: String) -> bool {
        let Some((ws_idx, pane_id)) = self.parse_pane_id(&pane) else {
            return false;
        };
        if self
            .lookup_runtime_sender(ws_idx, pane_id)
            .is_none_or(crate::terminal::TerminalRuntime::is_being_typed_into)
        {
            return false;
        }
        let params = AgentPromptParams {
            caller_pid: None,
            attachments: Vec::new(),
            target: pane,
            text,
            wait: None,
        };
        self.prompt_of_server(&params)
    }
}

fn refused(id: String, Refusal(code, text): Refusal) -> String {
    encode_error(id, code, text)
}

fn not_yours(id: String, agent: &str) -> String {
    encode_error(
        id,
        "not_your_task",
        format!("only {agent}, its parent, the orchestrator and the person change this task"),
    )
}

fn now_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |elapsed| elapsed.as_millis() as u64)
}
