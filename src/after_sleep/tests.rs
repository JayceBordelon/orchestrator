use super::*;

const HOUR: u64 = 60 * 60_000;

fn agent(name: &str, status: AgentStatus) -> Seen {
    Seen {
        pane_id: format!("p-{name}"),
        name: name.into(),
        status,
        rests: false,
        unfinished: false,
        master: name == "master",
        last: Last::Ended,
        typed_ago_ms: None,
    }
}

/// Idle, with the error of a cut off turn on its screen.
fn cut(name: &str) -> Seen {
    Seen {
        last: Last::Cut,
        ..agent(name, Idle)
    }
}

fn unfinished(name: &str) -> Seen {
    Seen {
        unfinished: true,
        ..cut(name)
    }
}

use AgentStatus::{Blocked, Done, Idle, Working};

struct Rig {
    after: AfterSleep,
    now: u64,
    slept: u64,
    prompts: Vec<(u64, String)>,
    person: Vec<String>,
}

impl Rig {
    fn new() -> Self {
        Self {
            after: AfterSleep::default(),
            now: HOUR,
            slept: 0,
            prompts: Vec::new(),
            person: Vec::new(),
        }
    }

    fn look(&mut self, seen: &[Seen]) {
        for act in self.after.look(seen, self.now, self.slept) {
            self.after.did(&act);
            match act {
                Act::Prompt { pane_id, .. } => self.prompts.push((self.now, pane_id)),
                Act::Person(text) => self.person.push(text),
            }
        }
    }

    /// Looks every five seconds and delivers everything.
    fn run(&mut self, seen: &[Seen], ms: u64) {
        let end = self.now + ms;
        while self.now < end {
            self.now += 5_000;
            self.look(seen);
        }
    }

    fn sleep(&mut self, before: &[Seen]) {
        self.look(before);
        self.now += 8 * HOUR;
        self.slept += 8 * HOUR;
    }

    fn panes(&self) -> Vec<&str> {
        self.prompts.iter().map(|(_, pane)| pane.as_str()).collect()
    }
}

#[test]
fn a_cut_off_agent_goes_on_and_the_person_hears_of_it() {
    let mut rig = Rig::new();
    rig.sleep(&[agent("one", Working)]);
    rig.run(&[cut("one")], 35_000);
    assert_eq!(rig.panes(), ["p-one"]);
    assert_eq!(rig.person.len(), 1, "{:?}", rig.person);
    assert!(rig.person[0].contains("one"));
}

/// Finding 74. It worked at the sleep and ended its turn by itself.
#[test]
fn one_that_finished_is_not_told_to_go_on() {
    for status in [Idle, Done] {
        let mut rig = Rig::new();
        rig.sleep(&[agent("one", Working)]);
        rig.run(&[agent("one", status)], HOUR);
        let mut open = agent("two", status);
        open.unfinished = true;
        rig.sleep(&[agent("two", Working)]);
        rig.run(&[open], HOUR);
        assert!(rig.prompts.is_empty() && rig.person.is_empty());
    }
}

/// Finding 74. An error long after its own end is not the sleep's.
#[test]
fn an_error_after_it_went_on_by_itself_is_not_the_sleeps() {
    let mut rig = Rig::new();
    rig.sleep(&[agent("one", Working)]);
    rig.run(&[agent("one", Idle)], 60_000);
    rig.run(&[agent("one", Working)], 60_000);
    rig.run(&[cut("one")], HOUR);
    assert!(rig.prompts.is_empty());
}

/// Finding 74. Whoever types there has it in hand, Escape included.
#[test]
fn one_that_was_typed_to_after_the_wake_is_left_alone() {
    let mut rig = Rig::new();
    rig.sleep(&[agent("one", Working)]);
    rig.run(&[cut("one")], 10_000);
    let mut typed = cut("one");
    typed.typed_ago_ms = Some(1_000);
    rig.run(&[typed], 5_000);
    rig.run(&[cut("one")], HOUR);
    assert!(rig.prompts.is_empty() && rig.person.is_empty());
}

#[test]
fn keys_from_before_the_sleep_do_not_count() {
    let mut rig = Rig::new();
    rig.sleep(&[agent("one", Working)]);
    for _ in 0..7 {
        rig.now += 5_000;
        let mut seen = cut("one");
        // The clock of keys stands still in a sleep.
        seen.typed_ago_ms = Some(40_000 + rig.now - 9 * HOUR);
        rig.look(&[seen]);
    }
    assert_eq!(rig.panes(), ["p-one"]);
}

