# build

build is a terminal runtime for coding agents. You talk to one master agent,
it fans work out to subagents, and a board keeps all of them on screen. A
background server owns the terminals, so closing the window does not stop work.

## Install

You need Rust and Zig 0.16.

```bash
cargo build --release
install -m 755 target/release/build-cli ~/.local/bin/build
```

Cargo reserves the name `build` for its own output, so the compiled binary is
called `build-cli` and is installed as `build`.

## Use

`build` ends every old runtime of this user without asking, then starts a fresh one with master in pane one. Master is the `master_command` from config.toml (default `ccd`, or `claude` when that does not exist), run through your interactive shell. The previous layout is kept as `session.previous.json`. Inside a pane it refuses. `build attach` rejoins the running runtime and ends nothing. Naming a session or socket also ends nothing.

```bash
build            # fresh start
build attach     # rejoin the running runtime
build --help
build --skill    # what agents are told about the runtime
```

Settings live in `~/.config/orchestrator/config.toml`. Print the defaults with
`build --default-config`.

## Ending a session

Type `/teardown` in the master session. It waits for every agent, writes a handoff, then shuts the whole runtime down. Blocked agents and unclear states are put to you, never answered or cut off silently. The next `build` gives the newest unused handoff to its master once and keeps the file as `*.used.md`.

Handoffs live in one directory per machine: `$BUILD_HANDOFF_DIR`, else `${XDG_STATE_HOME:-$HOME/.local/state}/build/handoffs`. `build handoff list` shows them. `build handoff path|new|write|latest|consume|check` are what the skill and the launcher use.

`build` keeps the skill at `${CLAUDE_CONFIG_DIR:-$HOME/.claude}/skills/teardown/SKILL.md` up to date. It never touches a file there that it did not write. Delete the marker line in it to keep your own edits. `build skill print teardown` prints it.

## Develop

```bash
cargo nextest run
```

Read [`CLAUDE.md`](CLAUDE.md) and [`AGENTS.md`](AGENTS.md) before making changes.

## License and credit

build is a derivative of [herdr](https://github.com/herdrdev/herdr) and is licensed under the [Apache License 2.0](LICENSE).
