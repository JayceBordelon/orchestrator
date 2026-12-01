# Orchestrator

Orchestrator is Jayce's terminal runtime for coding agents: one master pane, a board
that shows every subagent, and a skill that teaches agents the model. It
started as a fork of herdr and no longer merges from it. `AGENTS.md` holds the
general engineering rules, and this file wins where they differ.

## Identity rules

- The product is Orchestrator in everything a person reads, and the command is
  `orchestrator`. `build` stays a silent alias of the command (the same binary).
  `src/fork_identity.rs` holds `PRODUCT_NAME`, `COMMAND_NAME` and the other identity
  constants. What must still name the product of before is in `src/old_name.rs`.
  Use them, never a new literal.
- The package is `orchestrator-cli` and its bin is `orchestrator`. Tracing
  targets follow the bin, so log filters use `orchestrator=`.
- Environment variables use `ORCHESTRATOR_RT_`, never bare `BUILD_`, because CI tools
  own names such as `BUILD_ID`.
- Config lives in `~/.config/orchestrator` (`orchestrator-dev` for debug builds), with
  `orchestrator.sock`, `orchestrator-client.sock`, `orchestrator-server.log` and
  `orchestrator-handoff-*.sock`. The launchd label is `dev.orchestrator.*`.
- Source tags are `orchestrator:claude` and so on, plugins use `orchestrator-plugin.toml`,
  integration hooks are `orchestrator-agent-state.*`, and the agent skill is
  `skills/orchestrator/SKILL.md`.
- Release URLs use the reserved `.invalid` domain and
  `DISTRIBUTION_ENABLED` is false. Never invent a real domain.

Names that stay on purpose, do not rename them:

- The frozen endpoint fixtures in `tests/fixtures`, and the `herdr` wire value
  of `PaneRightClickTarget::Orchestrator` that they pin.
- `HERDR_WINDOWS_CONPTY` and `herdr-conpty.json`, which the vendored
  portable-pty loader reads. Everything under `vendor/` stays as it is.
- `LEGACY_*` names in `src/fork_identity.rs` and `src/legacy_migration.rs`,
  which must name the old product to migrate from it.
- The old product names in `tests/runtime_launcher.rs`, which prove that its
  panes are recognized and its runtime is replaced.
- `LICENSE`, and the line in `README.md` that credits herdr.

## UI model

One master pane, subagents fan out. `pane.split` opens the new pane as its
own tab (the view is never tiled). The master is the pane in the first tab of
the first workspace. The main screen is the board (`src/client/shell/board.rs`
and the modules beside it): master's live terminal fills most of it, and a line
beside it, the trunk, carries every other agent on a wire of its own, sorted by
urgency. There are no boxes. The wire is the agent's status, output runs along
it toward master, and a blocked agent turns the trunk heavy and red from the
header down to it. Cards show the current activity, a one minute trace of
output, a clock, and any pending question. Every agent keeps a row at all
times, finished ones included: with more agents than rows the rail opens more
columns, and details, live screen tails and the news feed on its last rows only
use what is left. Below 90 columns the trunk runs across under master and
carries the news.

Master never goes full screen, by any route. The board keeps master focused,
so the streamed surface is master's box, its PTY has exactly that size (the
program reflows itself), and keys and pastes take the normal path to it.
`board_shown` enforces this: the board is up whenever the focus is on master's
tab. ctrl+b tab moves the keys to the rail (digits answer with
`pane.send_text`, Enter zooms, Esc or typing returns to master), ctrl+b plus a
number zooms into an agent, and ctrl+b space returns from a zoom.

The board is part of the layout, not an overlay, and the client entrypoint
switches it on (`ClientShellState::board`), so the classic layout code and its
tests run without it. The client only streams the focused pane. Agent states,
titles and news are pushed with every snapshot (`ClientBoardView::observe`).
Screens are read with `pane.read`, right after a push says there is news and
otherwise at a pace that backs off while nothing changes, and never for master
while it streams.

`board/theme.rs` holds the design tokens (contrast checked against the
terminal's background) and the fallbacks for 256 colors, 16 colors and
`NO_COLOR`. Red is only for waiting on the user. `board/live.rs` owns time:
everything that moves by itself is in `motion_key`, sits on one 200 ms grid,
and repaints only when the key changes, so add new motion there.
`board/layout.rs` decides rows, and master's size may only depend on the window
and the number of agents. `board/draw.rs` is a pure function of the view.
`ORCHESTRATOR_RT_UI_SHOTS=dir cargo nextest run --run-ignored only board_shots`
renders real frames to look at.

Agents running inside Orchestrator learn this model from `skills/orchestrator/SKILL.md`
(printed by `orchestrator --skill`, compiled into the binary). Update it whenever the
layout model or a keybind it names changes, or agents report intended
behavior as bugs.

## Work

`src/tasks.rs` is the book of progress and tasks (`tasks.json`, private). It is pure:
`due` says what must happen and `did` what did, `src/app/api/tasks.rs` does it. Who
asks is known from the kernel (`pane_of_process`), never from a parameter. The runtime
wakes an agent that stands still (once, then every 20 minutes, at most 6 times, then one
notification, and only progress resets it) and never prompts over a half typed message
or into a question. The rules every session gets are `skills/rules/*.md`, printed by
`orchestrator rules` for the caller's role, which the Claude hook runs at session start.
Why the 30 known tests fail is in `KNOWN.md`, and every remaining use of the old name in
`scripts/rename/remaining.tsv`, which `scripts/test_rename_gate.py` holds.

Untrusted text (titles, pane screens) goes through `ui::sanitize_line` before
it is drawn. The board's layout test renders a matrix of sizes, counts and text
shapes. Extend it rather than adding one-off cases.

Making an API method callable from the TUI means flipping its client_shell
column in `src/api/schema.rs` and freezing its shape digest in
`advertised_client_shell_method_shapes_stay_at_the_v1_contract`. Never
rewrite the published fixture.

## macOS launchd

macOS 26.5 loads a `launchctl bootstrap` job but no longer starts it, even
with RunAtLoad. `spawn_launchd_job` therefore omits RunAtLoad and runs
`launchctl kickstart` explicitly. Do not reintroduce RunAtLoad-only startup.

## Testing

Use `cargo nextest run` (brew `cargo-nextest`), never bare `cargo test` for
the full suite: tests share process state and one panic cascades into dozens
of bogus PoisonError failures. The branch has ~30 known failures that expect
the removed spaces sidebar or the disabled remote install. Before blaming a
change, diff failures against a baseline run of the previous commit.

## Writing style

No em dashes and no semicolons in anything user facing: strings, docs,
comments, commit messages.
