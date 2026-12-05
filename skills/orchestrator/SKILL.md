---
name: orchestrator
description: "Control the Orchestrator agent runtime, the server behind the Orchestrator Mac app, whose command is `orchestrator`. This is not about compiling code. Use only when the user explicitly means the Orchestrator runtime or asks to use it to inspect or control panes, tabs, workspaces, commands, or another agent. Do not use merely because a task could benefit from a background terminal, delegation, or parallel work. Requires ORCHESTRATOR_RT_ENV=1."
---

# Orchestrator

Orchestrator organizes terminals into workspaces, tabs, and panes, recognizes coding agents running inside panes, and exposes the current session through the `orchestrator` CLI.

Before issuing any control command, verify that this agent is running inside a Orchestrator-managed pane:

```bash
test "${ORCHESTRATOR_RT_ENV:-}" = 1
```

If the check fails, say that you are not running inside Orchestrator and stop. Do not inspect or control the focused Orchestrator session from outside Orchestrator.

When the check passes, the `orchestrator` binary in `PATH` talks to the current session. Use it to inspect neighboring work, create terminal layout, start agents and commands, read output, and wait for state changes.

## Learn the current CLI

The installed binary is the authority for command syntax. Start with:

```bash
orchestrator --help
```

Then print the relevant command group by running the group without a subcommand:

```bash
orchestrator agent
orchestrator pane
orchestrator workspace
orchestrator tab
orchestrator worktree
orchestrator terminal
orchestrator notification
orchestrator integration
orchestrator session
orchestrator machine
```

Never run bare `orchestrator`: on macOS it starts a runtime if none runs and opens the app for the user, which an agent never needs. Do not probe a mutating nested command by omitting arguments. Commands such as `orchestrator workspace create` are valid with defaults and will execute.

Most control commands return JSON. Read identifiers and state from those responses instead of predicting them.

## Understand layout, panes, and agents

Choose the primitive that matches the job:

- Workspace, tab, and pane topology organize terminal locations.
- Pane commands control raw terminals, shells, tests, servers, input, and output.
- Agent commands control the recognized coding agent currently occupying a pane.

A pane exists whether or not it contains an agent. `agent start` requires an existing available shell pane and never creates, splits, or moves layout. Use pane commands for ordinary processes. Use agent commands when Orchestrator must validate agent identity or interpret `idle`, `working`, `blocked`, `done`, and `unknown` lifecycle states.

Agent commands accept either a unique live agent name or the pane ID currently hosting that agent. They do not accept terminal IDs or bare agent-kind labels. Names must match `[a-z][a-z0-9_-]{0,31}` and be unique among live agents. A name follows the current pane occupant and is cleared when that agent exits, is released, or is replaced. Suspending an agent with Ctrl+Z and running a non-agent command preserves its identity while the exact process remains alive. This does not preserve the original identity across another recognized agent taking over. A retained identity does not mean the agent is in the foreground; inspect the pane before sending input.

`idle` and `done` normally indicate the agent is ready for input; neither guarantees that an unfamiliar approval dialog was recognized or that a retained agent is in the foreground. The CLI/API uses the server's seen state to distinguish them; explicit focus commands mark the target seen, while reads do not. Each TUI client tracks viewed completions independently, so its Done badge can differ from the CLI or another client's badge. Antigravity and Grok can be idle while background tasks or subagents keep running, so a settled-state wait is not proof those jobs have finished. `blocked` means Orchestrator recognized an approval or question UI. `unknown` means an agent is present but Orchestrator cannot classify it confidently; it does not prove completion.

## Use IDs and caller context

Public IDs are opaque stable handles:

- workspace: `w1`
- tab: `w1:t1`
- pane: `w1:p1`

Closed tab and pane IDs are not reused. A pane moved into another workspace receives a new workspace-qualified pane ID. After `pane move`, continue with `.result.move_result.pane.pane_id` or the live agent name. The old value is reported as `.result.move_result.previous_pane_id`; only the moved process's inherited caller context keeps resolving that old ID, so do not use it as a general agent target.

