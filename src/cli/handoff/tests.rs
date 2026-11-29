use super::*;

fn snapshot(agents: &[(&str, &str, bool)]) -> SessionSnapshot {
    let pane = |pane: &str, tab: &str| {
        serde_json::json!({
            "pane_id": pane, "terminal_id": format!("t-{pane}"), "workspace_id": "w1",
            "tab_id": tab, "focused": false, "agent_status": "unknown", "revision": 0,
        })
    };
    let tab = |workspace: &str, tab: &str, number: usize| {
        serde_json::json!({
            "tab_id": tab, "workspace_id": workspace, "number": number, "label": tab,
            "focused": false, "pane_count": 1, "agent_status": "unknown",
        })
    };
    let workspace = |id: &str, number: usize| {
        serde_json::json!({
            "workspace_id": id, "number": number, "label": id, "focused": false,
            "pane_count": 1, "tab_count": 1, "active_tab_id": "x", "agent_status": "unknown",
        })
    };
    let mut tabs = vec![
        tab("w2", "w2:t1", 1),
        tab("w1", "w1:t9", 9),
        tab("w1", "w1:t1", 1),
    ];
    let mut panes = vec![pane("w2:p1", "w2:t1"), pane("w1:p1", "w1:t1")];
    for (index, (id, _, _)) in agents.iter().enumerate() {
        tabs.push(tab("w1", &format!("w1:t{}", index + 20), index + 20));
        panes.push(pane(id, &format!("w1:t{}", index + 20)));
    }
    let agents: Vec<_> = agents
        .iter()
        .chain([&("w1:p1", "working", false)])
        .map(|(id, status, launch_pending)| {
            serde_json::json!({
                "terminal_id": format!("t-{id}"), "workspace_id": "w1", "tab_id": "t",
                "pane_id": id, "focused": false, "agent_status": status,
                "launch_pending": launch_pending, "revision": 0,
            })
        })
        .collect();
    serde_json::from_value(serde_json::json!({
        "version": "0", "protocol": 1,
        // Out of order on purpose, number decides.
        "workspaces": [workspace("w2", 2), workspace("w1", 1)],
        "tabs": tabs, "panes": panes, "layouts": [], "agents": agents,
    }))
    .unwrap()
}

fn idle_shell(_: &str) -> Option<Vec<String>> {
    Some(Vec::new())
}

#[test]
fn master_is_the_first_tab_of_the_first_workspace() {
    assert_eq!(master_pane_id(&snapshot(&[])), Some("w1:p1"));
}

#[test]
fn master_is_not_waited_for() {
    let snapshot = snapshot(&[]);
    let check = evaluate(&snapshot, "w1:p1", idle_shell);
    assert!(check.ready, "{check:?}");
    assert!(check.agents.is_empty());
}

#[test]
fn every_agent_state_gets_its_verdict() {
    for (status, launch_pending, expected) in [
        ("idle", false, Verdict::Finished),
        ("done", false, Verdict::Finished),
        ("idle", true, Verdict::Wait),
        ("working", false, Verdict::Wait),
        ("blocked", false, Verdict::AskUser),
        ("blocked", true, Verdict::AskUser),
        ("unknown", false, Verdict::AskUser),
    ] {
        let snapshot = snapshot(&[("w1:p2", "idle", false), ("w1:p3", status, launch_pending)]);
        let check = evaluate(&snapshot, "w1:p1", idle_shell);
        assert_eq!(check.agents[1].verdict, expected, "{status}");
        assert_eq!(check.ready, expected == Verdict::Finished, "{status}");
    }
}

#[test]
fn running_shell_commands_hold_the_teardown() {
    let snapshot = snapshot(&[]);
    for running in [None, Some(vec!["cargo".to_owned()])] {
        let check = evaluate(&snapshot, "w1:p1", |pane| {
            assert_eq!(pane, "w2:p1");
            running.clone()
        });
        assert!(!check.ready);
        assert_eq!(check.panes[0].verdict, Verdict::AskUser);
    }
}

#[test]
fn foreground_group_decides_whether_a_shell_is_busy() {
    let info = |value: serde_json::Value| running_commands(&value);
    assert_eq!(
        info(serde_json::json!({"shell_pid": 5, "foreground_process_group_id": 5})),
        Some(Vec::new())
    );
    assert_eq!(
        info(serde_json::json!({
            "shell_pid": 5, "foreground_process_group_id": 6,
            "foreground_processes": [{"pid": 6, "name": "cargo"}],
        })),
        Some(vec!["cargo".to_owned()])
    );
    assert_eq!(
        info(serde_json::json!({"shell_pid": 5, "foreground_process_group_id": 6})),
        Some(vec!["unknown".to_owned()])
    );
    assert_eq!(info(serde_json::json!({"shell_pid": 5})), None);
}
