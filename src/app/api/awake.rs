//! The calls about staying awake, and the look at it. See `crate::awake`.

use std::time::{Duration, Instant};

use crate::after_sleep::{Act, Last, Seen};
use crate::api::schema::OrchestrationKind;
use crate::api::schema::{AgentStatus, AwakeInfo, AwakeMode, AwakeSetParams, ResponseResult};
use crate::app::App;
use crate::awake::guard::State;
use crate::awake::{Event, Mode, Settings, Why, Word};

use super::responses::{encode_error, encode_success};

/// Released within a second of the last agent that finishes.
const LOOK_EVERY: Duration = Duration::from_millis(500);
/// While nothing is held there is nothing to let go of in time.
const REST_EVERY: Duration = Duration::from_secs(5);

impl App {
    pub(super) fn handle_awake_get(&self, id: String) -> String {
        encode_success(
            id,
            ResponseResult::Awake {
                awake: self.awake_info(),
            },
        )
    }

    /// The person alone. An agent, and what it leaves behind, only reads.
    pub(super) fn handle_awake_set(&mut self, id: String, params: AwakeSetParams) -> String {
        // Who opened the connection and who sent the request, each of them.
        let by_person = params
            .caller_pid
            .as_ref()
            .is_some_and(|peer| peer.each().all(|seen| self.is_person(Some(seen))));
        if !by_person {
            return encode_error(
                id,
                "not_the_person",
                "only the person changes whether the Mac stays awake",
            );
        }
        let settings = match changed(self.awake.settings(), &params, now_ms()) {
            Ok(settings) => settings,
            Err(text) => return encode_error(id, "invalid_request", text),
        };
        if params.lid == Some(true) && !self.awake.has_lid() {
            return encode_error(
                id,
                "not_available",
                "this runtime can not stay awake with the lid closed",
            );
        }
        if let Err(err) = self.awake.set(settings, now_ms()) {
            let code = match err.kind() {
                std::io::ErrorKind::InvalidInput => "invalid_request",
                _ => "not_saved",
            };
            return encode_error(id, code, err.to_string());
        }
        let text = format!("the person set {settings:?}");
        self.record_awake(&text);
        self.last_awake_look = None;
        self.handle_awake_get(id)
    }

    fn record_awake(&mut self, text: &str) {
        self.orchestration
            .record(OrchestrationKind::Awake, "", None, None, Some(text));
    }

    fn awake_info(&self) -> AwakeInfo {
        let settings = self.awake.settings();
        let held = self.awake.held();
        let (mode, until_ms) = match settings.mode {
            Mode::Off => (AwakeMode::Off, None),
            Mode::WhileWorking => (AwakeMode::WhileWorking, None),
            Mode::Always => (AwakeMode::Always, None),
            // A time that is over reads as what it became.
            Mode::Until(end) if end <= now_ms() => (AwakeMode::WhileWorking, None),
            Mode::Until(end) => (AwakeMode::Until, Some(end)),
        };
        AwakeInfo {
            mode,
            until_ms,
            display: settings.display,
            lid: settings.lid,
            lid_on_battery: settings.lid_on_battery,
            awake_now: held.system,
            display_now: held.display,
            // What is known, also before the next look.
            lid_now: self.awake.lid_state() != State::Off,
            holders: self.awake_holders(),
            awake_why: self.awake.system_why().map(why),
            lid_why: self.awake.lid_why().map(why),
            lid_not_released: self.awake.lid_state() == State::NotReleased,
            lid_available: self.awake.has_lid(),
        }
    }

    /// Who works, and who waits for a job of its own.
    fn awake_holders(&self) -> Vec<String> {
        let now = now_ms();
        self.collect_agent_infos_light()
            .into_iter()
            .filter_map(|info| {
                let works = info.agent_status == AgentStatus::Working;
                let name = info.name.unwrap_or(info.pane_id);
                if works {
                    Some(name)
                } else {
                    self.tasks
                        .waits_for_its_job(&name, now)
                        .then(|| format!("{name} (waits)"))
                }
            })
            .collect()
    }

