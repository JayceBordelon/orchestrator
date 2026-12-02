//! `handoff` and `skill` commands, see `crate::handoff`.

use std::io::{IsTerminal as _, Read as _};
use std::path::Path;

use clap::{Arg, Command};
use serde::Serialize;

use crate::api::schema::{
    AgentStatus, EmptyParams, Method, PaneCurrentParams, PaneProcessInfoParams, Request,
    SessionSnapshot,
};
use crate::fork_identity::{COMMAND_NAME, PRODUCT_NAME};
use crate::handoff::{self, Consumed, SkillInstall};

/// `handoff check` was not run by the master of a runtime.
const EXIT_REFUSED: i32 = 3;
/// `handoff check` found work that is not finished.
const EXIT_NOT_READY: i32 = 4;

pub(super) fn handoff_command() -> Command {
    Command::new("handoff")
        .about("Write and pick up session handoffs")
        .subcommand(Command::new("path").about("Print the handoff directory"))
        .subcommand(Command::new("new").about("Print an empty handoff template"))
        .subcommand(Command::new("write").about("Save the markdown on stdin and print its path"))
        .subcommand(Command::new("latest").about("Print the newest unused handoff"))
        .subcommand(
            Command::new("consume")
                .about("Mark a handoff as used")
                .arg(Arg::new("path").value_name("PATH").required(true)),
        )
        .subcommand(Command::new("list").about("List handoffs, oldest first"))
        .subcommand(
            Command::new("check").about("Report whether every agent of this runtime has finished"),
        )
}

pub(super) fn skill_command() -> Command {
    let name = || {
        Arg::new("skill")
            .value_name("SKILL")
            .required(true)
            .value_parser(["teardown"])
    };
    Command::new("skill")
        .about("Print or install the bundled agent skills")
        .subcommand(
            Command::new("install")
                .about("Install or refresh a skill, never over your own file")
                .arg(name()),
        )
        .subcommand(Command::new("print").about("Print a skill").arg(name()))
}

fn usage(command: Command) -> i32 {
    let name = command.get_name().to_owned();
    let mut command = command.bin_name(format!("{COMMAND_NAME} {name}"));
    eprint!(
        "{}",
        crate::old_name::as_called(&command.render_help().to_string())
    );
    2
}

pub(super) fn run_handoff_command(args: &[String]) -> std::io::Result<i32> {
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    let result = match args.as_slice() {
        ["help" | "--help" | "-h"] => {
            usage(handoff_command());
            return Ok(0);
        }
        ["check"] => return check(),
        ["path"] => handoff::dir().map(|path| {
            println!("{}", path.display());
            0
        }),
        ["new"] => {
            print!("{}", handoff::TEMPLATE);
            Ok(0)
        }
        ["write"] => write_stdin(),
        ["latest"] => handoff::latest().map(|path| match path {
            Some(path) => {
                println!("{}", path.display());
                0
            }
            None => {
                eprintln!("no unused handoff");
                1
            }
        }),
        ["consume", path] => handoff::consume(Path::new(path)).map(|consumed| match consumed {
            Consumed::Used(path) => {
                println!("{}", path.display());
                0
            }
            Consumed::AlreadyUsed => {
                eprintln!("{path} was already used");
                1
            }
        }),
        ["list"] => handoff::list().map(|entries| {
            for entry in entries {
                let state = if entry.used { "used" } else { "unused" };
                println!("{state}\t{}", entry.path.display());
            }
            0
        }),
        _ => return Ok(usage(handoff_command())),
    };
    Ok(report(result))
}

pub(super) fn run_skill_command(args: &[String]) -> std::io::Result<i32> {
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    let result = match args.as_slice() {
        ["help" | "--help" | "-h"] => {
            usage(skill_command());
            return Ok(0);
        }
        ["print", "teardown"] => {
            print!("{}", handoff::teardown_skill());
            Ok(0)
        }
        ["install", "teardown"] => handoff::ensure_teardown_skill().map(|outcome| match outcome {
            SkillInstall::Installed(path) => {
                println!("installed {}", path.display());
                0
            }
            SkillInstall::Refreshed(path) => {
                println!("refreshed {}", path.display());
                0
            }
            SkillInstall::Unchanged(path) => {
                println!("up to date {}", path.display());
                0
            }
            SkillInstall::UserOwned(path) => {
                eprintln!("left your own file alone: {}", path.display());
                1
            }
        }),
        _ => return Ok(usage(skill_command())),
    };
    Ok(report(result))
}

fn report(result: std::io::Result<i32>) -> i32 {
    result.unwrap_or_else(|err| {
        eprintln!("error: {err}");
        1
    })
}

