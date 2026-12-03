use std::time::{Duration, Instant};

use bytes::Bytes;

use crate::api::schema::{
    AgentPromptParams, AgentRenameParams, AgentSendKeysParams, AgentStartParams, AgentTarget,
    PaneReadResult, ResponseResult,
};
use crate::app::App;

use super::responses::{encode_error, encode_error_body, encode_success};

/// After master could not be told of a need, as long as nothing else happens.
const NEED_AGAIN: Duration = Duration::from_secs(1);
const NEED_LOOK_EVERY: Duration = Duration::from_secs(5);
const AGENT_PROMPT_SUBMIT_DELAY: Duration = Duration::from_millis(300);

/// A file the app hands with a prompt: an absolute path that exists, on one line.
fn attachment_is_usable(path: &str) -> bool {
    !path.chars().any(char::is_control)
        && std::path::Path::new(path).is_absolute()
        && std::path::Path::new(path).is_file()
}

// Codex's Windows input reader does not surface bracketed paste. It detects the prompt as a
// "paste burst" and, while that burst is buffered, rewrites a following Enter into a newline
// instead of submitting. The burst only flushes after an idle timeout, so any size-based delay is
// a timing guess that fails when ConPTY delivery lags it. Codex flushes a buffered burst
// synchronously when it receives a non-character key, so appending one after the paste gives the
// submission a deterministic paste boundary regardless of prompt size or delivery speed.

impl App {
    pub(super) fn handle_agent_list(&mut self, id: String) -> String {
        encode_success(
            id,
            ResponseResult::AgentList {
                agents: self.collect_agent_infos(),
            },
        )
    }

    pub(super) fn handle_agent_get(&mut self, id: String, target: AgentTarget) -> String {
        self.reconcile_managed_agent_target(&target.target);
        let agent = match self.agent_info_for_target(&target.target) {
            Ok(agent) => agent,
            Err(err) => return encode_error_body(id, self.agent_target_error_body(err)),
        };

        encode_success(id, ResponseResult::AgentInfo { agent })
    }

    pub(super) fn handle_agent_focus(&mut self, id: String, target: AgentTarget) -> String {
        let agent = match self.focus_agent_target(&target.target) {
            Ok(agent) => agent,
            Err(err) => return encode_error_body(id, self.agent_target_error_body(err)),
        };

        encode_success(id, ResponseResult::AgentInfo { agent })
    }

    pub(super) fn handle_agent_rename(&mut self, id: String, params: AgentRenameParams) -> String {
        let before = match self.resolve_agent_target(&params.target) {
            Ok(target) => self.agent_info(target.ws_idx, target.pane_id),
            Err(_) => None,
        };
        let agent = match self.rename_agent_target(&params.target, params.name) {
            Ok(agent) => agent,
            Err(err) => return encode_error_body(id, self.agent_rename_error_body(err)),
        };
        // Its task goes with it.
        if let Some(before) = before {
            let key = |info: &crate::api::schema::AgentInfo| {
                info.name.clone().unwrap_or_else(|| info.pane_id.clone())
            };
            self.tasks.renamed(&key(&before), &key(&agent));
        }

        encode_success(id, ResponseResult::AgentInfo { agent })
    }

    pub(super) fn handle_agent_start(&mut self, id: String, params: AgentStartParams) -> String {
        let (agent, argv) = match self.start_agent(params) {
            Ok(started) => started,
            Err(err) => return encode_error_body(id, self.agent_start_error_body(err)),
        };

        self.orchestration.record(
            crate::api::schema::OrchestrationKind::Started,
            &agent.pane_id,
            None,
            agent.name.clone(),
            agent.agent.as_deref(),
        );
        encode_success(id, ResponseResult::AgentStarted { agent, argv })
    }

    pub(crate) fn handle_deferred_agent_api_request(
        &mut self,
        request: crate::api::schema::Request,
        respond_to: std::sync::mpsc::Sender<String>,
    ) -> bool {
        let crate::api::schema::Method::AgentPrompt(params) = request.method else {
            return false;
        };
        let params = self.with_rules(params);
        let validated = match self.validate_agent_prompt(request.id, &params) {
            Ok(validated) => validated,
            Err(response) => {
                let _ = respond_to.send(response);
                return true;
            }
        };
        // Start the completion waiter before submitting, so a refused thread
        // fails the request while nothing has been sent yet.
        let (handoff_tx, handoff_rx) = std::sync::mpsc::channel::<(
            String,
            crate::api::schema::AgentInfo,
            std::sync::mpsc::Receiver<std::io::Result<()>>,
        )>();
        let waiter_respond_to = respond_to.clone();
        let spawned = crate::thread_spawn::spawn_named("orchestrator-agent-prompt", move || {
            let Ok((id, agent, completion)) = handoff_rx.recv() else {
                return;
            };
            let response = match completion.recv() {
                Ok(Ok(())) => encode_success(id, ResponseResult::AgentPrompted { agent }),
                Ok(Err(err)) if err.kind() == std::io::ErrorKind::TimedOut => {
                    encode_error(id, "timeout", err.to_string())
                }
                Ok(Err(err)) => encode_error(id, "agent_prompt_failed", err.to_string()),
                Err(_) => encode_error(id, "agent_prompt_failed", "pty actor closed"),
            };
            let _ = waiter_respond_to.send(response);
        });
        if let Err(err) = spawned {
            tracing::warn!(err = %err, "failed to spawn agent prompt thread");
            let _ = respond_to.send(encode_error(
                validated.id,
                "agent_prompt_failed",
                format!("could not start prompt completion waiter: {err}"),
            ));
            return true;
        }
        match self.submit_agent_prompt(validated, &params) {
            Ok(submission) => {
                let _ = handoff_tx.send(submission);
            }
            Err(response) => {
                let _ = respond_to.send(response);
            }
        }
        true
    }

    /// Runs every check that can reject a prompt without touching the pane.
    fn validate_agent_prompt(
        &self,
        id: String,
        params: &AgentPromptParams,
    ) -> Result<ValidatedAgentPrompt, String> {
        // A picture alone is a message too.
        if params.text.is_empty() && params.attachments.is_empty() {
            return Err(encode_error(
                id,
                "empty_agent_prompt",
                "agent prompt must not be empty",
            ));
        }
        if let Some(bad) = params
            .attachments
            .iter()
            .find(|path| !attachment_is_usable(path))
        {
            return Err(encode_error(
                id,
                "invalid_attachment",
                format!("attachment {bad:?} is not an absolute path to an existing file"),
            ));
        }
        let resolved = match self.resolve_agent_target(&params.target) {
            Ok(resolved) => resolved,
            Err(err) => return Err(encode_error_body(id, self.agent_target_error_body(err))),
        };
        let Some(terminal_id) = self
            .state
            .workspaces
            .get(resolved.ws_idx)
            .and_then(|workspace| workspace.terminal_id(resolved.pane_id))
            .cloned()
        else {
            return Err(agent_not_found(id, &params.target));
        };
        let Some(terminal) = self.state.terminals.get(&terminal_id) else {
            return Err(agent_not_found(id, &params.target));
        };
        if terminal.state == crate::detect::AgentState::Blocked {
            return Err(encode_error(
                id,
                "agent_blocked",
                format!(
                    "agent {} is blocked and requires interactive input",
                    params.target
                ),
            ));
        }
        let Some(expected_agent) = terminal.effective_known_agent() else {
            return Err(agent_not_ready(id, &params.target));
        };
        if terminal.managed_agent_launch_pending() {
            return Err(agent_not_ready(id, &params.target));
        }
        let Some(runtime) = self.lookup_runtime_sender(resolved.ws_idx, resolved.pane_id) else {
            return Err(agent_not_found(id, &params.target));
        };
        if !super::super::agents::runtime_hosts_agent(runtime, expected_agent) {
            return Err(encode_error(
                id,
                "agent_not_ready",
                format!(
                    "agent {} is no longer the pane foreground process",
                    params.target
                ),
            ));
        }
        let Some(agent) = self.agent_info(resolved.ws_idx, resolved.pane_id) else {
            return Err(agent_not_found(id, &params.target));
        };
        Ok(ValidatedAgentPrompt {
            id,
            ws_idx: resolved.ws_idx,
            pane_id: resolved.pane_id,
            expected_agent,
            agent,
        })
    }

