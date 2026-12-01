//! Whether the Mac is kept awake while agents work. The runtime holds it, because
//! agents live there. What really holds is behind `PowerService`.

use std::io;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

pub(crate) mod guard;

const FILE_NAME: &str = "awake.json";
/// On battery nothing is held below this.
pub(crate) const FLOOR_PERCENT: u8 = 20;
/// And nothing again before it is this much above.
const BACK_PERCENT: u8 = 5;
const COOL_MS: u64 = 60_000;
const SAY_AGAIN_MS: u64 = 5 * 60_000;
/// On battery the person hears of it once while agents work.
pub(crate) const WARN_PERCENT: u8 = 40;
/// Longest time that can be asked for.
pub(crate) const MAX_TIME_MS: u64 = 7 * 24 * 60 * 60_000;

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub(crate) enum Mode {
    Off,
    #[default]
    WhileWorking,
    Always,
    /// Until this moment, in milliseconds since 1970. Then while agents work.
    Until(u64),
}

/// What only the person changes. Everything beside the mode is off until then.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub(crate) struct Settings {
    pub(crate) mode: Mode,
    pub(crate) display: bool,
    pub(crate) lid: bool,
    pub(crate) lid_on_battery: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Source {
    Mains,
    /// The percentage, unless the Mac does not say.
    Battery(Option<u8>),
}

/// What is held. The default is nothing.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub(crate) struct Hold {
    pub(crate) system: bool,
    pub(crate) display: bool,
    pub(crate) lid: bool,
}

pub(crate) trait PowerService {
    /// Says what is really held, which may be less, or more when a release failed.
    fn hold(&mut self, hold: Hold) -> Hold;
    fn source(&mut self) -> Source;
    /// Serious or critical.
    fn is_hot(&mut self) -> bool;
    fn has_lid(&self) -> bool {
        false
    }
    fn lid_state(&self) -> guard::State {
        guard::State::Off
    }
    /// Something was left on by another process and nobody looked yet.
    fn is_unsettled(&self) -> bool {
        false
    }
    /// What was done about the lid, for the journal.
    fn steps(&mut self) -> Vec<&'static str> {
        Vec::new()
    }
}

/// Where nothing can be held, and in tests.
pub(crate) struct NoPower;

impl PowerService for NoPower {
    fn hold(&mut self, _hold: Hold) -> Hold {
        Hold::default()
    }

    fn source(&mut self) -> Source {
        Source::Mains
    }

    fn is_hot(&mut self) -> bool {
        false
    }
}

impl PowerService for Box<dyn PowerService> {
    fn hold(&mut self, hold: Hold) -> Hold {
        (**self).hold(hold)
    }

    fn source(&mut self) -> Source {
        (**self).source()
    }

    fn is_hot(&mut self) -> bool {
        (**self).is_hot()
    }

    fn has_lid(&self) -> bool {
        (**self).has_lid()
    }

    fn lid_state(&self) -> guard::State {
        (**self).lid_state()
    }

    fn is_unsettled(&self) -> bool {
        (**self).is_unsettled()
    }

    fn steps(&mut self) -> Vec<&'static str> {
        (**self).steps()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Event {
    Changed,
    /// Let go because the battery is low. Agents' states are written down for it.
    LetGo,
    /// The lid part was let go because the Mac is hot.
    TooHot,
    BatteryWarning,
    /// The lid could not be released. It is told again every few minutes.
    NotReleased,
    /// The same, and this build can not do it.
    NeedsRestart,
    /// The lid is chosen and is not held, so closing it lets the Mac sleep.
    LidNotHeld,
}

/// Why something chosen is not held.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Why {
    LowBattery,
    OnBattery,
    Hot,
    /// Nobody works.
    NoWork,
    /// Asked for and not there yet, or refused.
    NotYet,
}

/// What the server shows to the person.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum Word {
    Power(Event),
    Person(String),
}

pub(crate) struct Keeper<P> {
    power: P,
    settings: Settings,
    path: Option<PathBuf>,
    held: Hold,
    warned: bool,
    low: bool,
    hot: bool,
    cool_since: Option<u64>,
    lid_why: Option<Why>,
    system_why: Option<Why>,
    lid_was_held: bool,
    not_released_told: Option<u64>,
}

impl<P: PowerService> Keeper<P> {
    /// A file that can not be read is off: nobody is kept awake by damage.
    pub(crate) fn open(power: P, dir: Option<&Path>) -> Self {
        let path = dir.map(|dir| dir.join(FILE_NAME));
        let off = Settings {
            mode: Mode::Off,
            ..Settings::default()
        };
        let mut settings = match path.as_deref().map(std::fs::read) {
            None => Settings::default(),
            Some(Err(err)) if err.kind() == io::ErrorKind::NotFound => Settings::default(),
            Some(Ok(bytes)) => serde_json::from_slice(&bytes).unwrap_or_else(|err| {
                tracing::warn!(%err, "awake setting not readable, off");
                off
            }),
            Some(Err(err)) => {
                tracing::warn!(%err, "awake setting not read, off");
                off
            }
        };
        // The person switches the lid on again after each start.
        settings.lid = false;
        settings.lid_on_battery = false;
        Self {
            power,
            settings,
            path,
            held: Hold::default(),
            warned: false,
            low: false,
            hot: false,
            cool_since: None,
            lid_why: None,
            system_why: None,
            lid_was_held: false,
            not_released_told: None,
        }
    }

    /// What a runtime that hands over says itself, because any program of the user can
    /// write the file.
    pub(crate) fn take_over(&mut self, lid: bool, lid_on_battery: bool) {
        self.settings.lid = lid;
        self.settings.lid_on_battery = lid_on_battery;
    }

