use super::*;
use crate::api::schema::{Assignment, AssignmentState};

const MIN: u64 = 60_000;

fn dir(name: &str) -> PathBuf {
    let dir = std::env::temp_dir().join(format!("orch-tasks-{name}-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

fn said(done: u32, total: u32, now: &str) -> AgentProgressParams {
    AgentProgressParams {
        done,
        total,
        now: now.into(),
        assignments: Vec::new(),
        caller_pid: None,
    }
}

fn opened(agent: &str, goal: &str) -> TaskOpenParams {
    TaskOpenParams {
        agent: agent.into(),
        goal: goal.into(),
        done_when: None,
        brief: None,
        parent: None,
        ide: None,
        caller_pid: None,
    }
}

fn live(agent: &str, status: AgentStatus) -> Seen {
    Seen {
        agent: agent.into(),
        pane_id: "w1:p2".into(),
        status,
    }
}

/// Looks, and does everything that is due.
fn look(book: &mut Book, seen: &[Seen], now: u64) -> Vec<Act> {
    let acts = book.due(seen, now);
    for act in &acts {
        book.did(act, now);
    }
    acts
}

fn wakes(acts: &[Act]) -> usize {
    acts.iter()
        .filter(|act| matches!(act, Act::Wake { .. }))
        .count()
}

fn told(acts: &[Act]) -> Vec<&str> {
    acts.iter()
        .filter_map(|act| match act {
            Act::Tell { text, .. } => Some(text.as_str()),
            _ => None,
        })
        .collect()
}

#[test]
fn progress_is_checked_cut_and_kept() {
    let dir = dir("progress");
    let mut book = Book::open(&dir, None);
    for (done, total) in [(2, 1), (0, 0), (1, 0)] {
        assert_eq!(
            book.report("a", "w1:p2", said(done, total, ""), 1)
                .unwrap_err()
                .0,
            "invalid_progress"
        );
    }
    let mut params = said(1, 3, "line\nwith \u{1b}[31mcolor");
    params.assignments = vec![Assignment {
        text: "x".repeat(MAX_TEXT_BYTES + 9),
        state: AssignmentState::Done,
    }];
    let progress = book.report("a", "w1:p2", params, 5).unwrap();
    assert_eq!(progress.now, "line with  [31mcolor");
    assert_eq!(progress.assignments[0].text.len(), MAX_TEXT_BYTES);

    let again = Book::open(&dir, None);
    assert_eq!(again.progress("a"), Some(&progress));
    assert_eq!(again.progress("b"), None, "never a guess");
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt as _;
        let mode = std::fs::metadata(dir.join(FILE_NAME))
            .unwrap()
            .permissions()
            .mode();
        assert_eq!(mode & 0o777, 0o600);
    }
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn a_file_that_can_not_be_read_is_kept_aside() {
    let dir = dir("broken");
    std::fs::write(dir.join(FILE_NAME), "{half").unwrap();
    let mut book = Book::open(&dir, None);
    assert!(book.tasks().is_empty());
    book.report("a", "w1:p2", said(1, 2, ""), 1).unwrap();
    assert_eq!(
        std::fs::read_to_string(dir.join("tasks.json.unreadable")).unwrap(),
        "{half"
    );
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn a_task_keeps_what_its_agent_already_said() {
    let mut book = Book::default();
    book.report("a", "w1:p2", said(1, 4, "reading"), 1).unwrap();
    let task = book
        .open_task(opened("a", "fix it"), Some("lead".into()), None, 2)
        .unwrap();
    assert_eq!(task.progress.unwrap().done, 1);
    assert_eq!(task.parent.as_deref(), Some("lead"));
    assert_eq!(book.tasks().len(), 1);
    assert_eq!(
        book.open_task(opened("a", "again"), None, None, 3)
            .unwrap_err()
            .0,
        "task_is_open"
    );
    assert_eq!(
        book.open_task(opened("../x", "y"), None, None, 3)
            .unwrap_err()
            .0,
        "invalid_agent_name"
    );
    assert_eq!(
        book.open_task(opened("b", " "), None, None, 3)
            .unwrap_err()
            .0,
        "invalid_task"
    );
    let mut own = opened("b", "y");
    own.parent = Some("b".into());
    assert_eq!(
        book.open_task(own, None, None, 3).unwrap_err().0,
        "invalid_task"
    );
}

#[test]
fn an_agent_that_stands_is_woken_every_twenty_minutes_at_most_six_times_then_one_notification() {
    let mut book = Book::default();
    book.open_task(opened("a", "fix it"), None, None, 0)
        .unwrap();
    book.report("a", "w1:p2", said(2, 5, "tests"), 0).unwrap();
    let idle = [live("a", AgentStatus::Idle)];
    let mut at = Vec::new();
    let mut notified = Vec::new();
    let mut told = Vec::new();
    let mut now = 0;
    while now < 10 * 60 * MIN {
        for act in look(&mut book, &idle, now) {
            match act {
                Act::Wake { text, pane_id, .. } => {
                    assert!(text.contains("2/5") && pane_id == "w1:p2");
                    at.push(now / MIN);
                }
                Act::Notify { .. } => notified.push(now / MIN),
                // Nothing more than that one.
                Act::Tell { text, .. } => told.push((now / MIN, text)),
            }
        }
        now += MIN / 12;
    }
    assert_eq!(at, [1, 21, 41, 61, 81, 101]);
    assert_eq!(notified, [121]);
    let need = "[Orchestrator] a was woken six times and did not move";
    assert_eq!(told, [(121, need.to_owned())]);
    // Progress starts it anew, the same number again does not.
    book.report("a", "w1:p2", said(2, 5, "tests"), now).unwrap();
    assert!(look(&mut book, &idle, now + 2 * MIN).is_empty());
    book.report("a", "w1:p2", said(3, 5, "tests"), now).unwrap();
    assert!(
        look(&mut book, &idle, now + 2 * MIN).is_empty(),
        "it has a moment"
    );
    assert_eq!(wakes(&look(&mut book, &idle, now + 4 * MIN)), 1);
}

#[test]
fn a_wake_that_was_not_delivered_does_not_count() {
    let mut book = Book::default();
    book.report("a", "w1:p2", said(1, 2, ""), 0).unwrap();
    let idle = [live("a", AgentStatus::Done)];
    book.due(&idle, 0);
    for minute in 1..200 {
        assert_eq!(wakes(&book.due(&idle, minute * MIN)), 1);
    }
    assert_eq!(book.get("a").unwrap().wakes, 0);
}

#[test]
fn nobody_is_woken_who_works_waits_asks_is_blocked_or_done() {
    let cases: [(&str, AgentStatus, Option<TaskChange>, u32); 6] = [
        ("works", AgentStatus::Working, None, 1),
        ("blocked", AgentStatus::Blocked, None, 1),
        ("unknown", AgentStatus::Unknown, None, 1),
        (
            "waits",
            AgentStatus::Idle,
            Some(TaskChange::Wait {
                minutes: 30,
                what: "a job".into(),
            }),
            1,
        ),
        (
            "user",
            AgentStatus::Idle,
            Some(TaskChange::WaitUser {
                question: "a or b".into(),
            }),
            1,
        ),
        ("finished", AgentStatus::Idle, None, 5),
    ];
    for (name, status, change, done) in cases {
        let mut book = Book::default();
        book.report(name, "w1:p2", said(done, 5, ""), 0).unwrap();
        if let Some(change) = change {
            book.change(name, change, 0).unwrap();
        }
        for minute in 0..29 {
            assert!(
                look(&mut book, &[live(name, status)], minute * MIN).is_empty(),
                "{name}"
            );
        }
    }
}

#[test]
fn a_wait_that_ran_out_wakes_and_says_so() {
    let mut book = Book::default();
    book.report("a", "w1:p2", said(1, 5, ""), 0).unwrap();
    book.change(
        "a",
        TaskChange::Wait {
            minutes: 10,
            what: "the suite".into(),
        },
        0,
    )
    .unwrap();
    let idle = [live("a", AgentStatus::Idle)];
    assert!(look(&mut book, &idle, 9 * MIN).is_empty());
    assert!(
        look(&mut book, &idle, 10 * MIN).is_empty(),
        "it has a moment"
    );
    let acts = look(&mut book, &idle, 11 * MIN);
    assert!(
        matches!(&acts[..], [Act::Wake { text, .. }] if text.contains("the suite ran out")),
        "{acts:?}"
    );
    for minutes in [0, 24 * 60 + 1] {
        let wait = TaskChange::Wait {
            minutes,
            what: String::new(),
        };
        assert_eq!(book.change("a", wait, 0).unwrap_err().0, "invalid_wait");
    }
}

#[test]
fn the_orchestrator_is_told_once_of_a_question_an_end_and_a_gone_session() {
    let mut book = Book::default();
    book.open_task(opened("a", "fix it"), None, None, 0)
        .unwrap();
    book.report("a", "w1:p2", said(1, 2, ""), 0).unwrap();
    let idle = [live("a", AgentStatus::Idle)];
    book.change(
        "a",
        TaskChange::Ask {
            question: "a or b".into(),
        },
        0,
    )
    .unwrap();
    assert_eq!(
        told(&look(&mut book, &idle, MIN)),
        ["[Orchestrator] a asks you: a or b"]
    );
    for minute in 2..60 {
        assert!(look(&mut book, &idle, minute * MIN).is_empty());
    }
    // The same question again is a new one.
    book.change("a", TaskChange::Resume, 60 * MIN).unwrap();
    book.change(
        "a",
        TaskChange::Ask {
            question: "a or b".into(),
        },
        60 * MIN,
    )
    .unwrap();
    assert_eq!(told(&look(&mut book, &idle, 61 * MIN)).len(), 1);
    book.change("a", TaskChange::Resume, 62 * MIN).unwrap();

    book.report("a", "w1:p2", said(2, 2, "done"), 70 * MIN)
        .unwrap();
    look(&mut book, &idle, 70 * MIN);
    assert_eq!(told(&look(&mut book, &idle, 72 * MIN)).len(), 1);
    assert!(look(&mut book, &idle, 200 * MIN).is_empty());

    assert!(
        look(&mut book, &[], 201 * MIN).is_empty(),
        "a restart is not an end"
    );
    assert!(told(&look(&mut book, &[], 203 * MIN))[0]
        .contains("a is gone and its task is open: fix it"));
    assert!(look(&mut book, &[], 900 * MIN).is_empty());
}

#[test]
fn what_was_only_reported_goes_with_its_session() {
    let mut book = Book::default();
    book.report("w1:p2", "w1:p2", said(1, 2, ""), 0).unwrap();
    assert!(look(&mut book, &[], 0).is_empty());
    assert_eq!(book.tasks().len(), 1);
    assert!(look(&mut book, &[], 2 * MIN).is_empty());
    assert!(book.tasks().is_empty());
}

#[test]
fn only_what_is_finished_is_closed_and_everything_can_be_dropped() {
    let dir = dir("close");
    let mut book = Book::open(&dir, None);
    book.open_task(opened("lead", "all"), None, None, 0)
        .unwrap();
    book.open_task(opened("kid", "part"), Some("lead".into()), None, 0)
        .unwrap();
    let close = |book: &mut Book, agent: &str, status| book.close(agent, "ok", true, status, 9);
    let why = close(&mut book, "lead", Some(AgentStatus::Working)).unwrap_err();
    assert_eq!(why.0, "task_not_finished");
    for part in [
        "its own agents are open: kid",
        "it never reported n/m",
        "it is working",
    ] {
        assert!(why.1.contains(part), "{}", why.1);
    }
    book.report("kid", "w1:p3", said(1, 2, ""), 1).unwrap();
    assert!(close(&mut book, "kid", None).unwrap_err().1.contains("1/2"));
    book.report("kid", "w1:p3", said(2, 2, ""), 1).unwrap();
    book.change(
        "kid",
        TaskChange::Ask {
            question: "?".into(),
        },
        1,
    )
    .unwrap();
    assert!(close(&mut book, "kid", None)
        .unwrap_err()
        .1
        .contains("question"));
    book.change("kid", TaskChange::Resume, 1).unwrap();
    assert_eq!(
        close(&mut book, "kid", Some(AgentStatus::Done))
            .unwrap()
            .result
            .as_deref(),
        Some("ok")
    );
    book.close("lead", "not needed", false, Some(AgentStatus::Working), 9)
        .unwrap();
    assert_eq!(
        close(&mut book, "lead", None).unwrap_err().0,
        "task_not_found"
    );
    let closed = std::fs::read_to_string(dir.join(CLOSED_FILE_NAME)).unwrap();
    assert_eq!(closed.lines().count(), 2);
    assert!(Book::open(&dir, None).tasks().is_empty());
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn a_renamed_agent_keeps_its_task_and_its_children() {
    let mut book = Book::default();
    book.open_task(opened("a", "x"), None, None, 0).unwrap();
    book.open_task(opened("kid", "y"), Some("a".into()), None, 0)
        .unwrap();
    book.renamed("a", "b");
    assert!(book.get("a").is_none());
    assert_eq!(book.get("kid").unwrap().parent.as_deref(), Some("b"));
    // A name that is taken is left alone.
    book.renamed("kid", "b");
    assert_eq!(book.tasks().len(), 2);
}

#[test]
fn the_scripts_tasks_are_taken_over_once() {
    let root = dir("import");
    let (tasks, progress) = (root.join("work/tasks"), root.join("work/progress"));
    std::fs::create_dir_all(&tasks).unwrap();
    std::fs::create_dir_all(&progress).unwrap();
    std::fs::write(tasks.join("server.json"), r#"{"agent":"server","goal":"the rust","notes":["one","two"],"opened":1796103653.79,"done_when":"green","brief":"/b.md","pane":"w1:pY","parent":"lead","wait":{"until":1796103700.5,"what":"suite"},"updated":1.0}"#).unwrap();
    std::fs::write(
        tasks.join("late.json"),
        r#"{"agent":"late","goal":"g","notes":[],"opened":1796103999.0}"#,
    )
    .unwrap();
    std::fs::write(tasks.join("bad.json"), "{").unwrap();
    std::fs::write(
        tasks.join("evil.json"),
        r#"{"agent":"../x","goal":"g","opened":1.0}"#,
    )
    .unwrap();
    std::fs::write(tasks.join(".seen"), "{}").unwrap();
    for (name, at) in [("server", 1796103660.0), ("late", 5.0)] {
        std::fs::write(
            progress.join(format!("{name}.json")),
            format!(r#"{{"name":"{name}","pane":"w1:pY","done":3,"total":8,"now":"n","at":{at}}}"#),
        )
        .unwrap();
    }
    let home = root.join("home");
    std::fs::create_dir_all(&home).unwrap();
    let mut book = Book::open(&home, Some(&tasks));
    let names: Vec<_> = book
        .tasks()
        .iter()
        .map(|task| task.agent.as_str())
        .collect();
    assert_eq!(names, ["server", "late"]);
    let task = book.get("server").unwrap();
    assert_eq!(
        task.progress.as_ref().map(|said| (said.done, said.total)),
        Some((3, 8))
    );
    assert_eq!(task.notes.len(), 2);
    assert_eq!(task.wait.as_ref().unwrap().until_ms, 1796103700500);
    assert_eq!(task.parent.as_deref(), Some("lead"));
    assert_eq!(book.progress("late"), None, "it was said before this task");
    book.close("late", "x", false, None, 1).unwrap();
    assert_eq!(
        Book::open(&home, Some(&tasks)).tasks().len(),
        1,
        "never twice"
    );
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn what_is_known_of_an_agent_goes_with_its_name() {
    let mut book = Book::default();
    book.open_task(opened("a", "x"), None, None, 0).unwrap();
    book.report("a", "w1:p2", said(2, 2, ""), 0).unwrap();
    let a = [live("a", AgentStatus::Idle)];
    look(&mut book, &a, 0);
    assert_eq!(told(&look(&mut book, &a, 2 * MIN)).len(), 1, "it is done");
    book.renamed("a", "b");
    let b = [live("b", AgentStatus::Idle)];
    for minute in 3..30 {
        assert!(look(&mut book, &b, minute * MIN).is_empty(), "told once");
    }
    // A wake counts from when it stood under the name of before.
    let mut book = Book::default();
    book.open_task(opened("a", "x"), None, None, 0).unwrap();
    book.report("a", "w1:p2", said(1, 2, ""), 0).unwrap();
    look(&mut book, &a, 0);
    book.renamed("a", "b");
    assert_eq!(wakes(&look(&mut book, &b, MIN)), 1);
    // And a session that is gone, from when it went.
    look(&mut book, &[], 2 * MIN);
    book.renamed("b", "c");
    assert_eq!(told(&look(&mut book, &[], 3 * MIN)).len(), 1);
}

#[test]
fn an_agent_that_takes_a_name_with_a_task_is_not_gone() {
    // Two tasks: both stand, and nobody is told that one is gone.
    let mut book = Book::default();
    book.open_task(opened("a", "x"), None, None, 0).unwrap();
    book.open_task(opened("b", "y"), None, None, 0).unwrap();
    book.report("a", "w1:p2", said(1, 2, ""), 0).unwrap();
    book.renamed("a", "b");
    let b = [live("b", AgentStatus::Working)];
    for minute in 0..30 {
        assert!(look(&mut book, &b, minute * MIN).is_empty());
    }
    look(&mut book, &[], 30 * MIN);
    assert_eq!(
        told(&look(&mut book, &[], 32 * MIN)).len(),
        2,
        "now both are"
    );

    // One of them only reported: one task is left, with the newest number.
    for (full, reported) in [("a", "b"), ("b", "a")] {
        let mut book = Book::default();
        book.open_task(opened(full, "x"), None, None, 0).unwrap();
        book.report(full, "w1:p2", said(1, 9, ""), 1).unwrap();
        book.report(reported, "w1:p3", said(5, 9, ""), 2).unwrap();
        book.renamed("a", "b");
        assert_eq!(book.tasks().len(), 1, "{full}");
        let task = book.get("b").unwrap();
        assert_eq!(
            (&task.goal[..], task.progress.as_ref().unwrap().done),
            ("x", 5)
        );
    }
}

/// Between the first start of the runtime and the rename the scripts go on writing.
#[test]
fn what_the_scripts_write_later_is_taken_over_and_nothing_over_newer_work() {
    let root = dir("later");
    let (tasks, home) = (root.join("work/tasks"), root.join("home"));
    for folder in [
        tasks.join("closed"),
        root.join("work/progress"),
        home.clone(),
    ] {
        std::fs::create_dir_all(folder).unwrap();
    }
    let write = |agent: &str, updated: f64, more: &str| {
        std::fs::write(
            tasks.join(format!("{agent}.json")),
            format!(r#"{{"agent":"{agent}","goal":"g {updated}","opened":100.0,"updated":{updated}{more}}}"#),
        )
        .unwrap();
    };
    let said = |agent: &str, done: u32, at: f64| {
        std::fs::write(
            root.join(format!("work/progress/{agent}.json")),
            format!(r#"{{"done":{done},"total":9,"now":"n","at":{at}}}"#),
        )
        .unwrap();
    };
    write("a", 110.0, r#","notes":["one"]"#);
    write("ours", 110.0, "");
    write("ended", 110.0, "");
    write("shut", 110.0, "");
    said("a", 1, 120.0);
    let mut book = Book::open(&home, Some(&tasks));
    assert_eq!(book.tasks().len(), 4);

    // Changed here at 200, and closed here at 200.
    let note = TaskChange::Note {
        text: "here".into(),
    };
    book.change("ours", note, 200_000).unwrap();
    book.close("shut", "ok", false, None, 200_000).unwrap();
    // Then by the scripts: newer, older, new, closed, and one that is half written.
    write(
        "a",
        210.0,
        r#","notes":["one","two"],"question":"red or blue""#,
    );
    said("a", 4, 215.0);
    write("ours", 190.0, r#","notes":["there"]"#);
    write("shut", 190.0, "");
    write("new", 205.0, "");
    std::fs::write(tasks.join("half.json"), "{").unwrap();
    std::fs::remove_file(tasks.join("ended.json")).unwrap();
    std::fs::write(
        tasks.join("closed/20261130-ended.json"),
        r#"{"agent":"ended","goal":"g","opened":100.0,"result":"all green","closed":230.0}"#,
    )
    .unwrap();
    for _ in 0..3 {
        book.take_over(&tasks);
        // A restart does the same, and neither does anything twice.
        book = Book::open(&home, Some(&tasks));
        let names: Vec<_> = book.tasks().iter().map(|task| &task.agent[..]).collect();
        assert_eq!(names, ["a", "ours", "new"]);
        let task = book.get("a").unwrap();
        assert_eq!(task.question.as_deref(), Some("red or blue"));
        assert_eq!(task.goal, "g 210");
        assert_eq!(task.notes.len(), 2);
        assert_eq!(task.progress.as_ref().unwrap().done, 4);
        let ours = book.get("ours").unwrap();
        assert_eq!(ours.goal, "g 110", "what was changed here stands");
        assert_eq!(ours.notes.len(), 2, "and no note is lost");
    }
    let closed = std::fs::read_to_string(home.join(CLOSED_FILE_NAME)).unwrap();
    assert_eq!(closed.matches("all green").count(), 1);
    // The half one is whole now.
    write("half", 240.0, "");
    book.take_over(&tasks);
    assert!(book.get("half").is_some());
    // An answer in the runtime stands over the question the script still has.
    book.change("a", TaskChange::Resume, 300_000).unwrap();
    book.take_over(&tasks);
    assert_eq!(book.get("a").unwrap().question, None);
    std::fs::remove_dir_all(root).unwrap();
}

/// Numbers that are xorshift, so a failure comes again.
struct Dice(u64);

impl Dice {
    fn below(&mut self, limit: u64) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0 % limit
    }
}

#[test]
fn nothing_an_agent_says_wins_it_more_wakes_or_sooner_ones() {
    for seed in 1..60_u64 {
        let mut dice = Dice(seed.wrapping_mul(0x9e37_79b9_7f4a_7c15));
        let mut book = Book::default();
        book.open_task(opened("a", "g"), None, None, 0).unwrap();
        book.report("a", "w1:p2", said(3, 8, "start"), 0).unwrap();
        let mut woken: Vec<u64> = Vec::new();
        let mut notified = 0;
        // Every second one changes its plan too, which counts anew.
        let plans = if seed % 2 == 0 { 5 } else { 1 };
        for minute in 0..48 * 60 {
            let now = minute * MIN;
            let words = format!("still waiting {}", dice.below(1_000_000));
            match dice.below(14) {
                0 => {
                    let done = dice.below(4) as u32;
                    let total = 8 + dice.below(plans) as u32;
                    book.report("a", "w1:p2", said(done, total, &words), now)
                        .unwrap();
                }
                1 => {
                    book.report("a", "w1:p2", said(3, 8, &words), now).unwrap();
                }
                2 => {
                    book.change("a", TaskChange::Note { text: words }, now)
                        .unwrap();
                }
                3 => {
                    book.change("a", TaskChange::Ask { question: words }, now)
                        .unwrap();
                }
                4 | 5 => {
                    book.change("a", TaskChange::Resume, now).unwrap();
                }
                6 => {
                    let wait = TaskChange::Wait {
                        minutes: 1 + dice.below(5) as u32,
                        what: words,
                    };
                    book.change("a", wait, now).unwrap();
                }
                // A restart, as the file would hold it.
                7 if dice.below(10) == 0 => {
                    let text = serde_json::to_vec(&book.stored).unwrap();
                    book = Book {
                        stored: serde_json::from_slice(&text).unwrap(),
                        ..Book::default()
                    };
                }
                _ => {}
            }
            let status = match dice.below(5) {
                0 => AgentStatus::Working,
                _ => AgentStatus::Idle,
            };
            for act in look(&mut book, &[live("a", status)], now) {
                match act {
                    Act::Wake { .. } => woken.push(now),
                    Act::Notify { .. } => notified += 1,
                    Act::Tell { .. } => {}
                }
            }
        }
        if plans == 1 {
            assert_eq!(woken.len(), MAX_WAKES as usize, "seed {seed}: {woken:?}");
            assert_eq!(notified, 1, "seed {seed}");
        }
        // Three can be done of each of five plans.
        assert!(
            woken.len() <= MAX_WAKES as usize * 16,
            "seed {seed}: {woken:?}"
        );
        assert!(woken.len() >= MAX_WAKES as usize, "seed {seed}: {woken:?}");
        assert!(
            woken.windows(2).all(|two| two[1] - two[0] >= WAKE_EVERY_MS),
            "seed {seed}: {woken:?}"
        );
        assert!(notified <= 16, "seed {seed}");
    }
}

#[test]
fn only_more_done_than_ever_wins_the_wakes_back() {
    let mut book = Book::default();
    book.open_task(opened("a", "g"), None, None, 0).unwrap();
    book.report("a", "w1:p2", said(3, 8, ""), 0).unwrap();
    let seen = [live("a", AgentStatus::Idle)];
    let until = |book: &mut Book, from: u64, minutes: u64| {
        (from..from + minutes)
            .map(|minute| wakes(&look(book, &seen, minute * MIN)))
            .sum::<usize>()
    };
    assert_eq!(until(&mut book, 0, 300), 6);
    for (done, total) in [(2, 8), (3, 8), (0, 4), (0, 9)] {
        book.report("a", "w1:p2", said(done, total, "again"), 300 * MIN)
            .unwrap();
    }
    assert_eq!(until(&mut book, 301, 100), 0);
    // Not by another name either.
    book.renamed("a", "b");
    book.report("b", "w1:p2", said(3, 8, "again"), 400 * MIN)
        .unwrap();
    book.renamed("b", "a");
    assert_eq!(until(&mut book, 400, 1), 0);
    book.report("a", "w1:p2", said(4, 8, ""), 401 * MIN)
        .unwrap();
    assert_eq!(until(&mut book, 402, 300), 6);
}

#[test]
fn other_words_are_no_progress() {
    let mut book = Book::default();
    book.open_task(opened("a", "g"), None, None, 0).unwrap();
    let seen = [live("a", AgentStatus::Idle)];
    let (mut woken, mut now) = (0, 0);
    book.report("a", "w1:p2", said(3, 8, "start"), now).unwrap();
    for minute in 0..60 {
        now = minute * MIN;
        let acts = look(&mut book, &seen, now);
        if wakes(&acts) > 0 {
            woken += 1;
            book.report(
                "a",
                "w1:p2",
                said(3, 8, &format!("still waiting {minute}")),
                now,
            )
            .unwrap();
        }
    }
    assert!(woken <= 4, "woken {woken} times in an hour");
}

#[test]
fn more_done_wins_the_wakes_back_and_none_sooner() {
    let mut book = Book::default();
    book.open_task(opened("a", "g"), None, None, 0).unwrap();
    book.report("a", "w1:p2", said(1, 9, ""), 0).unwrap();
    let seen = [live("a", AgentStatus::Idle)];
    let mut woken = Vec::new();
    for minute in 0..120 {
        if wakes(&look(&mut book, &seen, minute * MIN)) > 0 {
            woken.push(minute * MIN);
            let done = book.progress("a").unwrap().done + 1;
            book.report("a", "w1:p2", said(done.min(8), 9, ""), minute * MIN)
                .unwrap();
        }
    }
    assert!(woken.len() > 2);
    assert!(
        woken.windows(2).all(|two| two[1] - two[0] >= WAKE_EVERY_MS),
        "{woken:?}"
    );
}

#[test]
fn a_note_tells_nobody_again() {
    let mut book = Book::default();
    book.open_task(opened("a", "g"), None, None, 0).unwrap();
    book.change(
        "a",
        TaskChange::Ask {
            question: "red or blue".into(),
        },
        0,
    )
    .unwrap();
    let seen = [live("a", AgentStatus::Idle)];
    let mut times = 0;
    for minute in 0..10 {
        times += told(&look(&mut book, &seen, minute * MIN)).len();
        book.change(
            "a",
            TaskChange::Note {
                text: "asked Jayce".into(),
            },
            minute * MIN,
        )
        .unwrap();
    }
    assert_eq!(times, 1);
}

/// At 8/8 of an old plan, a task opened, and then a step each hour and a quarter.
#[test]
fn a_new_task_and_a_new_plan_count_anew() {
    let seen = [live("a", AgentStatus::Idle)];
    for opened_anew in [true, false] {
        let mut book = Book::default();
        book.open_task(opened("a", "old"), None, None, 0).unwrap();
        book.report("a", "w1:p2", said(8, 8, "old"), 0).unwrap();
        if opened_anew {
            book.close("a", "ok", false, None, 0).unwrap();
            book.report("a", "w1:p2", said(8, 8, "old"), 0).unwrap();
            book.open_task(opened("a", "new"), None, None, 0).unwrap();
        }
        let total = if opened_anew { 8 } else { 9 };
        let mut woken = 0;
        for minute in 0..10 * 60 {
            if minute % 75 == 0 {
                let done = (minute / 75) as u32;
                book.report("a", "w1:p2", said(done, total, ""), minute * MIN)
                    .unwrap();
            }
            woken += wakes(&look(&mut book, &seen, minute * MIN));
        }
        assert!(
            woken > 20,
            "{opened_anew}: woken {woken} times in ten hours"
        );
    }
}

#[test]
fn ever_new_plans_win_no_more_than_so_many_counts() {
    let mut book = Book::default();
    book.open_task(opened("a", "g"), None, None, 0).unwrap();
    let seen = [live("a", AgentStatus::Idle)];
    let mut woken = 0;
    for minute in 0..7 * 24 * 60_u64 {
        let total = 10 + (minute / 10 % 5000) as u32;
        book.report("a", "w1:p2", said(1, total, ""), minute * MIN)
            .unwrap();
        for step in 0..9 {
            let at = minute * MIN + step * 6_000;
            woken += wakes(&look(&mut book, &seen, at));
        }
    }
    assert!(woken <= MAX_TOTALS + 1 + MAX_WAKES as usize * 2, "{woken}");
}

#[test]
fn nothing_an_agent_says_is_told_without_a_limit() {
    for seed in 1..60_u64 {
        let mut dice = Dice(seed.wrapping_mul(0x9e37_79b9_7f4a_7c15));
        let mut book = Book::default();
        book.open_task(opened("a", "g"), None, None, 0).unwrap();
        book.report("a", "w1:p2", said(8, 8, "start"), 0).unwrap();
        let mut times: Vec<u64> = Vec::new();
        for minute in 0..48 * 60 {
            let now = minute * MIN;
            let words = format!("words {}", dice.below(1_000_000));
            match dice.below(8) {
                0 => {
                    let done = dice.below(9) as u32;
                    book.report("a", "w1:p2", said(done, 8, &words), now)
                        .unwrap();
                }
                1 => {
                    book.change("a", TaskChange::Ask { question: words }, now)
                        .unwrap();
                }
                2 => {
                    book.change("a", TaskChange::Resume, now).unwrap();
                }
                3 => {
                    book.change("a", TaskChange::Note { text: words }, now)
                        .unwrap();
                }
                4 => {
                    let text = serde_json::to_vec(&book.stored).unwrap();
                    book = Book {
                        stored: serde_json::from_slice(&text).unwrap(),
                        ..Book::default()
                    };
                }
                _ => {}
            }
            let here = [live("a", AgentStatus::Idle)];
            let seen = if dice.below(9) == 0 {
                &here[..0]
            } else {
                &here[..]
            };
            let told = told(&look(&mut book, seen, now)).len();
            times.extend(std::iter::repeat_n(now, told));
        }
        assert!(
            times
                .windows(MAX_TELLS as usize + 1)
                .all(
                    |many| many[MAX_TELLS as usize] - many[MAX_TELLS as usize - 1] >= WAKE_EVERY_MS
                ),
            "seed {seed}: {times:?}"
        );
        assert!(
            times.len() > MAX_TELLS as usize,
            "seed {seed}: none is lost"
        );
    }
}

#[test]
fn an_answer_of_another_lets_it_ask_again() {
    let mut book = Book::default();
    book.open_task(opened("a", "g"), None, None, 0).unwrap();
    let seen = [live("a", AgentStatus::Idle)];
    for count in 0..30 {
        let question = format!("question {count}");
        book.change("a", TaskChange::Ask { question }, count * MIN)
            .unwrap();
        assert_eq!(
            told(&look(&mut book, &seen, count * MIN)).len(),
            1,
            "{count}"
        );
        book.was_answered("a");
        book.change("a", TaskChange::Resume, count * MIN).unwrap();
    }
}

/// Finding 75. A declared wait keeps the Mac awake, only with work left and not for long.
#[test]
fn a_wait_for_its_own_job_counts_with_work_left_and_for_two_hours() {
    let wait = |minutes| TaskChange::Wait {
        minutes,
        what: "the suite".into(),
    };
    let mut book = Book::default();
    assert!(!book.waits_for_its_job("a", 0));
    book.open_task(opened("a", "g"), None, None, 0).unwrap();
    book.change("a", wait(10), 0).unwrap();
    assert!(!book.waits_for_its_job("a", 1), "no n and m");
    book.report("a", "w1:p2", said(1, 5, ""), 0).unwrap();
    assert!(book.waits_for_its_job("a", 10 * MIN - 1));
    assert!(!book.waits_for_its_job("a", 10 * MIN), "its time is over");

    book.change("a", wait(1440), 0).unwrap();
    assert!(book.waits_for_its_job("a", 120 * MIN - 1));
    assert!(!book.waits_for_its_job("a", 120 * MIN));
    assert!(!book
        .get("a")
        .unwrap()
        .wait
        .as_ref()
        .unwrap()
        .what
        .is_empty());

    book.change(
        "a",
        TaskChange::Ask {
            question: "q".into(),
        },
        0,
    )
    .unwrap();
    assert!(!book.waits_for_its_job("a", 1), "it asks");
    book.change("a", TaskChange::Resume, 0).unwrap();
    assert!(!book.waits_for_its_job("a", 1), "resumed");

    book.change("a", wait(10), 0).unwrap();
    book.report("a", "w1:p2", said(5, 5, ""), 0).unwrap();
    assert!(!book.waits_for_its_job("a", 1), "finished");
    book.report("b", "w1:p3", said(1, 5, ""), 0).unwrap();
    book.change("b", wait(10), 0).unwrap();
    assert!(!book.waits_for_its_job("b", 1), "never opened");
}

#[test]
fn a_clock_that_is_set_back_makes_a_wait_no_longer() {
    let mut book = Book::default();
    book.open_task(opened("a", "g"), None, None, 0).unwrap();
    book.report("a", "w1:p2", said(1, 5, ""), 0).unwrap();
    book.change(
        "a",
        TaskChange::Wait {
            minutes: 10,
            what: "x".into(),
        },
        100 * MIN,
    )
    .unwrap();
    assert!(!book.waits_for_its_job("a", 99 * MIN));
}
