use super::*;

const HOUR: u64 = 60 * 60_000;

fn agent(name: &str, status: AgentStatus) -> Seen {
    Seen {
        pane_id: format!("p-{name}"),
        name: name.into(),
        status,
        rests: false,
        master: name == "master",
    }
}

/// Looks every five seconds for `ms` and delivers everything.
fn run(after: &mut AfterSleep, seen: &[Seen], now: &mut u64, ms: u64) -> Vec<Prompt> {
    let end = *now + ms;
    let mut all = Vec::new();
    while *now < end {
        *now += 5_000;
        for prompt in after.look(seen, *now) {
            after.did(&prompt, seen);
            all.push(prompt);
        }
    }
    all
}

fn slept(after: &mut AfterSleep, seen: &[Seen], now: &mut u64) {
    after.look(seen, *now);
    *now += 8 * HOUR;
}

use AgentStatus::{Blocked, Done, Idle, Working};

#[test]
fn a_cut_off_agent_goes_on_and_master_hears_of_it_once() {
    let mut after = AfterSleep::default();
    let mut now = HOUR;
    slept(
        &mut after,
        &[agent("master", Idle), agent("one", Working)],
        &mut now,
    );
    let seen = [agent("master", Idle), agent("one", Idle)];
    let prompts = run(&mut after, &seen, &mut now, 35_000);
    assert_eq!(prompts.len(), 2, "{prompts:?}");
    assert_eq!(prompts[0].pane_id, "p-one");
    assert!(prompts[0].text.contains("8 h 0 min"), "{prompts:?}");
    assert_eq!(prompts[1].pane_id, "p-master");
    assert!(prompts[1].text.contains("continued: one"));
}

#[test]
fn without_a_sleep_nothing_happens() {
    let mut after = AfterSleep::default();
    let mut now = HOUR;
    after.look(&[agent("one", Working)], now);
    // The next look is 59 s after the last.
    now += 54_000;
    assert!(run(&mut after, &[agent("one", Idle)], &mut now, HOUR).is_empty());
}

#[test]
fn only_who_worked_before_the_sleep_is_continued() {
    for before in [Idle, Done, Blocked] {
        let mut after = AfterSleep::default();
        let mut now = HOUR;
        slept(&mut after, &[agent("one", before)], &mut now);
        assert!(run(&mut after, &[agent("one", Idle)], &mut now, HOUR).is_empty());
    }
}

#[test]
fn who_works_asks_or_rests_after_the_sleep_is_left_alone() {
    let mut after = AfterSleep::default();
    let mut now = HOUR;
    let names = ["works", "asks", "rests"];
    let before = names.map(|name| agent(name, Working));
    slept(&mut after, &before, &mut now);
    let mut seen = [
        agent("works", Working),
        agent("asks", Blocked),
        agent("rests", Idle),
    ];
    seen[2].rests = true;
    assert!(run(&mut after, &seen, &mut now, HOUR).is_empty());
}

#[test]
fn one_that_fails_again_is_tried_three_times_with_longer_waits() {
    let mut after = AfterSleep::default();
    let mut now = HOUR;
    slept(&mut after, &[agent("one", Working)], &mut now);
    let start = now;
    let mut at = Vec::new();
    let seen = [agent("one", Idle)];
    while now < start + HOUR {
        now += 5_000;
        for prompt in after.look(&seen, now) {
            after.did(&prompt, &seen);
            at.push(now - start);
        }
    }
    assert_eq!(at.len(), 3, "{at:?}");
    assert!(at[0] >= 20_000 && at[1] - at[0] >= 60_000 && at[2] - at[1] >= 180_000);
}

#[test]
fn a_prompt_that_was_not_delivered_comes_again() {
    let mut after = AfterSleep::default();
    let mut now = HOUR;
    slept(&mut after, &[agent("one", Working)], &mut now);
    let seen = [agent("one", Idle)];
    after.look(&seen, now);
    now += 30_000;
    assert_eq!(after.look(&seen, now).len(), 1);
    now += 1_000;
    assert_eq!(after.look(&seen, now).len(), 1);
}

#[test]
fn a_gone_agent_is_forgotten_and_a_pane_with_its_number_is_not_prompted() {
    let mut after = AfterSleep::default();
    let mut now = HOUR;
    slept(&mut after, &[agent("one", Working)], &mut now);
    after.look(&[], now);
    assert!(run(&mut after, &[agent("one", Idle)], &mut now, HOUR).is_empty());
}

#[test]
fn master_that_was_cut_off_itself_is_continued_and_then_told() {
    let mut after = AfterSleep::default();
    let mut now = HOUR;
    let before = [agent("master", Working), agent("one", Working)];
    slept(&mut after, &before, &mut now);
    let seen = [agent("master", Idle), agent("one", Idle)];
    let prompts = run(&mut after, &seen, &mut now, 35_000);
    let to_master: Vec<_> = prompts.iter().filter(|p| p.pane_id == "p-master").collect();
    assert_eq!(to_master.len(), 2, "{prompts:?}");
    assert!(to_master[0].text.contains("your work was cut off"));
    assert!(to_master[1].text.contains("continued: one"));
}

#[test]
fn a_clock_that_is_set_back_is_no_sleep() {
    let mut after = AfterSleep::default();
    after.look(&[agent("one", Working)], 10 * HOUR);
    let mut now = HOUR;
    assert!(run(&mut after, &[agent("one", Idle)], &mut now, HOUR / 2).is_empty());
}

#[test]
fn many_sleeps_in_a_row_do_not_add_up() {
    let mut after = AfterSleep::default();
    let mut now = HOUR;
    for _ in 0..10 {
        slept(&mut after, &[agent("one", Working)], &mut now);
    }
    let prompts = run(&mut after, &[agent("one", Idle)], &mut now, HOUR);
    assert_eq!(prompts.len(), 3, "{prompts:?}");
}

/// Nobody looks while nothing works, so who ended before must not be remembered.
#[test]
fn a_rest_between_two_works_is_no_sleep() {
    let mut after = AfterSleep::default();
    let mut now = HOUR;
    after.look(&[agent("one", Working)], now);
    assert!(after.is_pending(), "looked at once more");
    now += 5_000;
    after.look(&[agent("one", Idle)], now);
    assert!(!after.is_pending());
    now += 3 * HOUR;
    after.look(&[agent("two", Working), agent("one", Idle)], now);
    assert!(run(
        &mut after,
        &[agent("one", Idle), agent("two", Idle)],
        &mut now,
        HOUR
    )
    .is_empty());
}