/// Finding 74. Master is never prompted, the person is told at once.
#[test]
fn of_a_cut_off_master_the_person_is_told_at_once_and_once() {
    let mut rig = Rig::new();
    rig.sleep(&[agent("master", Working)]);
    rig.run(&[cut("master")], 5_000);
    assert_eq!(rig.person, ["The orchestrator was cut off by the sleep."]);
    rig.run(&[cut("master")], HOUR);
    assert_eq!(rig.person.len(), 1);
    assert!(rig.prompts.is_empty());
}

/// Finding 74. A loop that stood still is no sleep.
#[test]
fn a_wall_clock_gap_without_a_sleep_is_nothing() {
    let mut rig = Rig::new();
    rig.look(&[agent("one", Working)]);
    rig.now += 8 * HOUR;
    rig.run(&[cut("one")], HOUR);
    assert!(rig.prompts.is_empty());
}

#[test]
fn a_short_sleep_is_nothing() {
    let mut rig = Rig::new();
    rig.look(&[agent("one", Working)]);
    rig.slept += 59_000;
    rig.run(&[cut("one")], HOUR);
    assert!(rig.prompts.is_empty());
}

#[test]
fn only_who_worked_before_the_sleep_is_continued() {
    for before in [Idle, Done, Blocked] {
        let mut rig = Rig::new();
        rig.sleep(&[agent("one", before)]);
        rig.run(&[cut("one")], HOUR);
        assert!(rig.prompts.is_empty());
    }
}

#[test]
fn who_works_asks_or_rests_after_the_sleep_is_left_alone() {
    let mut rig = Rig::new();
    rig.sleep(&["works", "asks", "rests"].map(|name| agent(name, Working)));
    let mut seen = [cut("works"), cut("asks"), cut("rests")];
    seen[0].status = Working;
    seen[1].status = Blocked;
    seen[2].rests = true;
    rig.run(&seen, HOUR);
    assert!(rig.prompts.is_empty());
}

#[test]
fn without_work_left_it_is_told_once_and_then_the_person() {
    let mut rig = Rig::new();
    rig.sleep(&[agent("one", Working)]);
    rig.run(&[cut("one")], HOUR);
    assert_eq!(rig.panes(), ["p-one"]);
    let last: Vec<_> = rig.person.iter().filter(|t| t.contains("stands")).collect();
    assert_eq!(last.len(), 1, "{:?}", rig.person);
}

#[test]
fn with_work_left_it_is_told_three_times_with_longer_waits_and_then_the_person() {
    let mut rig = Rig::new();
    rig.sleep(&[agent("one", Working)]);
    let start = rig.now;
    rig.run(&[unfinished("one")], HOUR);
    let at: Vec<_> = rig.prompts.iter().map(|(at, _)| at - start).collect();
    assert_eq!(at.len(), 3, "{at:?}");
    assert!(at[0] >= 20_000 && at[1] - at[0] >= 60_000 && at[2] - at[1] >= 180_000);
    let last: Vec<_> = rig.person.iter().filter(|t| t.contains("stands")).collect();
    assert_eq!(last.len(), 1, "{:?}", rig.person);
}

#[test]
fn a_prompt_that_was_not_delivered_comes_again() {
    let mut rig = Rig::new();
    rig.sleep(&[agent("one", Working)]);
    rig.after.look(&[cut("one")], rig.now, rig.slept);
    for _ in 0..2 {
        rig.now += 30_000;
        let acts = rig.after.look(&[cut("one")], rig.now, rig.slept);
        assert!(matches!(acts[..], [Act::Prompt { .. }]), "{acts:?}");
    }
}

#[test]
fn a_gone_agent_is_forgotten_and_a_pane_with_its_number_is_not_prompted() {
    let mut rig = Rig::new();
    rig.sleep(&[agent("one", Working)]);
    rig.look(&[]);
    rig.run(&[cut("one")], HOUR);
    assert!(rig.prompts.is_empty());
}

#[test]
fn many_sleeps_in_a_row_do_not_add_up() {
    let mut rig = Rig::new();
    for _ in 0..10 {
        rig.sleep(&[agent("one", Working)]);
    }
    rig.run(&[unfinished("one")], HOUR);
    assert_eq!(rig.prompts.len(), 3, "{:?}", rig.prompts);
}

/// Nobody looks while nothing works, so who ended before must not be remembered.
#[test]
fn a_rest_between_two_works_is_no_sleep() {
    let mut rig = Rig::new();
    rig.look(&[agent("one", Working)]);
    assert!(rig.after.is_pending(), "looked at once more");
    rig.look(&[agent("one", Idle)]);
    assert!(!rig.after.is_pending());
    rig.now += 3 * HOUR;
    rig.slept += 3 * HOUR;
    rig.look(&[agent("two", Working), agent("one", Idle)]);
    rig.run(&[cut("one"), cut("two")], HOUR);
    assert!(rig.prompts.is_empty());
}

