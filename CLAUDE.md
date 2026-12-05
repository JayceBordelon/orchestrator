# Orchestrator

Orchestrator is Jayce's runtime for Claude Code agents, seen through the Mac app in
`desktop/`: one master pane, a card for every subagent, and a skill that teaches
agents the model. The server runs on macOS and Linux. There is no terminal view. It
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
  panes are recognized.
- `LICENSE`, and the line in `README.md` that credits herdr.

## The model

One master pane, subagents fan out. `pane.split` opens the new pane as its own tab
(the layout is never tiled). The master is the pane in the first tab of the first
workspace. A folder opened with `orchestrator open` (`project.open`) is a project: a
workspace with `project_root` whose first pane is a master of its own, and the first
workspace stays the home master. `src/app/api/masters.rs` is the one place that says
who a master is and which master answers for a pane (`is_master`, `master_of`). Use
it, never the position. Design: `kept/ide/PROJECTS-DESIGN.md` in the work folder.
Projects are internal: the app opens no window on a folder by hand, and `open` is not
in the help.

The app's windows beside the conversation are the agents': one per agent, on the
directory it works in, opened by its first reported write there or by
`orchestrator ide open [--dir]` (`agent.ide`, the journal's kind `ide`, also sent by
`task open --ide`). See `desktop/ARCHITECTURE.md`.

The Mac app (`desktop/ARCHITECTURE.md`) is the only view. It speaks the
JSON API and, for the terminals it shows, the client socket: the wire enums in
`src/protocol/wire.rs` keep their variant order and `PROTOCOL_VERSION` must match the
app's `Identity.clientProtocol`. `mod protocol` allows dead code because its client
half (decoders) stays with the frozen codec and its round trip tests.

On macOS the plain `orchestrator` starts the runtime if none runs, the way the app
does (it ends nothing), and opens the app. Elsewhere it points to `--help`.

Agents running inside Orchestrator learn this model from `skills/orchestrator/SKILL.md`
(printed by `orchestrator --skill`, compiled into the binary). Update it whenever the
model changes, or agents report intended behavior as bugs.

Only Claude Code is integrated and identified. `detect::Agent` and
`IntegrationTarget` keep their other variants because reported names and the frozen
client endpoint contract name them.

## Work

`src/tasks.rs` is the book of progress and tasks (`tasks.json`, private). It is pure:
`due` says what must happen and `did` what did, `src/app/api/tasks.rs` does it. Who
asks is known from the kernel (`pane_of_process`), never from a parameter. The runtime
wakes an agent that stands still (once, then every 20 minutes, at most 6 times, then one
notification, and only progress resets it) and never prompts over a half typed message
or into a question. The rules every session gets are `skills/rules/*.md`, printed by
`orchestrator rules` for the caller's role, which the Claude hook runs at session start.
Why two tests are ignored is in `KNOWN.md`, and every remaining use of the old name in
`scripts/rename/remaining.tsv`, which `scripts/test_rename_gate.py` holds.

The client_shell column in `src/api/schema.rs` and its shape digests in
`advertised_client_shell_method_shapes_stay_at_the_v1_contract` are a frozen
contract. Never rewrite the published fixture.

## macOS launchd

macOS 26.5 loads a `launchctl bootstrap` job but no longer starts it, even
with RunAtLoad. `spawn_launchd_job` therefore omits RunAtLoad and runs
`launchctl kickstart` explicitly. Do not reintroduce RunAtLoad-only startup.

## Testing

Use `cargo nextest run` (brew `cargo-nextest`), never bare `cargo test` for
the full suite: tests share process state and one panic cascades into dozens
of bogus PoisonError failures. Two tests are `#[ignore]`d with a letter for their
cause, see `KNOWN.md`. Nothing else may fail. The server must keep building on
Linux: `just linux-check` type checks it from macOS.

## Writing style

No em dashes and no semicolons in anything user facing: strings, docs,
comments, commit messages.