Orchestrator injects the caller's context into each managed pane:

```bash
printf '%s\n' "$ORCHESTRATOR_RT_WORKSPACE_ID" "$ORCHESTRATOR_RT_TAB_ID" "$ORCHESTRATOR_RT_PANE_ID"
```

Prefer `--current` when a pane command should target the calling pane. An omitted `pane split` target uses the calling pane when `ORCHESTRATOR_RT_PANE_ID` is available, otherwise the focused pane. Other commands may use the UI-focused pane, which can belong to the user or another client.

Discover live state with:

```bash
orchestrator workspace list
orchestrator tab list --workspace "$ORCHESTRATOR_RT_WORKSPACE_ID"
orchestrator pane current --current
orchestrator pane list --workspace "$ORCHESTRATOR_RT_WORKSPACE_ID"
orchestrator agent list
```

Creation responses expose the IDs to use next. `workspace create` returns `.result.workspace`, `.result.tab`, and `.result.root_pane`. `tab create` returns `.result.tab` and `.result.root_pane`. `pane split` returns the new pane as `.result.pane`.

IDs and live agent names are scoped to one server. Two saved SSH machines can both have `w1:p1` or an agent named `reviewer`. Without `--machine`, commands in your pane use the inherited session and socket context.

To control a saved SSH machine, use the same global prefix for discovery and every later command:

```bash
orchestrator --machine <label-or-id> agent list
orchestrator --machine <label-or-id> pane list
orchestrator --machine <label-or-id> agent prompt <remote-agent-name> "Reply with your current status." --wait --timeout 120000
```

The selector must be an enabled saved profile ID or a unique, case-sensitive label, not an arbitrary SSH hostname. Commands use that profile's remote session. Do not combine `--machine` with `--session`. Discover IDs on that machine; inherited local IDs and `--current` do not identify remote panes.

Both installations must support machine API forwarding, and the remote server must already be running and API-compatible. Forwarding never installs, starts, or restarts a server and never falls back to Local. Local configuration, session management, installation commands, and interactive attachment are not forwarded. Remote worktree paths must be absolute, `~`, or start with `~/`; plugin link paths must be absolute. A connection failure does not prove a mutation was not applied: inspect remote state before retrying.

`orchestrator machine list` lists saved connection profiles, not a cross-machine pane inventory; add `--json` for scripts. Only add, remove, enable, or disable profiles when the user asks. Removing a profile disconnects the client but does not stop remote sessions. Interactive `machine add` discovers running remote sessions and may ask the user to pick one; non-interactive setup uses the remote default session unless `--remote-session` is explicitly supplied. Use `orchestrator machine status [<label-or-id>] --json` to diagnose a failing machine. `orchestrator machine reconnect` needs the user to complete SSH authentication in their terminal; do not run it for them. Setup asks before stopping an incompatible server and defaults to No; do not approve replacement without the user's consent. Experimental handoff is not part of `machine add`.

## How Orchestrator lays out work

Orchestrator never tiles. The user talks to one master pane, the pane in the first tab of the first workspace. Every other pane lives alone in its own tab. `pane split` therefore opens the new pane as a new background tab in the caller's workspace. It still requires `--direction` for compatibility, but the value is ignored. This is intended, not a bug: do not report it as one, do not inspect the caller's layout, and do not pick a split direction.

Master may run as `orchestrator master`, which hosts Claude Code in print mode with stream-json in its pane, so the app can show each reply as it is written. Its pane shows Claude Code's working line, prompt box and question menu as usual, and the runtime reads them as usual, but Claude Code's own interactive menus (`/model`, `/config`, `/resume`, plan mode) are not there. Commands such as `/compact` and skills such as `/teardown` work. This is intended, not a bug. Subagents stay interactive Claude Code.

### Projects