    fn submit_agent_prompt(
        &mut self,
        validated: ValidatedAgentPrompt,
        params: &AgentPromptParams,
    ) -> Result<
        (
            String,
            crate::api::schema::AgentInfo,
            std::sync::mpsc::Receiver<std::io::Result<()>>,
        ),
        String,
    > {
        let ValidatedAgentPrompt {
            id,
            ws_idx,
            pane_id,
            expected_agent,
            agent,
        } = validated;
        let Some(runtime) = self.lookup_runtime_sender(ws_idx, pane_id) else {
            return Err(agent_not_found(id, &params.target));
        };
        let submit_deadline = None;
        if expected_agent == crate::detect::Agent::GithubCopilot {
            // Copilot ignores synthetic Enter after focus loss until it receives focus gained.
            let focus = match crate::ghostty::encode_focus(crate::ghostty::FocusEvent::Gained) {
                Ok(focus) => focus,
                Err(err) => {
                    return Err(encode_error(id, "agent_prompt_failed", err.to_string()));
                }
            };
            if let Err(err) = runtime.try_send_own_bytes(Bytes::from(focus)) {
                return Err(encode_error(id, "agent_prompt_failed", err.to_string()));
            }
        }
        let (mut text, enter) =
            crate::app::api_helpers::encode_api_submission_parts(runtime, &params.text);
        if params.text.is_empty() {
            text.clear();
        }
        // Each file is a paste of its own before the text: Claude Code attaches a
        // picture only when a paste holds nothing but its path.
        let text = params
            .attachments
            .iter()
            .flat_map(|path| crate::app::api_helpers::encode_api_text(runtime, path))
            .chain(text)
            .collect::<Vec<u8>>();
        let completion = runtime
            .queue_user_input_submission(
                Bytes::from(text),
                Bytes::from(enter),
                AGENT_PROMPT_SUBMIT_DELAY,
                submit_deadline,
            )
            .map_err(|err| encode_error(id.clone(), "agent_prompt_failed", err.to_string()))?;
        let from = self.pane_of_process(&params.caller_pid);
        let by = self.mixed(params.caller_pid.as_ref());
        self.orchestration.record_by(
            crate::api::schema::OrchestrationKind::Prompted,
            &agent.pane_id,
            None,
            agent.name.clone(),
            Some(&params.text),
            from,
            by,
        );
        Ok((id, agent, completion))
    }

    /// A prompt of the server's own. False when it was refused and nothing was sent.
    pub(super) fn prompt_of_server(&mut self, params: &AgentPromptParams) -> bool {
        let Ok(validated) = self.validate_agent_prompt("server:task".into(), params) else {
            return false;
        };
        self.submit_agent_prompt(validated, params).is_ok()
    }

    /// The screen is compared and the digit sent in one step of this thread,
    /// so no other request and no parsed output comes between them.
    pub(super) fn handle_agent_answer(
        &mut self,
        id: String,
        params: crate::api::schema::AgentAnswerParams,
    ) -> String {
        let caller = self.pane_of_process(&params.caller_pid);
        let master = caller.clone().filter(|caller| self.is_master(caller));
        if master.is_none() {
            return encode_error(id, "not_master", "only master passes an answer on");
        }
        let Some(option) = params
            .option
            .parse::<u8>()
            .ok()
            .filter(|option| (1..=9).contains(option))
        else {
            return encode_error(id, "invalid_answer", "an answer is an option from 1 to 9");
        };
        let resolved = match self.resolve_agent_target(&params.target) {
            Ok(resolved) => resolved,
            Err(err) => return encode_error_body(id, self.agent_target_error_body(err)),
        };
        let pane = self.public_pane_id(resolved.ws_idx, resolved.pane_id);
        if pane == master {
            return encode_error(id, "not_an_agent", "master can not answer itself");
        }
        // A project's agents are answered by that project's master.
        if pane.as_deref().and_then(|pane| self.master_of(pane)) != master {
            return encode_error(
                id,
                "not_master",
                "only the master of the agent's own project passes an answer on",
            );
        }
        let blocked = self.asks(resolved.ws_idx, resolved.pane_id);
        let Some(runtime) = self.lookup_runtime_sender(resolved.ws_idx, resolved.pane_id) else {
            return agent_not_found(id, &params.target);
        };
        let screen = runtime.detection_text();
        if !blocked || crate::orchestration::screen_fingerprint(&screen) != params.question {
            return encode_error(
                id,
                "question_changed",
                "the agent does not show this question any more, nothing was sent",
            );
        }
        // A menu without numbers takes arrows and Enter, a numbered one its digit.
        let keys = match crate::orchestration::answer_keys(&screen, option) {
            Ok(keys) => keys,
            Err(why) => return encode_error(id, "invalid_answer", why),
        };
        let sent = if keys == [option.to_string()] {
            runtime
                .try_send_own_bytes(Bytes::from(option.to_string()))
                .map_err(|err| err.to_string())
        } else {
            match super::super::api_helpers::encode_api_keys(runtime, &keys) {
                Ok(encoded) => encoded
                    .into_iter()
                    .filter(|bytes| !bytes.is_empty())
                    .try_for_each(|bytes| runtime.try_send_own_bytes(Bytes::from(bytes)))
                    .map_err(|err| err.to_string()),
                Err(key) => Err(format!("unsupported key {key}")),
            }
        };
        match sent {
            Ok(()) => {
                if let Some(pane) = pane {
                    // The record holds what was asked beside what was sent.
                    let answer = crate::orchestration::Answer {
                        what: option.to_string(),
                        source: crate::api::schema::AnswerSource::Orchestrator,
                        from_pane_id: caller,
                        by: None,
                    };
                    self.orchestration.record_answer(&pane, answer, &screen);
                }
                encode_success(id, ResponseResult::Ok {})
            }
            Err(err) => encode_error(id, "answer_failed", err.to_string()),
        }
    }

