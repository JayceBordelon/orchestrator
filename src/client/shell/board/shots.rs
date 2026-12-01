//! Renders real frames of the board to text and SVG, to look at.
//! `ORCHESTRATOR_RT_UI_SHOTS=dir cargo nextest run --run-ignored only board_shots`

use super::*;
use crate::api::schema::AgentStatus;
use crate::terminal_theme::{RgbColor, TerminalTheme};
use ratatui::style::Color;
use std::fmt::Write as _;
use std::time::{Duration, Instant};

struct Scene {
    name: &'static str,
    size: (u16, u16),
    agents: Vec<(&'static str, &'static str, AgentStatus, u64, &'static str)>,
    master: AgentStatus,
    selected: usize,
    zoom: Option<usize>,
    light: bool,
    level: ColorLevel,
    /// Keys pressed before the frame.
    keys: &'static [u8],
}

impl Scene {
    fn new(name: &'static str, size: (u16, u16), count: usize) -> Self {
        use AgentStatus::{Blocked, Done, Idle, Working};
        const UI: &str = "⏺ Update(src/client/shell/board/draw.rs)\n  ⎿  Added 42 lines, removed 17 lines\n⏺ Bash(cargo nextest run board::)\n  ⎿  39 tests run: 39 passed\n⏺ The trunk now carries the alarm down to the agent.\n✻ Refactoring the rail… (12m 04s · ↓ 48k tokens)\n";
        const TESTS: &str = "⏺ Bash(cargo nextest run -j 4 --no-fail-fast)\n  ⎿     Compiling orchestrator-cli v0.9.5\n        Running 3973 tests across 19 binaries\n✻ Running the suite… (3m 10s)\n";
        const ASK: &str = "☐ File\n\nWhich file should I summarize?\n\n❯ 1. Board.rs\n     src/client/shell/board.rs\n  2. Peek history\n  3. Agent skill\n  4. Type something.\n\nEnter to select · ↑/↓ to navigate · Esc to cancel\n";
        const PERMIT: &str = "• Running cleanup step\n\n  Allow command rm -rf target/debug in the worktree?\n  1. Yes\n  2. Yes, and do not ask again\n  3. No\n";
        const DONE: &str = "❯ Count the lines in board.rs\n  Read 1 file\n● src/client/shell/board.rs has 841 lines.\n\n✻ Cogitated for 4s\n";
        const LINT: &str = "• cargo clippy finished\n• No warnings.\n";
        const DOCS: &str = "⏺ Update(docs/board.md)\n  ⎿  Added 12 lines\n⏺ Reading skills/orchestrator/SKILL.md\n✻ Writing… (41s)\n";
        let all = [
            ("ui-redesign", "redesign the board", Working, 724, UI),
            ("asker", "summarize a file", Blocked, 67, ASK),
            ("teardown", "handoff skill", Working, 190, TESTS),
            ("quick-count", "count lines", Done, 250, DONE),
            ("rename", "rename to build", Working, 2482, UI),
            ("cleanup", "free disk space", Blocked, 7, PERMIT),
            ("lint", "clippy", Idle, 545, LINT),
            ("docs", "document the board", Working, 41, DOCS),
        ];
        let names = [
            "api-schema",
            "pty-size",
            "flaky-test",
            "changelog",
            "release-notes",
            "nix-build",
            "windows-ci",
            "theme-latte",
            "perf-trace",
            "wire-fuzz",
            "readme-zh",
            "session-log",
            "修复认证中间件",
            "sock-perm",
            "kbd-kitty",
            "zoom-mouse",
        ];
        let agents = (0..count)
            .map(|index| match all.get(index) {
                Some(agent) => *agent,
                None => {
                    let (_, task, status, since, screen) = all[(index * 3) % all.len()];
                    let status = if status == Blocked { Done } else { status };
                    (
                        names[index % names.len()],
                        task,
                        status,
                        since + index as u64 * 13,
                        screen,
                    )
                }
            })
            .collect();
        Self {
            name,
            size,
            agents,
            master: Working,
            selected: 0,
            zoom: None,
            light: false,
            level: ColorLevel::True,
            keys: b"",
        }
    }

