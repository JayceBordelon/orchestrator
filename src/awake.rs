//! Whether the Mac is kept awake while agents work. The runtime holds it, because
//! agents live there. What really holds is behind `PowerService`.

use std::io;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

pub(crate) mod guard;

const FILE_NAME: &str = "awake.json";
/// On battery nothing is held below this.
pub(crate) const FLOOR_PERCENT: u8 = 20;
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
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Event {
    Changed,
    /// Let go because the battery is low. Agents' states are written down for it.
    LetGo,
    /// The lid part was let go because the Mac is hot.
    TooHot,
    BatteryWarning,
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
}

impl<P: PowerService> Keeper<P> {
    /// A file that can not be read is off: nobody is kept awake by damage.
    pub(crate) fn open(power: P, dir: Option<&Path>) -> Self {
        let path = dir.map(|dir| dir.join(FILE_NAME));
        let off = Settings {
            mode: Mode::Off,
            ..Settings::default()
        };
        let settings = match path.as_deref().map(std::fs::read) {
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
        Self {
            power,
            settings,
            path,
            held: Hold::default(),
            warned: false,
            low: false,
            hot: false,
        }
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
        let hot = lid_wanted && self.power.is_hot();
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
        if hold != self.held || hold.lid {
            let held = self.power.hold(hold);
            if held != self.held {
                self.held = held;
                events.push(Event::Changed);
                if held != hold {
                    tracing::warn!(?hold, ?held, "sleep not held or released as asked");
                }
            }
        }
        events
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