#[test]
fn the_screen_of_a_cut_off_turn() {
    let error = "API Error: Your computer went to sleep mid-response. The response above may be incomplete.";
    for screen in [
        format!("⏺ Reading.\n  ⎿  {error}\n\n❯ \n  ? for shortcuts"),
        format!(
            "⏺ Reading.\n  ⎿  {}\n     The response above may be incomplete.\n\n────\n❯ \n────",
            &error[..52]
        ),
        "⏺ Bash(x)\n  ⎿  ok\n  ⎿  API Error: Connection error.\n❯ ".into(),
    ] {
        assert_eq!(last_on_screen(&screen), Last::Cut, "{screen}");
    }
    for screen in [
        // Ended its turn after an error of before.
        format!("  ⎿  {error}\n⏺ Done, all tests pass.\n❯ "),
        // Told already, and nothing new since.
        format!("  ⎿  {error}\n❯ [Orchestrator] The Mac slept for 8 h.\n"),
        // The person stopped it.
        format!("  ⎿  {error}\n  ⎿  Interrupted · What should Claude do instead?\n❯ "),
        // Finding 99. An answer that speaks of one, also where a line begins with it.
        "⏺ The log says: API Error twice.\n❯ ".into(),
        format!("⏺ Summary:\n  {error}\n  is now tried again.\n❯ "),
        format!("⏺ Summary:\n  > {error}\n  - {error}\n❯ "),
        // The person's own words.
        format!("⏺ Done.\n❯ {error}\n"),
        "⏺ Done.\n❯ ".into(),
        String::new(),
    ] {
        assert_eq!(last_on_screen(&screen), Last::Ended, "{screen}");
    }
    for (line, last) in [
        ("Not logged in · Please run /login", Last::NotLoggedIn),
        ("API Error: 529 is now retried", Last::Unknown),
        ("API Error: 500 Overloaded", Last::Unknown),
        ("an error of a newer version", Last::Unknown),
    ] {
        assert_eq!(
            last_on_screen(&format!("⏺ Bash(x)\n  ⎿  {line}\n❯ ")),
            last,
            "{line}"
        );
        assert_eq!(
            last_on_screen(&format!("  ⎿  {line}\n⏺ Done.\n❯ ")),
            Last::Ended
        );
    }
}

/// Finding 101. What we do not know, and what a prompt does not help, the person hears of.
#[test]
fn an_unknown_error_is_told_to_the_person_once_and_nobody_is_prompted() {
    for (last, words) in [
        (Last::NotLoggedIn, "is not logged in after the sleep."),
        (Last::Unknown, "may be cut off by the sleep."),
    ] {
        for name in ["one", "master"] {
            let mut rig = Rig::new();
            rig.sleep(&[agent(name, Working)]);
            let mut seen = unfinished(name);
            seen.last = last;
            rig.run(&[seen], HOUR);
            assert!(rig.prompts.is_empty(), "{last:?} {name}");
            assert_eq!(rig.person.len(), 1, "{:?}", rig.person);
            assert!(rig.person[0].ends_with(words), "{:?}", rig.person);
            assert_eq!(
                rig.person[0].starts_with("The orchestrator"),
                name == "master"
            );
        }
    }
}

/// The output of a command that it goes on from is nothing.
#[test]
fn an_unknown_line_for_a_moment_is_not_told() {
    let mut rig = Rig::new();
    rig.sleep(&[agent("one", Working)]);
    let mut seen = agent("one", Idle);
    seen.last = Last::Unknown;
    rig.run(&[seen], 10_000);
    rig.run(&[agent("one", Working)], 60_000);
    rig.run(&[agent("one", Idle)], HOUR);
    assert!(
        rig.prompts.is_empty() && rig.person.is_empty(),
        "{:?}",
        rig.person
    );
}

/// Finding 112. Told to the person, as an answer can begin like that too.
#[test]
fn an_error_in_the_place_of_an_answer_may_be_one() {
    for line in [
        "API Error: Your computer went to sleep mid-response.",
        "API Error (Connection error.)",
        "Not logged in · Please run /login",
    ] {
        assert_eq!(
            last_on_screen(&format!("⏺ {line}\n\n❯ ")),
            Last::Unknown,
            "{line}"
        );
        assert_eq!(
            last_on_screen(&format!("● {line}\n❯ ")),
            Last::Unknown,
            "{line}"
        );
        assert_eq!(
            last_on_screen(&format!("⏺ {line}\n⏺ Done.\n❯ ")),
            Last::Ended
        );
    }
    for line in [
        "API Errors are handled now.",
        "Done, not logged in any more.",
    ] {
        assert_eq!(
            last_on_screen(&format!("⏺ {line}\n❯ ")),
            Last::Ended,
            "{line}"
        );
    }
}