    fn all_done(mut self) -> Self {
        for agent in &mut self.agents {
            agent.2 = AgentStatus::Done;
            agent.4 = if agent.4.contains("cargo clippy") {
                agent.4
            } else {
                "⏺ Bash(cargo nextest run)\n  ⎿  3943 passed\n● Done. All callers moved over and the suite matches the baseline.\n"
            };
        }
        self.master = AgentStatus::Idle;
        self
    }
}

fn master_screen(cols: usize) -> String {
    let rule = "─".repeat(cols);
    format!(
        "⏺ I split the work across the agents on the right and I am waiting on one answer.\n\n  ⎿  asker wants to know which file to summarize\n\n⏺ Meanwhile the rename is through stage one and the launcher has started. When teardown\n  finishes I will merge all four branches and run the whole suite once more.\n\n✻ Coordinating… (2m 04s · ↓ 8.1k tokens)\n\n{rule}\n❯ \n{rule}\n  ⏵⏵ auto mode on (shift+tab to cycle)"
    )
}

fn frame(scene: &Scene) -> Buffer {
    let (cols, rows) = scene.size;
    let mut state = ClientShellState::new(ClientShellConfig::from_config(
        &crate::config::Config::default(),
    ));
    state.board = true;
    state.color_level = scene.level;
    let background = if scene.light {
        state.config.palette = Palette::catppuccin_latte();
        RgbColor {
            r: 239,
            g: 241,
            b: 245,
        }
    } else {
        state.config.palette = Palette::catppuccin();
        RgbColor {
            r: 24,
            g: 24,
            b: 37,
        }
    };
    state.host_theme = TerminalTheme {
        background: Some(background),
        ..TerminalTheme::default()
    };
    let mut snapshot = snapshot_with(scene.agents.len(), "");
    for (agent, (name, task, status, _, _)) in snapshot.agents.iter_mut().zip(&scene.agents) {
        agent.name = Some((*name).into());
        agent.title = Some((*task).into());
        agent.agent_status = *status;
    }
    let mut master = subagent(0, "");
    master.pane_id = "pane_1".into();
    master.tab_id = snapshot.panes[0].tab_id.clone();
    master.agent_status = scene.master;
    snapshot.agents.insert(0, master);
    state.set_snapshot(Box::new(snapshot));
    state.last_composed_size = Some(scene.size);

    // Some history: traces, clocks and news, as of `now`.
    let start = Instant::now();
    let now = start + Duration::from_secs(60);
    for second in 0..60u64 {
        let at = start + Duration::from_secs(second);
        for (index, (_, _, status, _, screen)) in scene.agents.iter().enumerate() {
            if *status == AgentStatus::Working {
                let noise = (0..((second / 5 * 7 + index as u64 * 5) % 11).pow(2) / 9)
                    .map(|line| format!("out {second} {line}\n"))
                    .collect::<String>();
                let text = format!("{noise}{screen}");
                state
                    .board_view
                    .set_screen(&format!("sub_{index}"), &text, at);
            }
        }
        state.board_view.advance(at);
    }
    for (index, (name, _, status, since, screen)) in scene.agents.iter().enumerate() {
        let pane_id = format!("sub_{index}");
        state.board_view.set_screen(&pane_id, screen, now);
        if let Some(track) = state.board_view.tracks.get_mut(&pane_id) {
            track.since = now - Duration::from_secs(*since);
            // Seen finishing, rather than found idle.
            track.finished = (*status == AgentStatus::Done).then_some(track.since);
        }
        let news = match status {
            AgentStatus::Done | AgentStatus::Idle => News::Finished,
            AgentStatus::Blocked => News::NeedsYou,
            _ => continue,
        };
        state.board_view.events.push(BoardEvent {
            name: (*name).into(),
            news,
            at: now - Duration::from_secs(*since),
        });
    }
    state.board_view.events.sort_by_key(|event| event.at);
    if let Some(track) = state.board_view.tracks.get_mut("pane_1") {
        track.since = now - Duration::from_secs(124);
    }
    state.board_view.advance(now);
    let mut surface = crate::client::shell::tests::surface();
    let mut focused = "pane_1".to_owned();
    if let Some(index) = scene.zoom {
        focused = format!("sub_{index}");
        let mut snapshot = state.snapshot.as_deref().expect("snapshot").clone();
        snapshot.focused_pane_id = Some(focused.clone());
        snapshot.focused_tab_id = Some(format!("tab_sub_{index}"));
        state.board_view.zoomed = true;
        state.set_snapshot(Box::new(snapshot));
    }
    state.board_view.selected = scene.selected;
    let size = state.surface_size(cols, rows);
    let text = match scene.zoom {
        Some(index) => scene.agents[index].4.repeat(3),
        None => master_screen(usize::from(size.cols)),
    };
    let lines = screen::parse_ansi(&text)
        .iter()
        .flat_map(|line| wrap_line(line, usize::from(size.cols)))
        .map(|line| line.plain)
        .collect::<Vec<_>>();
    let mut screen = Buffer::empty(Rect::new(0, 0, size.cols, size.rows));
    let shown = lines.len().min(usize::from(size.rows));
    for (offset, line) in lines[lines.len() - shown..].iter().enumerate() {
        let y = size.rows - shown as u16 + offset as u16;
        screen.set_stringn(0, y, line, usize::from(size.cols), Style::default());
    }
    surface.frame = FrameData::from_ratatui_buffer_with_hyperlinks(&screen, None, &[]);
    surface.panes[0].pane_id = focused;
    let rect = crate::protocol::SurfaceRect {
        x: 0,
        y: 0,
        width: size.cols,
        height: size.rows,
    };
    surface.panes[0].rect = rect;
    surface.panes[0].inner_rect = rect;
    state.set_pane_surface(surface);
    if !scene.keys.is_empty() {
        state.handle_raw_events(crate::raw_input::parse_framed_input(scene.keys));
    }
    state.board_view.advance(now + Duration::from_millis(200));
    let frame = state.compose(cols, rows).expect("frame");
    frame.to_ratatui_buffer().expect("buffer")
}

fn svg(buffer: &Buffer, light: bool) -> String {
    const W: f32 = 9.03;
    const H: f32 = 18.0;
    let (bg, fg) = if light {
        ((239, 241, 245), (76, 79, 105))
    } else {
        ((24, 24, 37), (205, 214, 244))
    };
    let rgb = |color: Color, default: (u8, u8, u8)| match color {
        Color::Rgb(r, g, b) => (r, g, b),
        Color::Indexed(index) => theme::indexed(index),
        _ => default,
    };
    let css = |(r, g, b): (u8, u8, u8)| format!("#{r:02x}{g:02x}{b:02x}");
    let (cols, rows) = (buffer.area.width, buffer.area.height);
    let mut out = format!(
        "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"{:.0}\" height=\"{:.0}\" font-family=\"Menlo, monospace\" font-size=\"15\"><rect x=\"0\" y=\"0\" width=\"{:.0}\" height=\"{:.0}\" fill=\"{}\"/>",
        f32::from(cols) * W,
        f32::from(rows) * H,
        f32::from(cols) * W,
        f32::from(rows) * H,
        css(bg)
    );
    for y in 0..rows {
        for x in 0..cols {
            let cell = &buffer[(x, y)];
            let mut paint = (rgb(cell.fg, fg), rgb(cell.bg, bg));
            if cell.modifier.contains(Modifier::REVERSED) {
                paint = (paint.1, paint.0);
            }
            let (left, top) = (f32::from(x) * W, f32::from(y) * H);
            if paint.1 != bg {
                let _ = write!(
                    out,
                    "<rect x=\"{left:.2}\" y=\"{top:.1}\" width=\"{:.2}\" height=\"{H}\" fill=\"{}\" shape-rendering=\"crispEdges\"/>",
                    W + 0.4,
                    css(paint.1)
                );
            }
            let symbol = cell.symbol();
            if symbol.trim().is_empty() {
                continue;
            }
            let color = css(paint.0);
            // Terminals draw these edge to edge, fonts in SVG do not.
            let (mid_x, mid_y) = (left + W / 2.0, top + H / 2.0);
            let arms: Option<(u8, u8, u8, u8)> = match symbol {
                "─" => Some((1, 1, 0, 0)),
                "━" => Some((3, 3, 0, 0)),
                "╾" => Some((3, 1, 0, 0)),
                "│" => Some((0, 0, 1, 1)),
                "┃" => Some((0, 0, 3, 3)),
                "├" => Some((0, 1, 1, 1)),
                "┣" => Some((0, 3, 3, 3)),
                "┬" => Some((1, 1, 0, 1)),
                "┳" => Some((3, 3, 0, 3)),
                "┏" => Some((0, 3, 0, 3)),
                "┗" => Some((0, 3, 3, 0)),
                "╮" => Some((1, 0, 0, 1)),
                "╯" => Some((1, 0, 1, 0)),
                _ => None,
            };
            if let Some((l, r, u, d)) = arms {
                for (weight, x1, y1, x2, y2) in [
                    (l, left, mid_y, mid_x, mid_y),
                    (r, mid_x, mid_y, left + W, mid_y),
                    (u, mid_x, top, mid_x, mid_y),
                    (d, mid_x, mid_y, mid_x, top + H),
                ] {
                    if weight > 0 {
                        let _ = write!(
                            out,
                            "<line x1=\"{x1:.2}\" y1=\"{y1:.2}\" x2=\"{x2:.2}\" y2=\"{y2:.2}\" stroke=\"{color}\" stroke-width=\"{:.1}\"/>",
                            f32::from(weight) * 1.1
                        );
                    }
                }
                continue;
            }
            let escaped = symbol
                .replace('&', "&amp;")
                .replace('<', "&lt;")
                .replace('>', "&gt;");
            let weight = if cell.modifier.contains(Modifier::BOLD) {
                " font-weight=\"bold\""
            } else {
                ""
            };
            let _ = write!(
                out,
                "<text x=\"{left:.2}\" y=\"{:.1}\" fill=\"{color}\"{weight}>{escaped}</text>",
                top + 13.6
            );
        }
    }
    out.push_str("</svg>\n");
    out
}

#[test]
#[ignore = "writes frames to look at"]
fn board_shots() {
    let Some(dir) = std::env::var_os("ORCHESTRATOR_RT_UI_SHOTS") else {
        return;
    };
    let dir = std::path::PathBuf::from(dir);
    std::fs::create_dir_all(&dir).expect("shots directory");
    let wide = (200, 50);
    let scenes = vec![
        Scene::new("no-agents", wide, 0),
        Scene::new("one", wide, 1),
        Scene::new("eight", wide, 8),
        Scene::new("eight-100x30", (100, 30), 8),
        Scene::new("twenty", wide, 20),
        Scene::new("twenty-100x30", (100, 30), 20),
        Scene::new("80x24", (80, 24), 2),
        Scene::new("80x24-eight", (80, 24), 8),
        Scene::new("80x24-twenty", (80, 24), 20),
        Scene::new("forty-60x20", (60, 20), 40),
        Scene {
            selected: 2,
            ..Scene::new("blocked-question", (140, 40), 4)
        },
        Scene {
            selected: 1,
            ..Scene::new("selected", (140, 40), 4)
        },
        Scene::new("all-done", wide, 5).all_done(),
        Scene {
            zoom: Some(0),
            ..Scene::new("zoom", (140, 40), 8)
        },
        Scene {
            light: true,
            ..Scene::new("light", wide, 8)
        },
        Scene {
            level: ColorLevel::Ansi256,
            ..Scene::new("256-colors", (140, 40), 8)
        },
        Scene {
            level: ColorLevel::Ansi16,
            ..Scene::new("16-colors", (140, 40), 8)
        },
        Scene {
            level: ColorLevel::None,
            selected: 1,
            ..Scene::new("no-color", (140, 40), 8)
        },
        Scene {
            keys: b"\x02?",
            ..Scene::new("dialog-help", (140, 40), 4)
        },
        Scene {
            keys: b"\x02",
            ..Scene::new("prefix", (140, 40), 4)
        },
    ];
    // Captured panes, named after their files, at the sizes they came from.
    let mut scenes = scenes;
    if let Some(panes) = std::env::var_os("ORCHESTRATOR_RT_UI_SCREENS") {
        let mut files = std::fs::read_dir(panes)
            .expect("screens directory")
            .filter_map(|entry| Some(entry.ok()?.path()))
            .filter(|path| path.extension().is_some_and(|ext| ext == "ansi"))
            .collect::<Vec<_>>();
        files.sort();
        let agents = files
            .iter()
            .map(|path| {
                let name = path.file_stem().unwrap_or_default().to_string_lossy();
                let text = std::fs::read_to_string(path).expect("screen");
                (
                    &*String::leak(name.into_owned()),
                    "captured",
                    AgentStatus::Working,
                    743,
                    &*String::leak(text),
                )
            })
            .collect::<Vec<_>>();
        for (name, size) in [
            ("real-189x62", (189, 62)),
            ("real-212x62", (212, 62)),
            ("real-110x40", (110, 40)),
            ("real-80x40", (80, 40)),
        ] {
            let mut scene = Scene::new(name, size, 0);
            scene.agents = agents.clone();
            scenes.push(scene);
        }
        for (index, agent) in agents.iter().enumerate() {
            let mut scene = Scene::new(
                &*String::leak(format!("real-one-{}", agent.0)),
                (189, 62),
                0,
            );
            scene.agents = vec![agents[index]];
            scenes.push(scene);
        }
    }
    for scene in &scenes {
        let buffer = frame(scene);
        let text = (0..buffer.area.height)
            .map(|y| row_text(&buffer, y).trim_end().to_owned() + "\n")
            .collect::<String>();
        std::fs::write(dir.join(format!("{}.txt", scene.name)), text).expect("text");
        std::fs::write(
            dir.join(format!("{}.svg", scene.name)),
            svg(&buffer, scene.light),
        )
        .expect("svg");
    }
}