    fn seen_by_after_sleep(&self) -> Vec<Seen> {
        let master = self.master_public_pane();
        let now = now_ms();
        // The screens are read only after a sleep.
        let watched = self.after_sleep.reads_screens();
        self.collect_agent_infos_light()
            .into_iter()
            .map(|info| {
                let name = info.name.unwrap_or_else(|| info.pane_id.clone());
                let unfinished = self.tasks.has_work_left(&name);
                let (last, typed_ago_ms) = self
                    .parse_pane_id(&info.pane_id)
                    .and_then(|(ws_idx, pane_id)| self.lookup_runtime_sender(ws_idx, pane_id))
                    .filter(|_| watched)
                    .map_or((Last::Ended, None), |runtime| {
                        (
                            crate::after_sleep::last_on_screen(&runtime.detection_text()),
                            runtime
                                .last_typed()
                                .map(|at| at.elapsed().as_millis() as u64),
                        )
                    });
                let rests = self.tasks.get(&name).is_some_and(|task| {
                    task.question.is_some()
                        || task.waiting_for_user.is_some()
                        || task.wait.as_ref().is_some_and(|wait| wait.until_ms > now)
                        || task
                            .progress
                            .as_ref()
                            .is_some_and(|progress| progress.done == progress.total)
                });
                Seen {
                    master: Some(&info.pane_id) == master.as_ref(),
                    pane_id: info.pane_id,
                    name,
                    status: info.agent_status,
                    rests,
                    unfinished,
                    last,
                    typed_ago_ms,
                }
            })
            .collect()
    }

    /// None while there is nothing to hold, let go of or go on with, so a runtime at
    /// rest is not woken.
    pub(crate) fn next_awake_look(&self, now: Instant) -> Option<Instant> {
        let held = self.awake.held() != crate::awake::Hold::default();
        let every = if held { LOOK_EVERY } else { REST_EVERY };
        let watches = held
            || self.awake.is_unsettled()
            || match self.awake.settings().mode {
                Mode::Always => true,
                Mode::Until(end) => now_ms() < end,
                Mode::Off | Mode::WhileWorking => false,
            }
            || self
                .state
                .terminals
                .values()
                .any(|terminal| terminal.state == crate::detect::AgentState::Working)
            || self.after_sleep.is_pending()
            || self
                .tasks
                .tasks()
                .iter()
                .any(|task| self.tasks.waits_for_its_job(&task.agent, now_ms()));
        watches.then(|| self.last_awake_look.map_or(now, |last| last + every))
    }

    pub(crate) fn look_at_awake(&mut self, now: Instant) -> Vec<Word> {
        if self.next_awake_look(now).is_none_or(|due| now < due) {
            return Vec::new();
        }
        self.last_awake_look = Some(now);
        // For a test that hangs the loop alone.
        #[cfg(debug_assertions)]
        if let Some(path) = std::env::var_os("ORCHESTRATOR_RT_TEST_HANG") {
            while std::path::Path::new(&path).exists() {
                std::thread::sleep(Duration::from_millis(50));
            }
        }
        let mut words = Vec::new();
        let seen = self.seen_by_after_sleep();
        let slept = crate::after_sleep::slept_ms();
        for act in self.after_sleep.look(&seen, now_ms(), slept) {
            match &act {
                Act::Prompt { pane_id, text, .. } => {
                    if self.prompt_pane(pane_id.clone(), text.clone()) {
                        self.after_sleep.did(&act);
                    }
                }
                Act::Person(text) => words.push(Word::Person(text.clone())),
            }
        }
        let works = !self.awake_holders().is_empty();
        let events = self.awake.look(works, now_ms());
        for step in self.awake.steps() {
            self.record_awake(step);
        }
        if events.contains(&Event::LetGo) {
            // The Mac may sleep from here on.
            self.save_session_now();
        }
        words.extend(events.into_iter().map(Word::Power));
        words
    }
}