fn write_stdin() -> std::io::Result<i32> {
    let stdin = std::io::stdin();
    if stdin.is_terminal() {
        eprintln!("pipe the handoff markdown into this command");
        return Ok(2);
    }
    let mut markdown = String::new();
    // One byte over the limit is enough for the size check to reject it.
    stdin
        .lock()
        .take(handoff::MAX_BYTES as u64 + 1)
        .read_to_string(&mut markdown)?;
    println!("{}", handoff::write(&markdown)?.display());
    Ok(0)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
enum Verdict {
    Finished,
    Wait,
    AskUser,
}

#[derive(Debug, PartialEq, Eq, Serialize)]
struct AgentRow {
    pane_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    name: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    agent: Option<String>,
    status: AgentStatus,
    verdict: Verdict,
    #[serde(skip_serializing_if = "Option::is_none")]
    cwd: Option<String>,
}

/// A pane without an agent. `running` is null when the server could not tell.
#[derive(Debug, PartialEq, Eq, Serialize)]
struct PaneRow {
    pane_id: String,
    running: Option<Vec<String>>,
    verdict: Verdict,
}

#[derive(Debug, PartialEq, Eq, Serialize)]
struct Check {
    ready: bool,
    master_pane_id: String,
    agents: Vec<AgentRow>,
    panes: Vec<PaneRow>,
}

/// Same rule as the board: the first pane of the first tab of the first
/// workspace.
fn master_pane_id(snapshot: &SessionSnapshot) -> Option<&str> {
    let workspace = snapshot.workspaces.iter().min_by_key(|ws| ws.number)?;
    let tab = snapshot
        .tabs
        .iter()
        .filter(|tab| tab.workspace_id == workspace.workspace_id)
        .min_by_key(|tab| tab.number)?;
    snapshot
        .panes
        .iter()
        .find(|pane| pane.tab_id == tab.tab_id)
        .map(|pane| pane.pane_id.as_str())
}

fn verdict(status: AgentStatus, launch_pending: bool) -> Verdict {
    match status {
        AgentStatus::Blocked | AgentStatus::Unknown => Verdict::AskUser,
        AgentStatus::Working => Verdict::Wait,
        _ if launch_pending => Verdict::Wait,
        AgentStatus::Idle | AgentStatus::Done => Verdict::Finished,
    }
}

/// `running` lists a pane's foreground commands, empty at a shell prompt and
/// `None` when unknown.
fn evaluate(
    snapshot: &SessionSnapshot,
    master: &str,
    mut running: impl FnMut(&str) -> Option<Vec<String>>,
) -> Check {
    let agents: Vec<AgentRow> = snapshot
        .agents
        .iter()
        .filter(|agent| agent.pane_id != master)
        .map(|agent| AgentRow {
            pane_id: agent.pane_id.clone(),
            name: agent.name.clone(),
            agent: agent.agent.clone(),
            status: agent.agent_status,
            verdict: verdict(agent.agent_status, agent.launch_pending),
            cwd: agent.foreground_cwd.clone().or_else(|| agent.cwd.clone()),
        })
        .collect();
    let panes: Vec<PaneRow> = snapshot
        .panes
        .iter()
        .filter(|pane| pane.pane_id != master)
        .filter(|pane| agents.iter().all(|agent| agent.pane_id != pane.pane_id))
        .map(|pane| {
            let running = running(&pane.pane_id);
            let verdict = match &running {
                Some(commands) if commands.is_empty() => Verdict::Finished,
                _ => Verdict::AskUser,
            };
            PaneRow {
                pane_id: pane.pane_id.clone(),
                running,
                verdict,
            }
        })
        .collect();
    let ready = agents
        .iter()
        .map(|agent| agent.verdict)
        .chain(panes.iter().map(|pane| pane.verdict))
        .all(|verdict| verdict == Verdict::Finished);
    Check {
        ready,
        master_pane_id: master.to_owned(),
        agents,
        panes,
    }
}

fn running_commands(info: &serde_json::Value) -> Option<Vec<String>> {
    let shell = info["shell_pid"].as_u64()?;
    let foreground = info["foreground_process_group_id"].as_u64()?;
    if shell == foreground {
        return Some(Vec::new());
    }
    let mut commands: Vec<String> = info["foreground_processes"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|process| process["name"].as_str().map(str::to_owned))
        .collect();
    if commands.is_empty() {
        commands.push("unknown".into());
    }
    Some(commands)
}

/// Sends a request and returns its result. Prints the server's error.
fn request(method: Method) -> std::io::Result<Option<serde_json::Value>> {
    let mut response = super::send_request(&Request {
        id: "cli:handoff:check".into(),
        method,
    })?;
    if response.get("error").is_some() {
        eprintln!("{response}");
        return Ok(None);
    }
    Ok(Some(response["result"].take()))
}

fn check() -> std::io::Result<i32> {
    let caller = std::env::var(crate::integration::ORCHESTRATOR_RT_PANE_ID_ENV_VAR).ok();
    let inside = std::env::var(crate::ORCHESTRATOR_RT_ENV_VAR).as_deref()
        == Ok(crate::ORCHESTRATOR_RT_ENV_VALUE);
    let Some(caller) = caller.filter(|pane| inside && !pane.is_empty()) else {
        eprintln!("refused: this is not a pane of {PRODUCT_NAME}");
        return Ok(EXIT_REFUSED);
    };
    // Resolves the inherited id even after the pane moved.
    let Some(current) = request(Method::PaneCurrent(PaneCurrentParams {
        caller_pane_id: Some(caller),
    }))?
    else {
        return Ok(1);
    };
    let Some(snapshot) = request(Method::SessionSnapshot(EmptyParams::default()))? else {
        return Ok(1);
    };
    let snapshot: SessionSnapshot =
        serde_json::from_value(snapshot["snapshot"].clone()).map_err(std::io::Error::other)?;
    let caller = current["pane"]["pane_id"].as_str();
    let Some(master) = master_pane_id(&snapshot).filter(|master| caller == Some(*master)) else {
        eprintln!("refused: only the master session can end the runtime");
        return Ok(EXIT_REFUSED);
    };

    let check = evaluate(&snapshot, master, |pane_id| {
        let result = request(Method::PaneProcessInfo(PaneProcessInfoParams {
            pane_id: Some(pane_id.to_owned()),
        }));
        running_commands(&result.ok()??["process_info"])
    });
    println!(
        "{}",
        serde_json::to_string_pretty(&check).map_err(std::io::Error::other)?
    );
    Ok(if check.ready { 0 } else { EXIT_NOT_READY })
}

#[cfg(test)]
mod tests;