The app is the conversation with the home orchestrator, and nothing else is opened by hand: there is no window on a folder that the user opens. `orchestrator open [<dir>]` (`project.open`) still makes a folder a project of the runtime, a workspace of its own whose first pane is that project's orchestrator, but it is internal now, shows no window and is not in the help. Do not offer it to the user.

Where projects exist, each orchestrator is master of its own workspace only. The agents it starts live in its workspace (`pane split --current` already does that), their questions and task news come to it and not to another project's orchestrator, and `agent answer` works only for agents of its own workspace. Sessions in a project never ask before a command, whatever the setting says. `orchestrator rules` gives every project's orchestrator the orchestrator rules. Handoffs and `/teardown` belong to the home orchestrator. An agent can not open a project: `project.open` is for the person, the app and an orchestrator. Opening a folder that is open already starts nothing and answers with the workspace that is there.

The user watches the work in the Orchestrator Mac app. It shows master and a card for every subagent, finished ones included, with what it is doing, and puts agents waiting on the user first, with their question. What the user types goes to master: an agent takes no keys from the app. Focusing another pane or tab from the CLI does not change what the user sees. Your subagents appear as soon as they start, so you do not need to tell the user how to watch them. Give each subagent a short name when you start it, since the app labels its card by that name.

### An agent's window

Every agent that writes gets a window of its own in the app, on the one directory it works in: the checkout it stands in (its git worktree, when it has one), else the folder it stands in. The window opens by itself with the agent's first `Edit`, `Write`, `MultiEdit` or `NotebookEdit` inside that directory, is called by the agent's name and its branch, shows that directory's files in an editor, and shows only that agent's edits as its own: the lines it writes appear in the open file with its name, and a file it changed that is not in front gets a mark. Beside the editor are a live preview of a frontend, the tests that cover a change, and the agent's progress over time. The window closes when the agent's pane or task closes. The user can close it and open it again from the agent's row.

You do not have to do anything for it. Two things make it better:

- Work in a directory of your own. A window shows one directory, so an agent in its own worktree is seen apart from every other agent. A file you write outside your directory, such as notes elsewhere, opens no window.
- Ask for the window when you want it before your first write, or on another directory: `orchestrator ide open` shows where you stand, `orchestrator ide open --dir <dir>` shows exactly that directory (a package inside a repo, for example) and moves your window there, and `orchestrator ide close` closes it. An orchestrator or the agent's parent can do the same for an agent with `--agent <name>`, and `orchestrator task open <agent> "<goal>" --ide [<dir>]` opens the agent's window together with its task.