    pub(crate) fn lid_why(&self) -> Option<Why> {
        self.lid_why
    }

    pub(crate) fn system_why(&self) -> Option<Why> {
        self.system_why
    }

    pub(crate) fn lid_state(&self) -> guard::State {
        self.power.lid_state()
    }

    /// Something to look at, whether agents work or not.
    pub(crate) fn is_unsettled(&self) -> bool {
        self.power.is_unsettled()
            || (self.power.lid_state() == guard::State::NotReleased
                && self.not_released_told.is_none())
    }

    pub(crate) fn steps(&mut self) -> Vec<&'static str> {
        self.power.steps()
    }

    pub(crate) fn settings(&self) -> Settings {
        self.settings
    }

    pub(crate) fn has_lid(&self) -> bool {
        self.power.has_lid()
    }

    pub(crate) fn held(&self) -> Hold {
        self.held
    }

    /// Only after the caller was found to be the person. Saved first, so what is
    /// shown is what a restart finds.
    pub(crate) fn set(&mut self, settings: Settings, now_ms: u64) -> io::Result<()> {
        if let Mode::Until(end) = settings.mode {
            if end <= now_ms || end - now_ms > MAX_TIME_MS {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidInput,
                    "the time must be in the next seven days",
                ));
            }
        }
        if let Some(path) = &self.path {
            let temp = path.with_extension("json.tmp");
            let bytes = serde_json::to_vec(&settings).map_err(io::Error::other)?;
            write_private(&temp, &bytes)?;
            std::fs::rename(&temp, path)?;
        }
        self.settings = settings;
        Ok(())
    }

    pub(crate) fn look(&mut self, agents_work: bool, now_ms: u64) -> Vec<Event> {
        let mut events = Vec::new();
        let wanted = match self.settings.mode {
            Mode::Off => false,
            Mode::WhileWorking => agents_work,
            Mode::Always => true,
            // A clock that was set back must not make it longer than was allowed.
            Mode::Until(end) => agents_work || (now_ms < end && end - now_ms <= MAX_TIME_MS),
        };
        let source = self.power.source();
        let on_battery = source != Source::Mains;
        let low = match source {
            Source::Mains => false,
            // Not knowing is not a reason to run a battery down.
            Source::Battery(None) => true,
            // Once let go, not taken hold of at every step up and down.
            Source::Battery(Some(percent)) if self.low => percent < FLOOR_PERCENT + BACK_PERCENT,
            Source::Battery(Some(percent)) => percent < FLOOR_PERCENT,
        };
        if !on_battery {
            self.warned = false;
        }
        if low && wanted && !self.low {
            events.push(Event::LetGo);
        }
        self.low = low && (wanted || self.low);
        if let Source::Battery(Some(percent)) = source {
            if agents_work && !low && percent < WARN_PERCENT && !self.warned {
                self.warned = true;
                events.push(Event::BatteryWarning);
            }
        }
        let system = wanted && !low;
        let lid_wanted =
            system && self.settings.lid && (!on_battery || self.settings.lid_on_battery);
        let hot = lid_wanted && self.is_hot(now_ms);
        if hot && !self.hot {
            events.push(Event::TooHot);
        }
        self.hot = hot;
        let hold = Hold {
            system,
            display: system && self.settings.display,
            lid: lid_wanted && !hot,
        };
        // The lid's guard must hear it again and again.
        if hold != self.held || hold.lid || self.power.is_unsettled() {
            let held = self.power.hold(hold);
            if held != self.held {
                self.held = held;
                events.push(Event::Changed);
                if held != hold {
                    tracing::warn!(?hold, ?held, "sleep not held or released as asked");
                }
            }
        }
        self.system_why = if self.held.system || self.settings.mode == Mode::Off {
            None
        } else if low {
            Some(Why::LowBattery)
        } else if !wanted {
            Some(Why::NoWork)
        } else {
            Some(Why::NotYet)
        };
        self.lid_why = if self.held.lid || !self.settings.lid {
            None
        } else if self.system_why.is_some() || self.settings.mode == Mode::Off {
            self.system_why
        } else if on_battery && !self.settings.lid_on_battery {
            Some(Why::OnBattery)
        } else if hot {
            Some(Why::Hot)
        } else {
            Some(Why::NotYet)
        };
        // Said where nothing else says it.
        let lost = std::mem::replace(&mut self.lid_was_held, self.held.lid) && !self.held.lid;
        if lost && matches!(self.lid_why, Some(Why::OnBattery | Why::NotYet)) {
            events.push(Event::LidNotHeld);
        }
        if self.power.lid_state() == guard::State::NotReleased {
            let due = self
                .not_released_told
                .is_none_or(|told| now_ms.saturating_sub(told) >= SAY_AGAIN_MS);
            if due {
                self.not_released_told = Some(now_ms);
                events.push(if self.power.has_lid() {
                    Event::NotReleased
                } else {
                    Event::NeedsRestart
                });
            }
        } else {
            self.not_released_told = None;
        }
        events
    }

    /// Cool only after it was cool for a while.
    fn is_hot(&mut self, now_ms: u64) -> bool {
        if self.power.is_hot() {
            self.cool_since = None;
            return true;
        }
        if !self.hot {
            return false;
        }
        let since = *self.cool_since.get_or_insert(now_ms);
        now_ms.saturating_sub(since) < COOL_MS
    }
}

fn write_private(path: &Path, bytes: &[u8]) -> io::Result<()> {
    use std::io::Write as _;
    let _ = std::fs::remove_file(path);
    let mut options = std::fs::OpenOptions::new();
    options.create_new(true).write(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt as _;
        options.mode(0o600);
    }
    let mut file = options.open(path)?;
    file.write_all(bytes)?;
    file.sync_all()
}

#[cfg(test)]
mod tests;
