# build

build is Jayce's terminal runtime for coding agents: one master pane, a board
that shows every subagent, and a skill that teaches agents the model. It
started as a fork of herdr and no longer merges from it. `AGENTS.md` holds the
general engineering rules, and this file wins where they differ.

## Identity rules

- The product, command and every user-visible name is `build`, lowercase.
  `src/fork_identity.rs` holds `PRODUCT_NAME` and the other identity constants.
  Use them, never a new literal.
- Cargo reserves a bin target named `build`, so the package and bin are
  `build-cli`, installed as `build`. Library identifiers use `build_cli`, and
  tracing targets follow it, so log filters use `build_cli=`.
- Environment variables use `BUILD_RT_`, never bare `BUILD_`, because CI tools
  own names such as `BUILD_ID`.
- Config lives in `~/.config/build` (`build-dev` for debug builds), with
  `build.sock`, `build-client.sock`, `build-server.log` and
  `build-handoff-*.sock`. The launchd label is `dev.build.*`.
- Source tags are `build:claude` and so on, plugins use `build-plugin.toml`,
  integration hooks are `build-agent-state.*`, and the agent skill is
  `skills/build/SKILL.md`.
- Release URLs use the reserved `.invalid` domain and
  `DISTRIBUTION_ENABLED` is false. Never invent a real domain.

Names that stay on purpose, do not rename them:

- The frozen endpoint fixtures in `tests/fixtures`, and the `herdr` wire value
  of `PaneRightClickTarget::Build` that they pin.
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
the first workspace. The main screen is the board (`src/client/shell/board.rs`):
master's live terminal fills most of it, and a rail beside it holds one compact
card per subagent, sorted by urgency. Cards show the agent's current activity
and any pending question. Every agent keeps a row at all times, finished ones
included, and details only use what is left. A ticker on the rail's bottom
border reports status changes.

Master never goes full screen, by any route. The board keeps master focused,
so the streamed surface is master's box, its PTY has exactly that size (the
program reflows itself), and keys and pastes take the normal path to it.
`board_shown` enforces this: the board is up whenever the focus is on master's
tab. ctrl+b tab moves the keys to the rail (digits answer with
`pane.send_text`, Enter zooms, Esc or typing returns to master), ctrl+b plus a
number zooms into an agent, and ctrl+b space returns from a zoom.

The board is part of the layout, not an overlay, and the client entrypoint
switches it on (`ClientShellState::board`), so the classic layout code and its
tests run without it. The client only streams the focused pane, so cards poll
`pane.read`.

Agents running inside build learn this model from `skills/build/SKILL.md`
(printed by `build --skill`, compiled into the binary). Update it whenever the
layout model or a keybind it names changes, or agents report intended
behavior as bugs.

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
