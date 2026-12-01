use super::*;
use std::cell::RefCell;
use std::rc::Rc;

const NOW: u64 = 1_800_000_000_000;
const HOUR: u64 = 60 * 60_000;

struct State {
    held: Hold,
    calls: u32,
    refuse: bool,
    no_lid: bool,
    lid: guard::State,
    can_lid: bool,
    source: Source,
    hot: bool,
}

#[derive(Clone)]
struct Fake(Rc<RefCell<State>>);

impl Fake {
    fn new() -> Self {
        Self(Rc::new(RefCell::new(State {
            held: Hold::default(),
            calls: 0,
            refuse: false,
            no_lid: false,
            lid: guard::State::Off,
            can_lid: false,
            source: Source::Mains,
            hot: false,
        })))
    }

    fn held(&self) -> Hold {
        self.0.borrow().held
    }

    fn on(&self, source: Source) {
        self.0.borrow_mut().source = source;
    }

    fn refuse(&self, refuse: bool) {
        self.0.borrow_mut().refuse = refuse;
    }

    fn hot(&self, hot: bool) {
        self.0.borrow_mut().hot = hot;
    }
}

impl PowerService for Fake {
    fn hold(&mut self, hold: Hold) -> Hold {
        let mut state = self.0.borrow_mut();
        state.calls += 1;
        if !state.refuse {
            state.held = hold;
        }
        if state.no_lid {
            state.held.lid = false;
        }
        state.held
    }

    fn source(&mut self) -> Source {
        self.0.borrow().source
    }

    fn is_hot(&mut self) -> bool {
        self.0.borrow().hot
    }

    fn lid_state(&self) -> guard::State {
        self.0.borrow().lid
    }

    fn has_lid(&self) -> bool {
        self.0.borrow().can_lid
    }
}

fn mode(mode: Mode) -> Settings {
    Settings {
        mode,
        ..Settings::default()
    }
}

fn with_lid(lid_on_battery: bool) -> Settings {
    Settings {
        mode: Mode::Always,
        lid: true,
        lid_on_battery,
        ..Settings::default()
    }
}

fn keeper(settings: Settings) -> (Keeper<Fake>, Fake) {
    let fake = Fake::new();
    let mut keeper = Keeper::open(fake.clone(), None);
    keeper.set(settings, NOW).unwrap();
    (keeper, fake)
}

/// A folder of its own, removed with the test.
struct Folder(PathBuf);

impl Folder {
    fn new(name: &str) -> Self {
        let path = std::env::temp_dir().join(format!("awake-{name}-{}", std::process::id()));
        std::fs::create_dir_all(&path).unwrap();
        Self(path)
    }
}

