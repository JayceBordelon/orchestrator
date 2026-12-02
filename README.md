# Orchestrator

Orchestrator is a runtime for Claude Code agents, seen through its Mac app. You talk
to one master agent, it fans work out to subagents, and the app keeps all of them in
sight. A background server owns the terminals, so closing the window does not stop
work. The server also builds and runs on Linux, for example in a VM, and saved SSH
machines can be controlled with `orchestrator --machine`.

## Install

You need Rust and Zig 0.16.

```bash
cargo build --release
install -m 755 target/release/orchestrator ~/.local/bin/orchestrator
```

## Use

The Mac app starts the runtime and shows it. On macOS, `orchestrator` with no
arguments does the same from a terminal: it starts the runtime if none runs (it ends
nothing, and a saved session is restored) and opens the app. Master is the
`master_command` from config.toml (default `ccd`, or `claude` when that does not
exist), run through your interactive shell.

```bash
orchestrator            # macOS: start the runtime if needed and open the app
orchestrator --help
orchestrator --skill    # what agents are told about the runtime
```

Settings live in `~/.config/orchestrator/config.toml`. Print the defaults with
`orchestrator --default-config`.

## Ending a session

Type `/teardown` in the master session. It waits for every agent, writes a handoff, then shuts the whole runtime down. Blocked agents and unclear states are put to you, never answered or cut off silently. When the runtime next starts without a saved session, its master gets the newest unused handoff once, and the file is kept as `*.used.md`.

Handoffs live in one directory per machine: `$ORCHESTRATOR_HANDOFF_DIR`, else `${XDG_STATE_HOME:-$HOME/.local/state}/orchestrator/handoffs`. `orchestrator handoff list` shows them. `orchestrator handoff path|new|write|latest|consume|check` are what the skill and the launcher use.

`orchestrator` (the plain command) keeps the skill at `${CLAUDE_CONFIG_DIR:-$HOME/.claude}/skills/teardown/SKILL.md` up to date. It never touches a file there that it did not write. Delete the marker line in it to keep your own edits. `orchestrator skill print teardown` prints it.

## Develop

```bash
cargo nextest run
```

Read [`CLAUDE.md`](CLAUDE.md) and [`AGENTS.md`](AGENTS.md) before making changes.

## License and credit

Orchestrator is a derivative of [herdr](https://github.com/herdrdev/herdr) and is licensed under the [Apache License 2.0](LICENSE).
