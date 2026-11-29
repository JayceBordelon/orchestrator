# build (herdr fork)

build is Jayce's fork of herdr with a right-side agent panel and message feed.
The Cargo package and bin are `build-cli` (Cargo reserves `build`), installed as `build`. It runs
beside stock herdr: config in `~/.config/build`, launchd label `dev.build.*`.
Upstream remote is `herdrdev/herdr`. Upstream's AGENTS.md still applies except
where this file overrides it.

## Identity rules

Renamed to build: user-visible strings (CLI help, errors, TUI notices, window
title), file names inside the build config dir (`build.sock`, `build-client.sock`,
`build-server.log`, `build-handoff-*.sock`), and the launchd label.

Kept as herdr on purpose, do not rename: `HERDR_*` env vars (agents and shell
integrations read them), protocol and source tags (`herdr:claude` etc.),
`herdr-plugin.toml`, integration install file names (shared with stock herdr
to avoid duplicate hooks), remote install markers and the remote binary name,
serde config keys and values (`delivery = "herdr"`, `[ui.toast.herdr]`),
`~/.herdr/worktrees` and upstream URLs. `src/fork_identity.rs`
holds the fork constants.

Tracing targets follow the bin name, so log filters use `build_cli=`, not `herdr=`.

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
switches it on (`ClientShellState::board`), so upstream's classic layout code
and its tests run without it. Keep that code upstream-shaped. The client only
streams the focused pane, so cards poll `pane.read`.

Agents running inside build learn this model from `skills/herdr/SKILL.md`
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