impl Drop for Folder {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

#[test]
fn every_mode_holds_only_when_it_should() {
    for (set, works, held) in [
        (Mode::Off, false, false),
        (Mode::Off, true, false),
        (Mode::WhileWorking, false, false),
        (Mode::WhileWorking, true, true),
        (Mode::Always, false, true),
        (Mode::Always, true, true),
        (Mode::Until(NOW + HOUR), false, true),
    ] {
        let (mut keeper, fake) = keeper(mode(set));
        keeper.look(works, NOW);
        assert_eq!(fake.held().system, held, "{set:?} {works}");
        assert_eq!(keeper.held(), fake.held());
        assert!(!fake.held().display && !fake.held().lid);
    }
}

#[test]
fn the_default_is_while_agents_work_and_nothing_else() {
    let settings = Keeper::open(Fake::new(), None).settings();
    assert_eq!(settings, mode(Mode::WhileWorking));
    assert!(!settings.display && !settings.lid && !settings.lid_on_battery);
}

#[test]
fn it_is_released_at_the_first_look_after_the_last_agent() {
    let (mut keeper, fake) = keeper(mode(Mode::WhileWorking));
    assert_eq!(keeper.look(true, NOW), [Event::Changed]);
    assert_eq!(keeper.look(true, NOW), []);
    assert_eq!(keeper.look(false, NOW), [Event::Changed]);
    assert_eq!(fake.held(), Hold::default());
    assert_eq!(fake.0.borrow().calls, 2);
}

#[test]
fn a_time_ends_and_then_it_is_while_agents_work() {
    let (mut keeper, fake) = keeper(mode(Mode::Until(NOW + HOUR)));
    keeper.look(false, NOW + HOUR - 1);
    assert!(fake.held().system);
    keeper.look(false, NOW + HOUR);
    assert!(!fake.held().system);
    keeper.look(true, NOW + 2 * HOUR);
    assert!(fake.held().system);
}

#[test]
fn a_time_in_the_past_or_too_far_is_refused_and_a_clock_set_back_does_not_stretch_it() {
    let (mut keeper, fake) = keeper(mode(Mode::Off));
    for end in [0, NOW, NOW + MAX_TIME_MS + 1, u64::MAX] {
        assert!(keeper.set(mode(Mode::Until(end)), NOW).is_err(), "{end}");
        assert_eq!(keeper.settings(), mode(Mode::Off));
    }
    keeper
        .set(mode(Mode::Until(NOW + MAX_TIME_MS)), NOW)
        .unwrap();
    keeper.look(false, 0);
    assert!(!fake.held().system);
}

#[test]
fn the_display_is_held_only_with_the_system() {
    let (mut keeper, fake) = keeper(Settings {
        display: true,
        ..mode(Mode::WhileWorking)
    });
    keeper.look(true, NOW);
    assert!(fake.held().display);
    keeper.look(false, NOW);
    assert!(!fake.held().display);
}

#[test]
fn the_lid_on_battery_asks_for_its_own_switch() {
    for (on_battery, own_switch, held) in [
        (false, false, true),
        (false, true, true),
        (true, false, false),
        (true, true, true),
    ] {
        let (mut keeper, fake) = keeper(with_lid(own_switch));
        if on_battery {
            fake.on(Source::Battery(Some(80)));
        }
        keeper.look(true, NOW);
        assert_eq!(fake.held().lid, held, "{on_battery} {own_switch}");
        assert!(fake.held().system);
    }
}

#[test]
fn heat_lets_go_of_the_lid_alone() {
    let (mut keeper, fake) = keeper(with_lid(false));
    keeper.look(true, NOW);
    assert!(fake.held().lid);
    fake.hot(true);
    assert_eq!(keeper.look(true, NOW), [Event::TooHot, Event::Changed]);
    assert!(!fake.held().lid && fake.held().system);
    assert_eq!(keeper.look(true, NOW), []);
    assert_eq!(keeper.lid_why(), Some(Why::Hot));
    // Finding 78. Cool only after a minute, and said once.
    for step in 0..10 {
        fake.hot(step % 2 == 0);
        assert_eq!(keeper.look(true, NOW + step * 5_000), [], "{step}");
    }
    let cool = NOW + 45_000;
    assert_eq!(keeper.look(true, cool + 59_000), []);
    assert_eq!(keeper.look(true, cool + 60_000), [Event::Changed]);
    assert!(fake.held().lid);
    assert_eq!(keeper.lid_why(), None);
}

#[test]
fn heat_is_not_told_without_the_lid() {
    let (mut keeper, fake) = keeper(mode(Mode::Always));
    fake.hot(true);
    assert_eq!(keeper.look(true, NOW), [Event::Changed]);
}

#[test]
fn on_battery_nothing_is_held_below_the_floor_whatever_is_switched_on() {
    for set in [Mode::WhileWorking, Mode::Always, Mode::Until(NOW + HOUR)] {
        for percent in 0..=100 {
            let (mut keeper, fake) = keeper(Settings {
                display: true,
                ..Settings {
                    mode: set,
                    ..with_lid(true)
                }
            });
            fake.on(Source::Battery(Some(percent)));
            keeper.look(true, NOW);
            let held = percent >= FLOOR_PERCENT;
            assert_eq!(
                fake.held(),
                Hold {
                    system: held,
                    display: held,
                    lid: held
                },
                "{set:?} {percent}"
            );
        }
    }
}

#[test]
fn a_battery_that_does_not_say_how_full_it_is_is_low() {
    let (mut keeper, fake) = keeper(mode(Mode::Always));
    fake.on(Source::Battery(None));
    assert_eq!(keeper.look(true, NOW), [Event::LetGo]);
    assert_eq!(fake.held(), Hold::default());
}

#[test]
fn letting_go_is_said_once_and_the_charger_takes_hold_again() {
    let (mut keeper, fake) = keeper(mode(Mode::WhileWorking));
    fake.on(Source::Battery(Some(20)));
    keeper.look(true, NOW);
    fake.on(Source::Battery(Some(19)));
    assert_eq!(keeper.look(true, NOW), [Event::LetGo, Event::Changed]);
    assert_eq!(keeper.look(true, NOW), []);
    fake.on(Source::Mains);
    assert_eq!(keeper.look(true, NOW), [Event::Changed]);
}

#[test]
fn the_warning_comes_once_per_time_on_battery_and_only_while_agents_work() {
    let (mut keeper, fake) = keeper(mode(Mode::Off));
    fake.on(Source::Battery(Some(39)));
    assert_eq!(keeper.look(false, NOW), []);
    assert_eq!(keeper.look(true, NOW), [Event::BatteryWarning]);
    assert_eq!(keeper.look(true, NOW), []);
    fake.on(Source::Mains);
    keeper.look(true, NOW);
    fake.on(Source::Battery(Some(40)));
    assert_eq!(keeper.look(true, NOW), []);
    fake.on(Source::Battery(Some(39)));
    assert_eq!(keeper.look(true, NOW), [Event::BatteryWarning]);
}

#[test]
fn a_refusal_is_tried_again_and_never_shown_as_done() {
    let (mut keeper, fake) = keeper(mode(Mode::Always));
    fake.refuse(true);
    assert_eq!(keeper.look(false, NOW), []);
    assert_eq!(keeper.held(), Hold::default());
    fake.refuse(false);
    assert_eq!(keeper.look(false, NOW), [Event::Changed]);
    fake.refuse(true);
    keeper.set(mode(Mode::Off), NOW).unwrap();
    assert_eq!(keeper.look(false, NOW), []);
    assert!(keeper.held().system, "not released, so not said to be");
    fake.refuse(false);
    assert_eq!(keeper.look(false, NOW), [Event::Changed]);
    assert_eq!(fake.held(), Hold::default());
}

#[test]
fn what_is_held_beside_a_refused_part_is_known_and_released() {
    let (mut keeper, fake) = keeper(with_lid(false));
    fake.0.borrow_mut().no_lid = true;
    assert_eq!(keeper.look(true, NOW), [Event::Changed]);
    assert!(keeper.held().system && !keeper.held().lid);
    assert_eq!(keeper.look(true, NOW), []);
    keeper.set(mode(Mode::Off), NOW).unwrap();
    assert_eq!(keeper.look(true, NOW), [Event::Changed]);
    assert_eq!(fake.held(), Hold::default());
}

#[test]
fn the_settings_outlive_a_restart_and_damage_is_off() {
    let folder = Folder::new("restart");
    let mut first = Keeper::open(Fake::new(), Some(&folder.0));
    let set = Settings {
        mode: Mode::Until(NOW + HOUR),
        ..with_lid(true)
    };
    first.set(set, NOW).unwrap();
    // Finding 72. All but the lid, which the person switches on again.
    let kept = Settings {
        lid: false,
        lid_on_battery: false,
        ..set
    };
    let mut next = Keeper::open(Fake::new(), Some(&folder.0));
    assert_eq!(next.settings(), kept);
    next.take_over(true, false);
    assert!(next.settings().lid && !next.settings().lid_on_battery);
    for bytes in [
        "",
        "{",
        "null",
        r#"{"mode":"ALWAYS"}"#,
        r#"{"mode":1}"#,
        r#"{"mode":{"until":-1}}"#,
        r#"{"mode":{"until":1e99}}"#,
        r#"{"mode":"always","lid":"yes"}"#,
        r#"{"mode":"always","more":true}"#,
        "\u{202e}always",
    ] {
        std::fs::write(folder.0.join(FILE_NAME), bytes).unwrap();
        let mut keeper = Keeper::open(Fake::new(), Some(&folder.0));
        assert_eq!(keeper.settings(), mode(Mode::Off), "{bytes}");
        keeper.look(true, NOW);
        assert_eq!(keeper.held(), Hold::default(), "{bytes}");
    }
}

#[cfg(unix)]
#[test]
fn the_file_is_readable_by_the_user_alone() {
    use std::os::unix::fs::PermissionsExt as _;
    let folder = Folder::new("private");
    let mut keeper = Keeper::open(Fake::new(), Some(&folder.0));
    keeper.set(mode(Mode::Always), NOW).unwrap();
    let mode = std::fs::metadata(folder.0.join(FILE_NAME))
        .unwrap()
        .permissions()
        .mode();
    assert_eq!(mode & 0o777, 0o600);
}

#[test]
fn what_can_not_be_saved_is_not_set() {
    let mut keeper = Keeper::open(Fake::new(), Some(Path::new("/nonexistent/awake")));
    assert!(keeper.set(mode(Mode::Always), NOW).is_err());
    assert_eq!(keeper.settings(), mode(Mode::WhileWorking));
}

#[test]
fn two_runtimes_hold_on_their_own() {
    let (mut one, first) = keeper(mode(Mode::WhileWorking));
    let (mut two, second) = keeper(mode(Mode::WhileWorking));
    one.look(true, NOW);
    two.look(true, NOW);
    one.look(false, NOW);
    assert!(!first.held().system);
    assert!(second.held().system);
}

/// Finding 78.
#[test]
fn a_battery_at_the_floor_by_turns_lets_go_once() {
    let (mut keeper, fake) = keeper(mode(Mode::Always));
    let at = |fake: &Fake, percent| fake.on(Source::Battery(Some(percent)));
    at(&fake, 30);
    keeper.look(false, NOW);
    let mut told = 0;
    for percent in [19, 20, 19, 20, 24, 19, 24] {
        at(&fake, percent);
        told += keeper
            .look(false, NOW)
            .iter()
            .filter(|event| **event == Event::LetGo)
            .count();
        assert!(!fake.held().system, "{percent}");
    }
    assert_eq!(told, 1);
    assert_eq!(keeper.system_why(), Some(Why::LowBattery));
    at(&fake, 25);
    assert_eq!(keeper.look(false, NOW), [Event::Changed]);
}

/// Finding 73.
#[test]
fn what_is_chosen_and_not_held_says_why() {
    let (mut keeper, fake) = keeper(with_lid(false));
    keeper.look(false, NOW);
    assert_eq!((keeper.system_why(), keeper.lid_why()), (None, None));
    fake.on(Source::Battery(Some(80)));
    let events = keeper.look(false, NOW);
    assert!(events.contains(&Event::LidNotHeld), "{events:?}");
    assert_eq!(keeper.lid_why(), Some(Why::OnBattery));
    fake.on(Source::Battery(Some(10)));
    keeper.look(false, NOW);
    assert_eq!(keeper.system_why(), Some(Why::LowBattery));
    assert_eq!(keeper.lid_why(), Some(Why::LowBattery));
    fake.on(Source::Mains);
    fake.0.borrow_mut().no_lid = true;
    keeper.look(false, NOW);
    assert_eq!(keeper.lid_why(), Some(Why::NotYet));
    keeper.set(mode(Mode::WhileWorking), NOW).unwrap();
    keeper.look(false, NOW);
    assert_eq!(keeper.system_why(), Some(Why::NoWork));
    assert_eq!(keeper.lid_why(), None, "not chosen");
    keeper.set(mode(Mode::Off), NOW).unwrap();
    keeper.look(true, NOW);
    assert_eq!(keeper.system_why(), None);
}

/// Findings 71 and 76. Told at once, also with nothing to hold, and again.
#[test]
fn a_lid_that_is_not_released_is_told_again_and_again() {
    for (can_lid, word) in [(true, Event::NotReleased), (false, Event::NeedsRestart)] {
        let (mut keeper, fake) = keeper(mode(Mode::Off));
        assert!(!keeper.is_unsettled());
        fake.0.borrow_mut().can_lid = can_lid;
        fake.0.borrow_mut().lid = guard::State::NotReleased;
        assert!(keeper.is_unsettled(), "looked at though nothing is held");
        assert_eq!(keeper.look(false, NOW), [word]);
        assert!(!keeper.is_unsettled());
        assert_eq!(keeper.look(false, NOW + SAY_AGAIN_MS - 1), []);
        assert_eq!(keeper.look(false, NOW + SAY_AGAIN_MS), [word]);
        fake.0.borrow_mut().lid = guard::State::Off;
        assert_eq!(keeper.look(false, NOW + SAY_AGAIN_MS + 1), []);
        fake.0.borrow_mut().lid = guard::State::NotReleased;
        assert_eq!(keeper.look(false, NOW + SAY_AGAIN_MS + 2), [word]);
    }
}

/// Finding 76. A build that can not clear, where another left the mark.
#[test]
fn a_mark_that_nobody_here_can_clear_is_seen() {
    let folder = Folder::new("mark");
    assert_eq!(guard::Guard::open(&folder.0).state(), guard::State::Off);
    std::fs::write(folder.0.join("lid-held"), "").unwrap();
    let guard = guard::Guard::open(&folder.0);
    assert_eq!(guard.state(), guard::State::NotReleased);
    assert!(folder.0.join("lid-held").exists(), "kept for who can");
}