fn why(why: Why) -> String {
    match why {
        Why::LowBattery => "low_battery",
        Why::OnBattery => "on_battery",
        Why::Hot => "hot",
        Why::NoWork => "no_work",
        Why::NotYet => "not_yet",
    }
    .into()
}

fn changed(
    mut settings: Settings,
    params: &AwakeSetParams,
    now_ms: u64,
) -> Result<Settings, &'static str> {
    // A time that is over has become this, and must not refuse another switch.
    if matches!(settings.mode, Mode::Until(end) if end <= now_ms) {
        settings.mode = Mode::WhileWorking;
    }
    settings.mode = match (params.mode, params.until_ms) {
        (None, None) => settings.mode,
        (Some(AwakeMode::Off), None) => Mode::Off,
        (Some(AwakeMode::WhileWorking), None) => Mode::WhileWorking,
        (Some(AwakeMode::Always), None) => Mode::Always,
        (Some(AwakeMode::Until), Some(end)) => Mode::Until(end),
        (Some(AwakeMode::Until), None) => return Err("until needs a time"),
        (_, Some(_)) => return Err("a time goes only with until"),
    };
    settings.display = params.display.unwrap_or(settings.display);
    settings.lid = params.lid.unwrap_or(settings.lid);
    settings.lid_on_battery = params.lid_on_battery.unwrap_or(settings.lid_on_battery);
    Ok(settings)
}

fn now_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |elapsed| elapsed.as_millis() as u64)
}

#[cfg(test)]
mod tests {
    use super::*;

    const NOW: u64 = 1_800_000_000_000;

    #[test]
    fn what_is_left_out_stays() {
        let before = Settings {
            mode: Mode::Always,
            display: true,
            lid: true,
            lid_on_battery: false,
        };
        assert_eq!(changed(before, &AwakeSetParams::default(), NOW), Ok(before));
        let params = AwakeSetParams {
            lid: Some(false),
            ..AwakeSetParams::default()
        };
        let after = changed(before, &params, NOW).unwrap();
        assert!(!after.lid && after.display && after.mode == Mode::Always);
    }

    #[test]
    fn a_time_goes_only_with_until() {
        for (mode, until_ms) in [
            (None, Some(NOW + 1)),
            (Some(AwakeMode::Always), Some(NOW + 1)),
            (Some(AwakeMode::Until), None),
        ] {
            let params = AwakeSetParams {
                mode,
                until_ms,
                ..AwakeSetParams::default()
            };
            assert!(changed(Settings::default(), &params, NOW).is_err());
        }
    }

    #[test]
    fn a_time_that_is_over_does_not_refuse_another_switch() {
        let before = Settings {
            mode: Mode::Until(NOW - 1),
            ..Settings::default()
        };
        let params = AwakeSetParams {
            display: Some(true),
            ..AwakeSetParams::default()
        };
        let after = changed(before, &params, NOW).unwrap();
        assert_eq!(after.mode, Mode::WhileWorking);
        assert!(after.display);
    }

    #[test]
    fn a_runtime_with_nothing_to_hold_is_not_woken() {
        let (_api_tx, api_rx) = tokio::sync::mpsc::unbounded_channel();
        let mut app = App::new(
            &crate::config::Config::default(),
            crate::app::AppPolicy::TEST,
            None,
            api_rx,
            crate::api::EventHub::default(),
        );
        let now = Instant::now();
        app.state.terminals.clear();
        assert_eq!(app.next_awake_look(now), None);
        app.awake
            .set(
                Settings {
                    mode: Mode::Always,
                    ..Settings::default()
                },
                0,
            )
            .unwrap();
        assert_eq!(app.next_awake_look(now), Some(now));
    }
}