The runtime knows which agent wrote a file from the hook that runs after those tools (the journal's `edited` entry). A file written some other way, such as by a shell command, a formatter or git, still shows as changed, without a name. The user can type in the same files. Text the user has not saved is never replaced by your write: the app shows your change beside it and the user chooses, so read a file again before you edit it if the user may be in it. This is intended, not a bug.

## Start and coordinate an agent

Use the current working directory. Do not create a workspace, worktree, or different cwd unless the user explicitly requests that topology or location. Open the subagent's pane in the background so the user stays in master:

```bash
orchestrator pane split --current --direction right --cwd "$PWD" --no-focus
```

Read the new pane ID from `.result.pane.pane_id`.

An available shell pane must be at its interactive prompt, with the shell itself in the foreground and no foreground command, editor, or agent running. Start a supported agent in that pane with a useful unique name:

```bash
orchestrator agent start reviewer --kind claude --pane <returned-pane-id>
```

Whether agents run without permission questions is one setting of the user (`orchestrator config bypass-permissions`). It is added for you, so do not pass a flag for it, and never change the setting unless the user asks. A mode you name yourself stays.

Only Claude Code is recognized, so use `--kind claude`. Run `orchestrator agent` to inspect the options. Pass native agent arguments only after `--`:

```bash
orchestrator agent start reviewer --kind claude --pane <returned-pane-id> -- <agent-args...>
```

A successful `agent start` returns only after Orchestrator detects the expected agent in the same pane and considers it ready for interactive input. If the agent is blocked during startup, the command returns `agent_not_ready` immediately but keeps the name available for `agent read`. Tell whoever gave you your work what it asks, and wait until the agent becomes idle before prompting it. Startup defaults to a 30-second timeout.

Submit work through the agent surface:

```bash
orchestrator agent prompt reviewer "Review the current diff and report only actionable findings." --wait --timeout 120000
```

`agent prompt` honors the pane's live bracketed-paste mode and sends text followed by encoded Enter as one ordered submission. It reports successful submission only after both have been written; that alone does not prove the agent started a turn. For Codex on Windows, Orchestrator sends a paste boundary before Enter so submission does not depend on prompt size. It rejects an agent already waiting at an approval or question dialog with `agent_blocked` before sending any input. Inspect the blocked UI and ask the user before answering it. While an agent is blocked, `agent send-keys`, `pane send-text`, `pane send-keys` and `pane run` into its pane are refused with `agent_asks` for everyone but the orchestrator, whose input is recorded as a passed answer. The user answers at the agent's own terminal. For normal agent work, `--wait` is enough: it waits for the first settled `idle`, `done`, or `blocked` state. Do not repeat those defaults with `--until`.

With `--wait`, a prompt sent from a non-working state must produce observed `working` or `blocked` activity. After submission, Orchestrator waits up to five seconds for that activity; unrelated `idle`, `done`, or session changes do not satisfy this gate. It returns `agent_prompt_stalled` if no activity is observed, or `timeout` if the caller's timeout expires first. The caller timeout includes submission time. Without a timeout, the settled-state wait is indefinite after activity is observed. This wait tracks lifecycle state, not an individual turn; if the agent is already working, completion of the active turn may satisfy it.

Use `--until` only for a state-specific workflow, such as waiting for an already-running agent to request input:

```bash
orchestrator agent wait reviewer --until blocked --timeout 120000
```

Without `--until`, standalone `agent wait` uses the same settled-state defaults as `agent prompt --wait`.

Use logical keys for interactive agent UI controls:

```bash
orchestrator agent send-keys reviewer esc
orchestrator agent send-keys reviewer ctrl+c
```

Orchestrator validates all keys before writing any bytes. Read the result through the resolved agent:

```bash
orchestrator agent get reviewer
orchestrator agent read reviewer --source recent-unwrapped --lines 120
```

When a subagent asks for a decision, the server tells master in a prompt that starts with `[Orchestrator]` and names the agent and the question. It waits while master asks something itself or holds a half typed message. If you are master: read the question with `orchestrator agent read <TARGET> --source detection`, put it to the user in words, and wait. Never choose for the user. Pass their answer on with `orchestrator agent answer <TARGET> <OPTION> --question <ID>`. Only master's pane may call it, a question that changed refuses with `question_changed`, and the record keeps what was asked and what was sent. In the desktop app agents are for seeing, so the user also tells master to stop or close an agent.

If a wait fails or returns `blocked`, inspect `agent get` and `agent read` before deciding what input to send. A timeout or stalled response does not prove the prompt was never delivered; do not blindly submit it again. Use the pane surface only when raw terminal control is intentional.

## Progress, tasks and rules

`orchestrator rules` prints the rules of your role. Follow them.

- The Mac stays awake while agents work, and `orchestrator awake` says how it is set. Only the person changes it, so tell them when it should be different. When a sleep cut you off, you are prompted to go on by itself.
- Say how far you are with `orchestrator progress <done> <total> "<now>"`, at the start, after each assignment and at the end. It speaks for the agent in whose pane it runs and for no other. Without arguments it shows every agent. Name the assignments with `--assignment done:<text>`, `current:`, `open:` or `blocked:`.
- `orchestrator task open <agent> "<goal>" --done-when "<check>"` after you start an agent. If you made its pane with `pane split`, you are its parent, so you change and close its task. For any other agent it is refused with `not_your_task`. `orchestrator task` shows what is open.
- `orchestrator task wait <agent> <minutes> "<what>"` while a job runs by itself, `ask` when you need an answer, `resume` when it is over, `note` for what happened.
- `orchestrator task close <agent> "<result>"` refuses while work, questions or children are open, and closes the pane otherwise. `drop` files a task without touching the pane.
- The runtime wakes an agent that stands still with work left, and tells the orchestrator of questions, ends and sessions that are gone. Do not poll for that.

`orchestrator ui show settings [page] [name]` opens a page in the desktop app. Only the orchestrator may call it and it changes nothing.

## Run an ordinary command in another pane

Open a background pane in its own tab, preserve the caller's working directory, and keep user focus on master:

```bash
orchestrator pane split --current --direction right --cwd "$PWD" --no-focus
```

Read the new pane ID from `.result.pane.pane_id`, then run and inspect the command:

```bash
orchestrator pane run <returned-pane-id> "just test"
orchestrator pane wait-output <returned-pane-id> --match "test result" --timeout 120000
orchestrator pane read <returned-pane-id> --source recent-unwrapped --lines 120
```

`pane run` queues command text and Enter together; success acknowledges admission, not command execution. On macOS, `pane run` and `agent start` reject a command that exceeds the terminal's current canonical line-input limit before queuing it. Wait for the interactive shell prompt before retrying. The check covers this submission, not an earlier incomplete line or a later terminal-mode change. `pane wait-output` searches the selected snapshot immediately, so output that already exists can match. Use `--match <text>` for a literal substring or `--regex <pattern>` for a Rust regular expression. Omitting `--timeout` allows an indefinite wait.

Use the read source that matches the task:

- `visible`: the currently rendered viewport.
- `recent`: recent rendered output, including soft wraps.
- `recent-unwrapped`: recent output with soft wraps joined; prefer it for logs and transcripts.
- `detection`: the plain-text bottom-buffer snapshot used for agent detection.

Use `--format ansi` when colors and terminal styling are evidence. Otherwise use text.

`--lines` asks Orchestrator for more rows from the pane's available screen and host scrollback. Alternate-screen rows do not enter ordinary host scrollback. For supported idle agents, Orchestrator can collect application-owned history and restore the viewport afterward, but not every application or response can be recovered this way.

If a larger recent read still does not reveal the completed response, ask the agent to write it as Markdown in a temporary directory and reply only with the file path, then read that file on the same machine. Use this only as a fallback; do not request file output in the initial prompt.

## End the runtime and hand off

`/teardown` is the only way an agent may end the runtime, and only master may run it, when the user asks. It waits for every agent, writes a handoff for the next session and then shuts everything down. If you are not master, do not run any part of it: finish your task, leave your result where master can read it, and stop. `orchestrator skill print teardown` prints it.

Handoffs live in one directory per machine (`orchestrator handoff path`). `orchestrator handoff list` and `orchestrator handoff latest` only read. Do not consume a handoff you were not asked to pick up. The next fresh launch prompts its master with the newest unused one and marks it used.

## Safety and coordination rules

- Use `--no-focus` for background work unless the user asked to switch context.
- Use `--current`, an explicit pane ID, or a unique agent name. Do not rely on another client's focused pane.
- Parse IDs from JSON responses. Do not derive them from the order agents are shown in or from examples.
- Do not close workspaces, tabs, panes, or sessions you did not create unless the user explicitly asked. Ordinary CLI/API closes ask for no confirmation. `workspace close --group` closes the primary workspace and its linked worktree workspaces; never add it merely to bypass `workspace_group_close_required`.
- Use `--trust-repository` only after the user has verified the repository. It grants per-request Git trust; it is not a routine retry for a failed worktree command.
- Client and server versions can differ after an update. Check `orchestrator status` before relying on new server features. A missing method is not permission to stop or upgrade a server.
- Never run `orchestrator server stop` from an active session unless the user explicitly intends to stop the server and its pane processes.
- Never kill the main Orchestrator process. Use named test sessions for experiments that need an isolated server.
- CLI server errors are JSON on stderr with exit status 1. CLI syntax errors exit with status 2.