    /// While an agent asks, only the person at an attached client and the
    /// orchestrator type into it, and over the socket the person only stops it.
    /// Returns what the journal must say once it was sent.
    pub(super) fn typing_into_question(
        &self,
        ws_idx: usize,
        pane_id: crate::layout::PaneId,
        sender: crate::api::schema::Sender,
        keys: Option<&[String]>,
    ) -> Result<Option<TypedIntoQuestion>, &'static str> {
        use crate::api::schema::{AnswerSource, Sender};
        const REFUSED: &str =
            "the agent asks something, and only the person at its terminal or the \
                               orchestrator answers it. Nothing was sent";
        if !self.asks(ws_idx, pane_id) && !self.shows_question(ws_idx, pane_id) {
            return Ok(None);
        }
        let peer = match sender {
            Sender::Attached => return Ok(None),
            #[cfg(test)]
            Sender::Test => return Ok(None),
            Sender::Nobody => return Err(REFUSED),
            Sender::Process(peer) => peer,
        };
        let pane = self.public_pane_id(ws_idx, pane_id).ok_or(REFUSED)?;
        let from = self.pane_of_peer(&peer);
        let escapes = keys.is_some_and(|keys| {
            !keys.is_empty()
                && keys
                    .iter()
                    .all(|key| matches!(key.as_str(), "esc" | "escape"))
        });
        let source = match &from {
            Some(from) if *from != pane && self.master_of(&pane).as_ref() == Some(from) => {
                AnswerSource::Orchestrator
            }
            None if escapes
                && peer.each().all(|seen| {
                    self.pane_of_seen(seen).is_none()
                        && self.attached_pids.contains(&(seen.pid, seen.start))
                }) =>
            {
                AnswerSource::AppStop
            }
            _ => return Err(REFUSED),
        };
        let screen = self
            .lookup_runtime_sender(ws_idx, pane_id)
            .map(|runtime| runtime.detection_text())
            .unwrap_or_default();
        let lines: Vec<&str> = peer.each().map(|seen| &seen.line[..]).collect();
        let by = from.is_none().then(|| lines.join(", "));
        Ok(Some(TypedIntoQuestion {
            source,
            by,
            pane,
            from,
            screen,
        }))
    }

    pub(super) fn record_typed_into_question(
        &mut self,
        question: Option<TypedIntoQuestion>,
        sent: &str,
    ) {
        use crate::api::schema::AnswerSource;
        let Some(question) = question else { return };
        let what = match question.source {
            AnswerSource::AppStop => "stopped by the person",
            _ => sent,
        };
        let answer = crate::orchestration::Answer {
            what: what.to_owned(),
            source: question.source,
            from_pane_id: question.from,
            by: question.by,
        };
        self.orchestration
            .record_answer(&question.pane, answer, &question.screen);
    }

    /// Something typed at a client into the question of an agent, also when it is
    /// the person's own. Must be called before it is sent.
    pub(crate) fn record_typed_at_client(
        &mut self,
        ws_idx: usize,
        pane_id: crate::layout::PaneId,
        source: crate::api::schema::AnswerSource,
        by: Option<String>,
        what: &str,
        screen: &str,
    ) {
        let Some(pane) = self.public_pane_id(ws_idx, pane_id) else {
            return;
        };
        let answer = crate::orchestration::Answer {
            what: what.to_owned(),
            source,
            from_pane_id: None,
            by,
        };
        self.orchestration.record_answer(&pane, answer, screen);
    }

    /// A question on the screen that the detector, which looks every so often, has
    /// not come to yet.
    fn shows_question(&self, ws_idx: usize, pane_id: crate::layout::PaneId) -> bool {
        let agent = self
            .state
            .workspaces
            .get(ws_idx)
            .and_then(|workspace| workspace.terminal_id(pane_id))
            .and_then(|terminal_id| self.state.terminals.get(terminal_id))
            .and_then(|terminal| terminal.effective_known_agent());
        agent.is_some()
            && self
                .lookup_runtime_sender(ws_idx, pane_id)
                .is_some_and(|runtime| {
                    crate::detect::detect_agent(agent, &runtime.detection_text()).visible_blocker
                })
    }

    pub(crate) fn asks(&self, ws_idx: usize, pane_id: crate::layout::PaneId) -> bool {
        self.state
            .workspaces
            .get(ws_idx)
            .and_then(|workspace| workspace.terminal_id(pane_id))
            .and_then(|terminal_id| self.state.terminals.get(terminal_id))
            .is_some_and(|terminal| terminal.state == crate::detect::AgentState::Blocked)
    }

    /// Notes that an agent began or ceased to wait for the user.
    pub(super) fn note_need(&mut self, pane_id: &str, waits: bool) {
        self.orchestration.needs.retain(|need| need != pane_id);
        if waits && !self.is_master(pane_id) {
            self.orchestration.needs.push(pane_id.to_owned());
        }
    }

    /// Called on each turn of the server's loop, so it does nothing for a second
    /// after master could not be told.
    pub(crate) fn tell_master_of_needs_again(&mut self, now: Instant) {
        if self
            .need_refused
            .is_some_and(|at| now.saturating_duration_since(at) < NEED_AGAIN)
        {
            return;
        }
        self.tell_master_of_needs(now);
    }

    /// When master must be tried again though nothing else happens. A master that
    /// asks something itself is no reason, its answer is an event.
    pub(crate) fn next_need_look(&self) -> Option<Instant> {
        let at = self.need_refused?;
        self.orchestration
            .needs
            .iter()
            .filter_map(|need| self.master_of_need(need))
            .any(|(ws_idx, pane)| !self.asks(ws_idx, pane))
            .then(|| at + NEED_LOOK_EVERY)
    }

    /// The master that is told of this need: the one of the agent's own project.
    /// One whose pane is gone is the home master's to drop.
    fn master_of_need(&self, need: &str) -> Option<(usize, crate::layout::PaneId)> {
        match self.parse_pane_id(need) {
            Some((ws_idx, _)) => self.master_of_workspace(ws_idx),
            None => self.master_pane(),
        }
    }

    /// Tells a master of one agent that waits. Not while that master asks something
    /// itself, because Enter would answer it, and not over a half typed
    /// message, because Enter would send it. What is not told stays noted.
    pub(crate) fn tell_master_of_needs(&mut self, now: Instant) {
        self.need_refused = None;
        if !self.orchestration.needs.is_empty() && !self.told_a_master_of_a_need() {
            self.need_refused = Some(now);
        }
    }

    /// The first need of each master in turn, until one master took its own. A
    /// master that can not be told holds back only the needs of its own project.
    fn told_a_master_of_a_need(&mut self) -> bool {
        let mut tried = Vec::new();
        for index in 0..self.orchestration.needs.len() {
            let Some(need) = self.orchestration.needs.get(index).cloned() else {
                break;
            };
            let master = self.master_of_need(&need);
            if tried.contains(&master) {
                continue;
            }
            tried.push(master);
            if self.told_master_of_a_need(index, need, master) {
                return true;
            }
        }
        false
    }

    /// False when this master can not be told now. Everything that costs is behind that.
    fn told_master_of_a_need(
        &mut self,
        index: usize,
        need: String,
        master: Option<(usize, crate::layout::PaneId)>,
    ) -> bool {
        let Some((ws_idx, pane)) = master else {
            return false;
        };
        if self.asks(ws_idx, pane) {
            return false;
        }
        let Some(master) = self.public_pane_id(ws_idx, pane) else {
            return false;
        };
        if self
            .lookup_runtime_sender(ws_idx, pane)
            .is_none_or(crate::terminal::TerminalRuntime::is_being_typed_into)
        {
            return false;
        }
        let mut params = AgentPromptParams {
            caller_pid: None,
            attachments: Vec::new(),
            target: master,
            // The screen of the agent is read only for a master that takes it.
            text: need.clone(),
            wait: None,
        };
        // Refuses a master that asks something or is no agent.
        let Ok(validated) = self.validate_agent_prompt("server:need".into(), &params) else {
            return false;
        };
        let Some((need_ws, need_pane)) = self.parse_pane_id(&need) else {
            self.orchestration.needs.remove(index);
            return true;
        };
        let Some((screen, pid)) = self
            .lookup_runtime_sender(need_ws, need_pane)
            .map(|runtime| (runtime.detection_text(), runtime.child_pid()))
        else {
            self.orchestration.needs.remove(index);
            return true;
        };
        let name = self
            .agent_info(need_ws, need_pane)
            .and_then(|info| info.name);
        params.caller_pid = pid.and_then(crate::peer::Peer::of);
        params.text = crate::orchestration::need_prompt(
            &need,
            name.as_deref(),
            &crate::orchestration::screen_fingerprint(&screen),
        );
        let told = self.submit_agent_prompt(validated, &params).is_ok();
        if told {
            self.orchestration.needs.remove(index);
        }
        told
    }

    /// An agent only speaks for itself: a report counts from a process in its own
    /// pane. `presentation` is no state, so programs the runtime itself started,
    /// as plugins are, may report that for any pane.
    pub(super) fn refuse_report(
        &self,
        id: &str,
        pane: &str,
        sender: crate::api::schema::Sender,
        presentation: bool,
    ) -> Option<String> {
        use crate::api::schema::Sender;
        let peer = match sender {
            #[cfg(test)]
            Sender::Test => return None,
            Sender::Process(peer) => Some(peer),
            Sender::Nobody | Sender::Attached => None,
        };
        // No kernel names a process here, so the old way stays.
        if cfg!(not(unix)) {
            return None;
        }
        let (ws_idx, pane_id) = self.parse_pane_id(pane)?;
        let from = self.pane_of_process(&peer);
        if from.is_some() && from == self.public_pane_id(ws_idx, pane_id) {
            return None;
        }
        // Only parents, because the session of the server is no plugin's mark.
        if presentation
            && peer.is_some_and(|peer| {
                peer.each().all(|seen| {
                    self.pane_of_seen(seen).is_none() && seen.parents.contains(&std::process::id())
                })
            })
        {
            return None;
        }
        Some(encode_error(
            id.to_owned(),
            "not_your_pane",
            "an agent only speaks for itself, so a report counts from a process in its own pane",
        ))
    }

    /// A process that a person started and no pane of this runtime did. One that
    /// nothing is known of is nobody.
    pub(crate) fn is_person(&self, seen: Option<&crate::peer::Seen>) -> bool {
        // No kernel names a process there.
        if cfg!(not(unix)) {
            return true;
        }
        let Some(seen) = seen else { return false };
        if self.pane_of_seen(seen).is_some() {
            return false;
        }
        // For tests on a real runtime, which no person starts.
        #[cfg(debug_assertions)]
        if let Ok(Ok(person)) =
            std::env::var("ORCHESTRATOR_RT_TEST_PERSON").map(|text| text.parse::<u32>())
        {
            if seen.parents.contains(&person) {
                return true;
            }
        }
        seen.by_person
    }

    /// The pane whose program the process descends from, or in whose session it is
    /// when it lost its parent. It is from the kernel and the panes' programs are the
    /// server's own children, so this is nothing a caller can claim.
    pub(crate) fn pane_of_seen(&self, seen: &crate::peer::Seen) -> Option<String> {
        for (ws_idx, workspace) in self.state.workspaces.iter().enumerate() {
            for tab in &workspace.tabs {
                for pane_id in tab.layout.pane_ids() {
                    let child = self
                        .lookup_runtime_sender(ws_idx, pane_id)
                        .and_then(|runtime| runtime.child_pid());
                    if child.is_some_and(|child| seen.kin().any(|kin| *kin == child)) {
                        return self.public_pane_id(ws_idx, pane_id);
                    }
                }
            }
        }
        None
    }

    /// The pane that the opener and the sender are both in.
    pub(crate) fn pane_of_peer(&self, peer: &crate::peer::Peer) -> Option<String> {
        let mut panes = peer.each().map(|seen| self.pane_of_seen(seen));
        let first = panes.next()??;
        panes
            .all(|pane| pane.as_ref() == Some(&first))
            .then_some(first)
    }

    /// Both ends of a connection that are not in one pane, for the journal.
    pub(crate) fn mixed(&self, peer: Option<&crate::peer::Peer>) -> Option<String> {
        let peer = peer.filter(|peer| self.pane_of_peer(peer).is_none())?;
        peer.both()
    }

    pub(crate) fn pane_of_process(&self, peer: &Option<crate::peer::Peer>) -> Option<String> {
        self.pane_of_peer(peer.as_ref()?)
    }

    pub(super) fn handle_agent_read(
        &mut self,
        id: String,
        params: crate::api::schema::AgentReadParams,
    ) -> String {
        let resolved = match self.resolve_agent_target(&params.target) {
            Ok(resolved) => resolved,
            Err(err) => return encode_error_body(id, self.agent_target_error_body(err)),
        };
        let Some((pane, workspace_id)) = self.lookup_runtime(resolved.ws_idx, resolved.pane_id)
        else {
            return agent_not_found(id, &params.target);
        };
        let snapshot = crate::app::api_helpers::read_terminal_snapshot(
            pane,
            params.source,
            params.format,
            params.lines,
        );
        let read = self.public_pane_id(resolved.ws_idx, resolved.pane_id);
        let from = self.pane_of_process(&params.caller_pid);
        if let (Some(read), Some(from)) = (read, from) {
            self.orchestration.record_read(&read, &from);
        }

        encode_success(
            id,
            ResponseResult::PaneRead {
                read: PaneReadResult {
                    pane_id: self
                        .public_pane_id(resolved.ws_idx, resolved.pane_id)
                        .unwrap_or_else(|| params.target.clone()),
                    workspace_id,
                    tab_id: self
                        .public_tab_id(resolved.ws_idx, resolved.tab_idx)
                        .unwrap(),
                    source: params.source,
                    format: params.format,
                    text: snapshot.text,
                    revision: 0,
                    truncated: snapshot.truncated,
                },
            },
        )
    }

    pub(super) fn handle_agent_explain(&mut self, id: String, target: AgentTarget) -> String {
        let resolved = match self.resolve_agent_target(&target.target) {
            Ok(resolved) => resolved,
            Err(err) => return encode_error_body(id, self.agent_target_error_body(err)),
        };
        let Some((pane, _workspace_id)) = self.lookup_runtime(resolved.ws_idx, resolved.pane_id)
        else {
            return agent_not_found(id, &target.target);
        };
        let Some(terminal_id) = self
            .state
            .workspaces
            .get(resolved.ws_idx)
            .and_then(|workspace| workspace.terminal_id(resolved.pane_id))
        else {
            return agent_not_found(id, &target.target);
        };
        let Some(terminal) = self.state.terminals.get(terminal_id) else {
            return agent_not_found(id, &target.target);
        };
        if terminal.full_lifecycle_hook_authority_active() {
            let explain = serde_json::json!({
                "agent": terminal.effective_agent_label().unwrap_or("unknown"),
                "state": crate::detect::manifest::agent_state_label(terminal.state),
                "manifest_source": null,
                "manifest_version": null,
                "cached_remote_version": null,
                "local_override_shadowing_remote": false,
                "remote_update_status": null,
                "remote_update_error": null,
                "matched_rule": null,
                "visible_idle": false,
                "visible_blocker": false,
                "visible_working": false,
                "screen_detection_skipped": true,
                "screen_detection_skip_reason": "full_lifecycle_hook_authority",
                "skip_state_update": false,
                "skipped_update_reason": null,
                "fallback_reason": null,
                "warning": null,
                "evaluated_rules": [],
            });
            return encode_success(id, ResponseResult::AgentExplain { explain });
        }
        let Some(agent) = terminal.effective_known_agent().or(terminal.detected_agent) else {
            return encode_error(
                id,
                "agent_explain_unavailable",
                format!(
                    "agent target {} does not have a detected agent label",
                    target.target
                ),
            );
        };

        let screen = pane.detection_text();
        let osc_title = pane.agent_osc_title();
        let osc_progress = pane.agent_osc_progress();
        let explain = crate::detect::manifest::explain_with_input(
            agent,
            crate::detect::manifest::DetectionInput {
                screen: &screen,
                osc_title: &osc_title,
                osc_progress: &osc_progress,
            },
        );
        let value = crate::detect::manifest::explain_to_json_value(&explain);

        encode_success(id, ResponseResult::AgentExplain { explain: value })
    }

    pub(super) fn handle_agent_send_keys(
        &mut self,
        id: String,
        params: AgentSendKeysParams,
    ) -> String {
        let resolved = match self.resolve_agent_target(&params.target) {
            Ok(resolved) => resolved,
            Err(err) => return encode_error_body(id, self.agent_target_error_body(err)),
        };
        let Some(terminal_id) = self
            .state
            .workspaces
            .get(resolved.ws_idx)
            .and_then(|workspace| workspace.terminal_id(resolved.pane_id))
        else {
            return agent_not_found(id, &params.target);
        };
        let Some(expected_agent) = self
            .state
            .terminals
            .get(terminal_id)
            .and_then(|terminal| terminal.effective_known_agent())
        else {
            return agent_not_ready(id, &params.target);
        };
        let Some(runtime) = self.lookup_runtime_sender(resolved.ws_idx, resolved.pane_id) else {
            return agent_not_found(id, &params.target);
        };
        if !super::super::agents::runtime_hosts_agent(runtime, expected_agent) {
            return agent_not_ready(id, &params.target);
        }
        let question = match self.typing_into_question(
            resolved.ws_idx,
            resolved.pane_id,
            params.sender.clone(),
            Some(&params.keys),
        ) {
            Ok(question) => question,
            Err(message) => return encode_error(id, "agent_asks", message),
        };
        let encoded = match super::super::api_helpers::encode_api_keys(runtime, &params.keys) {
            Ok(encoded) => encoded,
            Err(key) => {
                return encode_error(id, "invalid_key", format!("unsupported key {key}"));
            }
        };
        let bytes: Vec<u8> = encoded.into_iter().flatten().collect();
        if let Err(err) = runtime.try_send_bytes(Bytes::from(bytes)) {
            return encode_error(id, "agent_send_keys_failed", err.to_string());
        }
        self.record_typed_into_question(question, &params.keys.join(" "));

        encode_success(id, ResponseResult::Ok {})
    }
}

