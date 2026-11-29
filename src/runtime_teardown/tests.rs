use super::*;

fn process(pid: u32, parent: u32, group: u32, session: u32, start: u64) -> ProcessRecord {
    ProcessRecord {
        pid,
        parent,
        group,
        session,
        uid: 501,
        start,
    }
}

fn pids(processes: &RuntimeProcesses) -> Vec<u32> {
    let mut pids: Vec<u32> = processes.known.keys().copied().collect();
    pids.sort_unstable();
    pids
}

/// A server (100) with a pane shell (200) and an unrelated process (900).
fn fixture() -> (RuntimeProcesses, Vec<ProcessRecord>) {
    let table = vec![
        process(1, 0, 1, 1, 0),
        process(100, 1, 100, 100, 10),
        process(200, 100, 200, 200, 20),
        process(900, 1, 900, 900, 5),
    ];
    let mut processes = RuntimeProcesses::default();
    processes.add_server(&table[1]);
    processes.add(&table[2]);
    (processes, table)
}

#[test]
fn descendants_sessions_and_groups_of_the_pane_are_found() {
    let (mut processes, mut table) = fixture();
    table.extend([
        process(201, 200, 201, 200, 21),
        // Orphaned, other process group, same session.
        process(202, 1, 202, 200, 22),
        // Own session, but its parent is alive.
        process(203, 201, 203, 203, 23),
        // Orphaned inside the session of 203.
        process(204, 1, 204, 203, 24),
    ]);
    processes.refresh(&table);
    assert_eq!(pids(&processes), [100, 200, 201, 202, 203, 204]);
}

#[test]
fn orphans_stay_known_after_the_pane_leader_exits() {
    let (mut processes, mut table) = fixture();
    table.retain(|record| record.pid != 200);
    table.push(process(202, 1, 202, 200, 22));
    processes.refresh(&table);
    assert_eq!(pids(&processes), [100, 202]);
}

#[test]
fn a_reused_pid_is_dropped_with_everything_below_it() {
    let (mut processes, mut table) = fixture();
    table.retain(|record| record.pid != 200);
    table.push(process(200, 900, 200, 200, 50));
    table.push(process(301, 200, 200, 200, 51));
    processes.refresh(&table);
    assert_eq!(pids(&processes), [100]);
}

#[test]
fn an_emptied_session_id_is_not_trusted_again() {
    let (mut processes, mut table) = fixture();
    table.retain(|record| record.pid != 200);
    processes.refresh(&table);
    table.push(process(200, 900, 200, 200, 50));
    processes.refresh(&table);
    table.retain(|record| record.pid != 200);
    table.push(process(302, 1, 302, 200, 52));
    processes.refresh(&table);
    assert_eq!(pids(&processes), [100]);
}

#[test]
fn a_process_older_than_its_supposed_owner_is_not_ours() {
    let (mut processes, mut table) = fixture();
    table.push(process(205, 200, 205, 205, 15));
    processes.refresh(&table);
    assert_eq!(pids(&processes), [100, 200]);
}

#[test]
fn a_server_run_by_hand_does_not_claim_its_shells_group_or_session() {
    let table = vec![
        process(50, 1, 50, 50, 5),
        process(100, 50, 100, 50, 10),
        process(101, 50, 100, 50, 11),
        process(102, 100, 102, 50, 12),
    ];
    let mut processes = RuntimeProcesses::default();
    processes.add_server(&table[1]);
    processes.refresh(&table);
    assert_eq!(pids(&processes), [100, 102]);
}

#[test]
fn init_and_protected_processes_are_never_added() {
    let (mut processes, mut table) = fixture();
    processes.add(&process(1, 0, 1, 1, 0));
    processes.protect(201);
    table.push(process(201, 200, 201, 201, 21));
    table.push(process(206, 201, 201, 201, 25));
    processes.refresh(&table);
    assert_eq!(pids(&processes), [100, 200]);
}

#[test]
fn signalling_checks_the_start_time() {
    let mut child = std::process::Command::new("sleep")
        .arg("60")
        .spawn()
        .unwrap();
    let record = process_record(child.id()).unwrap();
    let reused = ProcessRecord {
        start: record.start + 1,
        ..record
    };
    assert!(!signal(&reused, libc::SIGKILL));
    assert!(child.try_wait().unwrap().is_none());
    assert!(signal(&record, libc::SIGKILL));
    child.wait().unwrap();
}

#[test]
fn runtimes_include_named_sessions_only_from_directories() {
    let dir = std::env::temp_dir().join(format!("rt-{}-{}", std::process::id(), line!()));
    std::fs::create_dir_all(dir.join("sessions/work")).unwrap();
    std::fs::write(dir.join("sessions/file"), "").unwrap();
    let found = runtimes_under(&dir, "x");
    std::fs::remove_dir_all(&dir).unwrap();
    assert_eq!(
        found.iter().map(|it| it.api.clone()).collect::<Vec<_>>(),
        [dir.join("x.sock"), dir.join("sessions/work/x.sock")]
    );
}