/// What was typed into the question of an agent, for the journal.
pub(super) struct TypedIntoQuestion {
    source: crate::api::schema::AnswerSource,
    by: Option<String>,
    pane: String,
    from: Option<String>,
    screen: String,
}

struct ValidatedAgentPrompt {
    id: String,
    ws_idx: usize,
    pane_id: crate::layout::PaneId,
    expected_agent: crate::detect::Agent,
    agent: crate::api::schema::AgentInfo,
}

fn agent_not_ready(id: String, target: &str) -> String {
    encode_error(
        id,
        "agent_not_ready",
        format!("agent {target} is not an active named agent"),
    )
}

fn agent_not_found(id: String, target: &str) -> String {
    encode_error(
        id,
        "agent_not_found",
        format!("agent target {target} not found"),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        api::schema::{AgentStatus, SuccessResponse},
        app::Mode,
        config::Config,
        detect::{Agent, AgentState},
        workspace::Workspace,
    };

    fn app_with_agent() -> App {
        let (_api_tx, api_rx) = tokio::sync::mpsc::unbounded_channel();
        let mut app = App::new(
            &Config::default(),
            crate::app::AppPolicy::TEST,
            None,
            api_rx,
            crate::api::EventHub::default(),
        );
        app.state.workspaces = vec![Workspace::test_new("agent")];
        app.state.ensure_test_terminals();
        app.state.active = Some(0);
        app.state.selected = 0;
        app.state.mode = Mode::Terminal;
        app
    }

    fn start_deferred_agent_prompt(
        app: &mut App,
        id: &str,
        params: AgentPromptParams,
    ) -> std::sync::mpsc::Receiver<String> {
        let (respond_to, response_rx) = std::sync::mpsc::channel();
        assert!(app.handle_deferred_agent_api_request(
            crate::api::schema::Request {
                id: id.into(),
                method: crate::api::schema::Method::AgentPrompt(params),
            },
            respond_to,
        ));
        response_rx
    }

    fn run_deferred_agent_prompt(app: &mut App, id: &str, params: AgentPromptParams) -> String {
        start_deferred_agent_prompt(app, id, params)
            .recv_timeout(Duration::from_secs(1))
            .expect("agent prompt responds after submission")
    }

    #[tokio::test]
    async fn a_false_process_exit_makes_a_named_live_agent_unreachable_by_name() {
        // Reproduces the registration loss reported on #3225 by rszrszrsz:
        // a live agent pane with an assigned name stops resolving by that name
        // while its process keeps running, and renaming is the only recovery.
        let mut app = app_with_agent();
        let pane_id = app.state.workspaces[0].tabs[0].root_pane;
        let terminal_id = app.state.workspaces[0].tabs[0].panes[&pane_id]
            .attached_terminal_id
            .clone();
        let observed_at = std::time::Instant::now();
        let terminal = app.state.terminals.get_mut(&terminal_id).unwrap();
        terminal.set_detected_state(Some(Agent::Pi), AgentState::Working);
        terminal.set_agent_name("reviewer".into());

        let found = app.handle_agent_get(
            "req:before".into(),
            AgentTarget {
                target: "reviewer".into(),
            },
        );
        assert!(
            serde_json::from_str::<SuccessResponse>(&found).is_ok(),
            "the assigned name must resolve while the agent is running: {found}"
        );

        // One process-exit observation, then the same agent is observed alive
        // again on the next probe - the process never actually went away.
        app.handle_internal_event(crate::events::AppEvent::StateChanged {
            pane_id,
            agent: Some(Agent::Pi),
            state: AgentState::Idle,
            visible_blocker: false,
            visible_working: false,
            process_exited: true,
            observed_at,
        });
        app.handle_internal_event(crate::events::AppEvent::AgentProcessDetected {
            pane_id,
            agent: Agent::Pi,
            observed_at: observed_at + std::time::Duration::from_secs(1),
        });

        let terminal = &app.state.terminals[&terminal_id];
        assert_eq!(
            terminal.detected_agent,
            Some(Agent::Pi),
            "the agent process is still there"
        );

        let after = app.handle_agent_get(
            "req:after".into(),
            AgentTarget {
                target: "reviewer".into(),
            },
        );
        assert!(
            serde_json::from_str::<SuccessResponse>(&after).is_ok(),
            "a live agent must stay reachable by its assigned name: {after}"
        );
    }

    fn prompted_app() -> (App, String, tokio::sync::mpsc::Receiver<Bytes>) {
        let mut app = app_with_agent();
        let pane_id = app.state.workspaces[0].tabs[0].root_pane;
        let terminal_id = app.state.workspaces[0].tabs[0].panes[&pane_id]
            .attached_terminal_id
            .clone();
        let terminal = app.state.terminals.get_mut(&terminal_id).unwrap();
        terminal.set_agent_name("reviewer".into());
        terminal.set_detected_state(Some(Agent::Claude), AgentState::Idle);
        let (runtime, rx) =
            crate::terminal::TerminalRuntime::test_with_channel_and_scrollback_bytes(
                80, 24, 0, b"", 2,
            );
        runtime.test_process_pty_bytes(b"\x1b[?2004h");
        app.state.insert_test_runtime(pane_id, runtime);
        let public_pane_id = app.public_pane_id(0, pane_id).unwrap();
        (app, public_pane_id, rx)
    }

    #[tokio::test]
    async fn agent_prompt_pastes_each_attachment_alone_before_the_text() {
        let (mut app, target, mut rx) = prompted_app();
        let folder =
            std::env::temp_dir().join(format!("orchestrator-attach-{}", std::process::id()));
        std::fs::create_dir_all(&folder).unwrap();
        let first = folder.join("one.png");
        let second = folder.join("two.png");
        std::fs::write(&first, b"png").unwrap();
        std::fs::write(&second, b"png").unwrap();
        let (first, second) = (first.display().to_string(), second.display().to_string());
        let response = start_deferred_agent_prompt(
            &mut app,
            "req",
            AgentPromptParams {
                caller_pid: None,
                attachments: vec![first.clone(), second.clone()],
                target,
                text: "What is in these?".into(),
                wait: None,
            },
        )
        .recv_timeout(Duration::from_secs(1))
        .expect("agent prompt responds after submission");
        assert!(
            serde_json::from_str::<SuccessResponse>(&response).is_ok(),
            "{response}"
        );
        let expected = format!(
            "\x1b[200~{first}\x1b[201~\x1b[200~{second}\x1b[201~\x1b[200~What is in these?\x1b[201~"
        );
        assert_eq!(rx.try_recv().unwrap(), Bytes::from(expected));
        assert_eq!(rx.try_recv().unwrap(), Bytes::from_static(b"\r"));
        std::fs::remove_dir_all(&folder).unwrap();
    }

    #[tokio::test]
    async fn agent_prompt_sends_a_picture_alone() {
        let (mut app, target, mut rx) = prompted_app();
        let folder =
            std::env::temp_dir().join(format!("orchestrator-alone-{}", std::process::id()));
        std::fs::create_dir_all(&folder).unwrap();
        let picture = folder.join("one.png");
        std::fs::write(&picture, b"png").unwrap();
        let picture = picture.display().to_string();
        let response = start_deferred_agent_prompt(
            &mut app,
            "req",
            AgentPromptParams {
                caller_pid: None,
                attachments: vec![picture.clone()],
                target: target.clone(),
                text: String::new(),
                wait: None,
            },
        )
        .recv_timeout(Duration::from_secs(1))
        .expect("agent prompt responds after submission");
        assert!(
            serde_json::from_str::<SuccessResponse>(&response).is_ok(),
            "{response}"
        );
        assert_eq!(
            rx.try_recv().unwrap(),
            Bytes::from(format!("\x1b[200~{picture}\x1b[201~"))
        );
        assert_eq!(rx.try_recv().unwrap(), Bytes::from_static(b"\r"));
        std::fs::remove_dir_all(&folder).unwrap();
        let empty = start_deferred_agent_prompt(
            &mut app,
            "req",
            AgentPromptParams {
                caller_pid: None,
                attachments: Vec::new(),
                target,
                text: String::new(),
                wait: None,
            },
        )
        .recv_timeout(Duration::from_secs(1))
        .expect("an empty prompt answers at once");
        assert!(empty.contains("empty_agent_prompt"), "{empty}");
    }

    #[tokio::test]
    async fn agent_prompt_refuses_an_attachment_that_is_not_a_file() {
        let (mut app, target, mut rx) = prompted_app();
        let folder = std::env::temp_dir();
        for bad in [
            "relative.png".to_string(),
            folder
                .join("orchestrator-no-such-file.png")
                .display()
                .to_string(),
            folder.display().to_string(),
            "/etc/hosts\n/etc/hosts".to_string(),
        ] {
            let response = start_deferred_agent_prompt(
                &mut app,
                "req",
                AgentPromptParams {
                    caller_pid: None,
                    attachments: vec![bad.clone()],
                    target: target.clone(),
                    text: "hello".into(),
                    wait: None,
                },
            )
            .recv_timeout(Duration::from_secs(1))
            .expect("a refused prompt answers at once");
            assert!(
                response.contains("invalid_attachment"),
                "{bad:?}: {response}"
            );
        }
        assert!(rx.try_recv().is_err(), "nothing reaches the agent");
    }

    #[tokio::test]
    async fn agent_prompt_sends_text_then_delays_enter() {
        let mut app = app_with_agent();
        let pane_id = app.state.workspaces[0].tabs[0].root_pane;
        let terminal_id = app.state.workspaces[0].tabs[0].panes[&pane_id]
            .attached_terminal_id
            .clone();
        let terminal = app.state.terminals.get_mut(&terminal_id).unwrap();
        terminal.set_agent_name("reviewer".into());
        terminal.set_detected_state(Some(Agent::OpenCode), AgentState::Working);
        let (runtime, mut rx) =
            crate::terminal::TerminalRuntime::test_with_channel_and_scrollback_bytes(
                80, 24, 0, b"", 2,
            );
        runtime.test_process_pty_bytes(b"\x1b[?2004h");
        app.state.insert_test_runtime(pane_id, runtime);

        let public_pane_id = app.public_pane_id(0, pane_id).unwrap();
        let bracketed_started = std::time::Instant::now();
        let response_rx = start_deferred_agent_prompt(
            &mut app,
            "req",
            AgentPromptParams {
                caller_pid: None,
                attachments: Vec::new(),
                target: public_pane_id,
                text: "A != B".into(),
                wait: None,
            },
        );
        assert!(response_rx.try_recv().is_err());
        let response = response_rx
            .recv_timeout(Duration::from_secs(1))
            .expect("agent prompt responds after submission");
        let success: SuccessResponse = serde_json::from_str(&response).unwrap();
        let ResponseResult::AgentPrompted { agent, .. } = success.result else {
            panic!("expected prompted response");
        };
        assert_eq!(agent.name.as_deref(), Some("reviewer"));
        assert_eq!(
            rx.try_recv().unwrap(),
            Bytes::from_static(b"\x1b[200~A != B\x1b[201~")
        );
        assert_eq!(rx.try_recv().unwrap(), Bytes::from_static(b"\r"));
        assert!(bracketed_started.elapsed() >= AGENT_PROMPT_SUBMIT_DELAY);

        app.lookup_runtime_sender(0, pane_id)
            .unwrap()
            .test_process_pty_bytes(b"\x1b[?2004l");
        let raw_started = std::time::Instant::now();
        let raw = run_deferred_agent_prompt(
            &mut app,
            "req-raw",
            AgentPromptParams {
                caller_pid: None,
                attachments: Vec::new(),
                target: "reviewer".into(),
                text: "A != B".into(),
                wait: None,
            },
        );
        let raw: SuccessResponse = serde_json::from_str(&raw).unwrap();
        assert!(matches!(raw.result, ResponseResult::AgentPrompted { .. }));
        assert_eq!(rx.try_recv().unwrap(), Bytes::from_static(b"A != B"));
        assert_eq!(rx.try_recv().unwrap(), Bytes::from_static(b"\r"));
        assert!(raw_started.elapsed() >= AGENT_PROMPT_SUBMIT_DELAY);

        let rejected = run_deferred_agent_prompt(
            &mut app,
            "req-label",
            AgentPromptParams {
                caller_pid: None,
                attachments: Vec::new(),
                target: "opencode".into(),
                text: "wrong target".into(),
                wait: None,
            },
        );
        let error: crate::api::schema::ErrorResponse = serde_json::from_str(&rejected).unwrap();
        assert_eq!(error.error.code, "agent_not_found");
        assert!(rx.try_recv().is_err());
    }

    #[tokio::test]
    async fn agent_prompt_waiter_spawn_failure_fails_before_submitting() {
        let mut app = app_with_agent();
        let pane_id = app.state.workspaces[0].tabs[0].root_pane;
        let terminal_id = app.state.workspaces[0].tabs[0].panes[&pane_id]
            .attached_terminal_id
            .clone();
        let terminal = app.state.terminals.get_mut(&terminal_id).unwrap();
        terminal.set_agent_name("reviewer".into());
        terminal.set_detected_state(Some(Agent::OpenCode), AgentState::Idle);
        let (runtime, mut rx) = crate::terminal::TerminalRuntime::test_with_channel(80, 24);
        app.state.insert_test_runtime(pane_id, runtime);

        crate::thread_spawn::test_hook::fail_next_spawns(1);
        let response = run_deferred_agent_prompt(
            &mut app,
            "req",
            AgentPromptParams {
                caller_pid: None,
                attachments: Vec::new(),
                target: "reviewer".into(),
                text: "hello".into(),
                wait: None,
            },
        );

        let error: crate::api::schema::ErrorResponse = serde_json::from_str(&response).unwrap();
        assert_eq!(error.error.code, "agent_prompt_failed");
        std::thread::sleep(AGENT_PROMPT_SUBMIT_DELAY * 2);
        assert!(rx.try_recv().is_err(), "a failed prompt must not be sent");
    }

    #[tokio::test]
    async fn agent_prompt_validation_errors_win_over_waiter_spawn_failure() {
        let mut app = app_with_agent();
        let pane_id = app.state.workspaces[0].tabs[0].root_pane;
        let terminal_id = app.state.workspaces[0].tabs[0].panes[&pane_id]
            .attached_terminal_id
            .clone();
        let terminal = app.state.terminals.get_mut(&terminal_id).unwrap();
        terminal.set_agent_name("reviewer".into());
        terminal.set_detected_state(Some(Agent::OpenCode), AgentState::Idle);
        let (runtime, mut rx) = crate::terminal::TerminalRuntime::test_with_channel(80, 24);
        app.state.insert_test_runtime(pane_id, runtime);

        for (target, text, code) in [
            ("reviewer", "", "empty_agent_prompt"),
            ("missing", "hello", "agent_not_found"),
        ] {
            crate::thread_spawn::test_hook::fail_next_spawns(1);
            let response = run_deferred_agent_prompt(
                &mut app,
                "req",
                AgentPromptParams {
                    caller_pid: None,
                    attachments: Vec::new(),
                    target: target.into(),
                    text: text.into(),
                    wait: None,
                },
            );

            let error: crate::api::schema::ErrorResponse = serde_json::from_str(&response).unwrap();
            assert_eq!(error.error.code, code);
            assert!(
                crate::thread_spawn::spawn_named("probe", || {}).is_err(),
                "a rejected prompt must not start a waiter thread"
            );
        }
        assert!(rx.try_recv().is_err());
    }

    /// The loop turns with each output of any agent.
    #[cfg(unix)]
    #[tokio::test]
    async fn a_master_that_can_not_be_told_costs_the_loop_nothing() {
        let mut app = app_with_agent();
        let mut workspace = Workspace::test_new("need");
        let master = workspace.tabs[0].root_pane;
        let tab = workspace.test_add_tab(Some("one"));
        let one = workspace.tabs[tab].root_pane;
        app.state.workspaces = vec![workspace];
        app.state.ensure_test_terminals();
        let set = |app: &mut App, pane, state| {
            let id = app.state.workspaces[0].terminal_id(pane).cloned().unwrap();
            let terminal = app.state.terminals.get_mut(&id).unwrap();
            terminal.set_detected_state(Some(Agent::Claude), state);
        };
        set(&mut app, master, AgentState::Blocked);
        set(&mut app, one, AgentState::Blocked);
        let (runtime, mut heard) = crate::terminal::TerminalRuntime::test_with_channel(80, 24);
        app.state.insert_test_runtime(master, runtime);
        let (runtime, _keep) = crate::terminal::TerminalRuntime::test_with_channel(80, 24);
        app.state.insert_test_runtime(one, runtime);
        let need = app.public_pane_id(0, one).unwrap();
        app.note_need(&need, true);
        let reads = |app: &App| {
            app.lookup_runtime_sender(0, one)
                .unwrap()
                .test_detection_text_reads()
        };
        let start = std::time::Instant::now();
        let turns = |app: &mut App, from: Duration| {
            for turn in 0..1000 {
                app.tell_master_of_needs_again(start + from + Duration::from_micros(turn));
            }
        };

        turns(&mut app, Duration::ZERO);
        assert_eq!(reads(&app), 0);
        assert_eq!(app.next_need_look(), None, "its answer is an event");
        // Half typed, so it is tried again by itself and not at each turn.
        set(&mut app, master, AgentState::Idle);
        let typed = bytes::Bytes::from_static(b"half");
        app.lookup_runtime_sender(0, master)
            .unwrap()
            .try_send_bytes(typed)
            .unwrap();
        assert_eq!(heard.recv().await.unwrap(), "half");
        turns(&mut app, Duration::from_secs(2));
        assert_eq!(reads(&app), 0);
        assert_eq!(
            app.next_need_look(),
            Some(start + Duration::from_secs(2) + NEED_LOOK_EVERY)
        );
        // Sent. The next turn after a second tells it, once.
        let enter = bytes::Bytes::from_static(b"\r");
        app.lookup_runtime_sender(0, master)
            .unwrap()
            .try_send_bytes(enter)
            .unwrap();
        assert_eq!(heard.recv().await.unwrap(), "\r");
        tokio::time::sleep(crate::draft::QUIET + Duration::from_millis(100)).await;
        turns(&mut app, Duration::from_millis(2500));
        assert_eq!(reads(&app), 0, "not within the second");
        turns(&mut app, Duration::from_secs(4));
        assert_eq!(reads(&app), 1);
        let told = heard.recv().await.unwrap();
        assert!(String::from_utf8_lossy(&told).contains("asks for a decision"));
        assert!(app.orchestration.needs.is_empty() && app.next_need_look().is_none());
    }

    #[tokio::test]
    async fn agent_prompt_rejects_blocked_agent_without_writing() {
        let mut app = app_with_agent();
        let pane_id = app.state.workspaces[0].tabs[0].root_pane;
        let terminal_id = app.state.workspaces[0].tabs[0].panes[&pane_id]
            .attached_terminal_id
            .clone();
        let terminal = app.state.terminals.get_mut(&terminal_id).unwrap();
        terminal.set_agent_name("reviewer".into());
        terminal.set_detected_state(Some(Agent::GithubCopilot), AgentState::Blocked);
        let (runtime, mut rx) = crate::terminal::TerminalRuntime::test_with_channel(80, 24);
        app.state.insert_test_runtime(pane_id, runtime);

        let response = run_deferred_agent_prompt(
            &mut app,
            "req",
            AgentPromptParams {
                caller_pid: None,
                attachments: Vec::new(),
                target: "reviewer".into(),
                text: "unrelated prompt".into(),
                wait: None,
            },
        );

        let error: crate::api::schema::ErrorResponse = serde_json::from_str(&response).unwrap();
        assert_eq!(error.error.code, "agent_blocked");
        assert!(
            tokio::time::timeout(
                AGENT_PROMPT_SUBMIT_DELAY + Duration::from_millis(100),
                rx.recv()
            )
            .await
            .is_err(),
            "blocked prompt wrote or scheduled terminal input"
        );
    }

    #[tokio::test]
    async fn agent_prompt_focuses_copilot_before_submitting() {
        let mut app = app_with_agent();
        let pane_id = app.state.workspaces[0].tabs[0].root_pane;
        let terminal_id = app.state.workspaces[0].tabs[0].panes[&pane_id]
            .attached_terminal_id
            .clone();
        let terminal = app.state.terminals.get_mut(&terminal_id).unwrap();
        terminal.set_agent_name("reviewer".into());
        terminal.set_detected_state(Some(Agent::GithubCopilot), AgentState::Idle);
        let (runtime, mut rx) =
            crate::terminal::TerminalRuntime::test_with_channel_and_scrollback_bytes(
                80, 24, 0, b"", 3,
            );
        runtime.test_process_pty_bytes(b"\x1b[?2004h");
        app.state.insert_test_runtime(pane_id, runtime);

        let response = run_deferred_agent_prompt(
            &mut app,
            "req",
            AgentPromptParams {
                caller_pid: None,
                attachments: Vec::new(),
                target: "reviewer".into(),
                text: "A != B".into(),
                wait: None,
            },
        );
        let success: SuccessResponse = serde_json::from_str(&response).unwrap();
        assert!(matches!(
            success.result,
            ResponseResult::AgentPrompted { .. }
        ));
        assert_eq!(rx.try_recv().unwrap(), Bytes::from_static(b"\x1b[I"));
        assert_eq!(
            rx.try_recv().unwrap(),
            Bytes::from_static(b"\x1b[200~A != B\x1b[201~")
        );
        assert_eq!(rx.try_recv().unwrap(), Bytes::from_static(b"\r"));
    }

    #[tokio::test]
    async fn agent_send_keys_validates_every_key_before_writing() {
        let mut app = app_with_agent();
        let pane_id = app.state.workspaces[0].tabs[0].root_pane;
        let terminal_id = app.state.workspaces[0].tabs[0].panes[&pane_id]
            .attached_terminal_id
            .clone();
        let terminal = app.state.terminals.get_mut(&terminal_id).unwrap();
        terminal.set_agent_name("reviewer".into());
        terminal.set_detected_state(Some(Agent::Pi), AgentState::Idle);
        let (runtime, mut rx) = crate::terminal::TerminalRuntime::test_with_channel(80, 24);
        app.state.insert_test_runtime(pane_id, runtime);

        let rejected = app.handle_agent_send_keys(
            "req-invalid".into(),
            AgentSendKeysParams {
                sender: Default::default(),
                target: "reviewer".into(),
                keys: vec!["enter".into(), "not-a-key".into()],
            },
        );
        let error: crate::api::schema::ErrorResponse = serde_json::from_str(&rejected).unwrap();
        assert_eq!(error.error.code, "invalid_key");
        assert!(rx.try_recv().is_err());

        let sent = app.handle_agent_send_keys(
            "req-valid".into(),
            AgentSendKeysParams {
                sender: Default::default(),
                target: "reviewer".into(),
                keys: vec!["up".into(), "enter".into()],
            },
        );
        let success: SuccessResponse = serde_json::from_str(&sent).unwrap();
        assert!(matches!(success.result, ResponseResult::Ok {}));
        assert_eq!(rx.try_recv().unwrap(), Bytes::from_static(b"\x1b[A\r"));
        assert!(rx.try_recv().is_err());
    }

    #[tokio::test]
    async fn agent_prompt_rejects_managed_agent_while_startup_is_pending() {
        let mut app = app_with_agent();
        let pane_id = app.state.workspaces[0].tabs[0].root_pane;
        let terminal_id = app.state.workspaces[0].tabs[0].panes[&pane_id]
            .attached_terminal_id
            .clone();
        let terminal = app.state.terminals.get_mut(&terminal_id).unwrap();
        let now = std::time::Instant::now();
        terminal.begin_managed_agent(
            "reviewer".into(),
            Agent::OpenCode,
            now,
            std::time::Duration::from_secs(3),
            std::time::Duration::from_secs(10),
        );
        terminal.set_detected_state(Some(Agent::OpenCode), AgentState::Idle);
        let (runtime, mut rx) = crate::terminal::TerminalRuntime::test_with_channel(80, 24);
        app.state.insert_test_runtime(pane_id, runtime);

        let response = run_deferred_agent_prompt(
            &mut app,
            "req-pending",
            AgentPromptParams {
                caller_pid: None,
                attachments: Vec::new(),
                target: "reviewer".into(),
                text: "A != B".into(),
                wait: None,
            },
        );
        let error: crate::api::schema::ErrorResponse = serde_json::from_str(&response).unwrap();
        assert_eq!(error.error.code, "agent_not_ready");
        assert!(rx.try_recv().is_err());
    }

    #[test]
    fn agent_focus_marks_already_focused_done_agent_seen() {
        let mut app = app_with_agent();
        app.state.outer_terminal_focus = Some(false);

        let pane_id = app.state.workspaces[0].tabs[0].root_pane;
        let terminal_id = app.state.workspaces[0].tabs[0].panes[&pane_id]
            .attached_terminal_id
            .clone();
        app.state
            .terminals
            .get_mut(&terminal_id)
            .unwrap()
            .set_detected_state(Some(Agent::Pi), AgentState::Idle);
        app.state.workspaces[0].tabs[0]
            .panes
            .get_mut(&pane_id)
            .unwrap()
            .seen = false;
        app.state.workspaces[0].tabs[0].layout.focus_pane(pane_id);

        let response = app.handle_agent_focus(
            "req".into(),
            AgentTarget {
                target: app.public_pane_id(0, pane_id).unwrap(),
            },
        );

        let success: SuccessResponse = serde_json::from_str(&response).unwrap();
        let ResponseResult::AgentInfo { agent } = success.result else {
            panic!("expected agent info response");
        };
        assert_eq!(agent.agent_status, AgentStatus::Idle);
    }

    #[test]
    fn agent_rename_does_not_replace_the_pane_label() {
        let mut app = app_with_agent();
        let pane_id = app.state.workspaces[0].tabs[0].root_pane;
        let terminal_id = app.state.workspaces[0].tabs[0].panes[&pane_id]
            .attached_terminal_id
            .clone();
        let terminal = app.state.terminals.get_mut(&terminal_id).unwrap();
        terminal.set_manual_label("shell-pane".into());
        terminal.set_detected_state(Some(Agent::Pi), AgentState::Idle);
        let target = app.public_pane_id(0, pane_id).unwrap();

        for name in [Some("reviewer".to_string()), None] {
            let response = app.handle_agent_rename(
                "req".into(),
                AgentRenameParams {
                    target: target.clone(),
                    name,
                },
            );
            let success: SuccessResponse = serde_json::from_str(&response).unwrap();
            assert!(matches!(success.result, ResponseResult::AgentInfo { .. }));
            assert_eq!(
                app.state.terminals[&terminal_id].manual_label.as_deref(),
                Some("shell-pane")
            );
        }
    }
}
