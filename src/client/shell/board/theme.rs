//! Design tokens for the board, derived from the user's palette and the host
//! terminal's own colors. The board always sits on the terminal's background,
//! so every token is checked for contrast against it. `fit` is the fallback
//! for terminals with fewer colors, and for `NO_COLOR`.

use super::*;
use crate::terminal_theme::{RgbColor, TerminalTheme};
use ratatui::style::Color;

/// How many colors the host terminal shows.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub(crate) enum ColorLevel {
    None,
    Ansi16,
    Ansi256,
    #[default]
    True,
}

impl ColorLevel {
    pub(crate) fn from_env() -> Self {
        Self::detect(|name| std::env::var(name).ok())
    }

    pub(in crate::client::shell) fn detect(var: impl Fn(&str) -> Option<String>) -> Self {
        if var("NO_COLOR").is_some_and(|value| !value.is_empty()) {
            return Self::None;
        }
        let term = var("TERM").unwrap_or_default();
        let colorterm = var("COLORTERM").unwrap_or_default();
        let named = [
            "direct",
            "truecolor",
            "kitty",
            "ghostty",
            "alacritty",
            "wezterm",
            "foot",
        ];
        if matches!(colorterm.as_str(), "truecolor" | "24bit")
            || named.iter().any(|name| term.contains(name))
            || var("WT_SESSION").is_some()
        {
            Self::True
        } else if term == "dumb" {
            Self::None
        } else if term.contains("256color") || term.is_empty() {
            Self::Ansi256
        } else {
            Self::Ansi16
        }
    }
}

/// Every color the board draws with, named for what it means.
#[derive(Debug, Clone, Copy)]
pub(in crate::client::shell) struct Tokens {
    /// Names and answers.
    pub(super) ink: Color,
    /// What an agent is doing.
    pub(super) muted: Color,
    /// Numbers, clocks, hints.
    pub(super) faint: Color,
    /// The trunk and quiet wires.
    pub(super) line: Color,
    /// Where the keys go.
    pub(super) focus: Color,
    pub(super) on_focus: Color,
    /// An agent at work.
    pub(super) live: Color,
    pub(super) done: Color,
    /// Work that is past, in the trace.
    pub(super) past: Color,
    /// Waiting on the user. Nothing else on the board uses it.
    pub(super) alert: Color,
    /// The alert's off beat.
    pub(super) alert_rest: Color,
    pub(super) on_alert: Color,
    background: Option<RgbColor>,
}

fn rgb(color: Color) -> Option<RgbColor> {
    match color {
        Color::Rgb(r, g, b) => Some(RgbColor { r, g, b }),
        _ => None,
    }
}

fn mix(from: RgbColor, to: RgbColor, amount: f32) -> RgbColor {
    let blend =
        |a: u8, b: u8| (f32::from(a) + (f32::from(b) - f32::from(a)) * amount).round() as u8;
    RgbColor {
        r: blend(from.r, to.r),
        g: blend(from.g, to.g),
        b: blend(from.b, to.b),
    }
}

fn color(value: RgbColor) -> Color {
    Color::Rgb(value.r, value.g, value.b)
}

const BLACK: RgbColor = RgbColor { r: 0, g: 0, b: 0 };
const WHITE: RgbColor = RgbColor {
    r: 255,
    g: 255,
    b: 255,
};

fn best_on(fill: RgbColor) -> RgbColor {
    if BLACK.contrast_ratio(fill) >= WHITE.contrast_ratio(fill) {
        BLACK
    } else {
        WHITE
    }
}

impl Tokens {
    pub(in crate::client::shell) fn new(palette: &Palette, host: &TerminalTheme) -> Self {
        let background = host.background.or_else(|| rgb(palette.panel_bg));
        // Moves a color away from the background until it can be read.
        let legible = |wanted: Color, floor: f64| match (rgb(wanted), background) {
            (Some(start), Some(background)) => {
                let target = best_on(background);
                let mut value = start;
                let mut amount = 0.0;
                while value.contrast_ratio(background) < floor && amount < 1.0 {
                    amount += 0.1;
                    value = mix(start, target, amount);
                }
                color(value)
            }
            _ => wanted,
        };
        // A step toward the background, so hairlines stay behind the text.
        let toward_background = |wanted: Color, amount: f32| match (rgb(wanted), background) {
            (Some(value), Some(background)) => color(mix(value, background, amount)),
            _ => wanted,
        };
        let on = |fill: Color, named: Color| rgb(fill).map_or(named, |fill| color(best_on(fill)));
        let alert = legible(palette.red, 3.5);
        Self {
            ink: legible(palette.text, 7.0),
            muted: legible(palette.subtext0, 5.0),
            faint: legible(palette.overlay0, 3.4),
            line: legible(palette.surface1, 1.7),
            focus: legible(palette.accent, 3.5),
            on_focus: on(
                legible(palette.accent, 3.5),
                match palette.accent_foreground() {
                    Color::Reset | Color::DarkGray => Color::Black,
                    named => named,
                },
            ),
            live: legible(palette.yellow, 3.0),
            done: legible(palette.teal, 3.0),
            past: toward_background(legible(palette.yellow, 3.0), 0.45),
            alert,
            alert_rest: toward_background(alert, 0.42),
            on_alert: on(alert, Color::Black),
            background,
        }
    }

    /// Terminals with few colors get no tints, which they would turn into
    /// solid blocks that hide the text.
    pub(in crate::client::shell) fn for_level(mut self, level: ColorLevel) -> Self {
        if matches!(level, ColorLevel::None | ColorLevel::Ansi16) {
            self.background = None;
        }
        self
    }

    /// A tint of the background. None where the background is unknown, and
    /// the caller falls back to an attribute.
    pub(super) fn wash(&self, tint: Color, amount: f32) -> Option<Color> {
        Some(color(mix(self.background?, rgb(tint)?, amount)))
    }

    pub(super) fn status(&self, status: Option<crate::api::schema::AgentStatus>) -> Color {
        use crate::api::schema::AgentStatus;
        match status {
            Some(AgentStatus::Working) => self.live,
            Some(AgentStatus::Blocked) => self.alert,
            Some(AgentStatus::Done) => self.done,
            Some(AgentStatus::Idle | AgentStatus::Unknown) | None => self.faint,
        }
    }
}

const CUBE: [u8; 6] = [0, 95, 135, 175, 215, 255];

fn distance(a: RgbColor, b: RgbColor) -> i32 {
    let square = |a: u8, b: u8| (i32::from(a) - i32::from(b)).pow(2);
    square(a.r, b.r) * 2 + square(a.g, b.g) * 4 + square(a.b, b.b) * 3
}

fn indexed_rgb(index: u8) -> RgbColor {
    const BASE: [(u8, u8, u8); 16] = [
        (0, 0, 0),
        (205, 49, 49),
        (13, 188, 121),
        (229, 229, 16),
        (36, 114, 200),
        (188, 63, 188),
        (17, 168, 205),
        (200, 200, 200),
        (102, 102, 102),
        (241, 76, 76),
        (35, 209, 139),
        (245, 245, 67),
        (59, 142, 234),
        (214, 112, 214),
        (41, 184, 219),
        (255, 255, 255),
    ];
    let (r, g, b) = match index {
        0..=15 => BASE[usize::from(index)],
        16..=231 => {
            let at = index - 16;
            (
                CUBE[usize::from(at / 36)],
                CUBE[usize::from(at / 6 % 6)],
                CUBE[usize::from(at % 6)],
            )
        }
        232..=255 => {
            let gray = 8 + (index - 232) * 10;
            (gray, gray, gray)
        }
    };
    RgbColor { r, g, b }
}

#[cfg(test)]
pub(super) fn indexed(index: u8) -> (u8, u8, u8) {
    let RgbColor { r, g, b } = indexed_rgb(index);
    (r, g, b)
}

/// Pastels are closer to white than to their own hue, so the basic colors
/// go by hue, and only grays by brightness.
fn basic(value: RgbColor) -> Color {
    let (r, g, b) = (i32::from(value.r), i32::from(value.g), i32::from(value.b));
    let (max, min) = (r.max(g).max(b), r.min(g).min(b));
    let spread = max - min;
    if spread < 48 {
        return Color::Indexed(match (max + min) / 2 {
            0..48 => 0,
            48..150 => 8,
            150..215 => 7,
            _ => 15,
        });
    }
    let sector = if max == r {
        (g - b) * 60 / spread
    } else if max == g {
        120 + (b - r) * 60 / spread
    } else {
        240 + (r - g) * 60 / spread
    };
    let hue = match sector.rem_euclid(360) {
        25..75 => 3,
        75..150 => 2,
        150..200 => 6,
        200..255 => 4,
        255..330 => 5,
        _ => 1,
    };
    let bright = (r * 299 + g * 587 + b * 114) / 1000 > 110;
    Color::Indexed(hue + if bright { 8 } else { 0 })
}

fn nearest(value: RgbColor, candidates: std::ops::RangeInclusive<u8>) -> Color {
    candidates
        .min_by_key(|index| distance(value, indexed_rgb(*index)))
        .map_or(Color::Reset, Color::Indexed)
}

/// Redraws `area` with what the terminal can show. Without color, anything
/// that had a fill is reversed, so selections and alarms survive.
pub(in crate::client::shell) fn fit(buffer: &mut Buffer, area: Rect, level: ColorLevel) {
    if level == ColorLevel::True {
        return;
    }
    let convert = |wanted: Color| match (wanted, level) {
        (Color::Rgb(r, g, b), ColorLevel::Ansi256) => nearest(RgbColor { r, g, b }, 16..=255),
        (Color::Rgb(r, g, b), _) => basic(RgbColor { r, g, b }),
        (Color::Indexed(index @ 16..), ColorLevel::Ansi16) => basic(indexed_rgb(index)),
        (other, _) => other,
    };
    let area = area.intersection(buffer.area);
    for y in area.y..area.bottom() {
        for x in area.x..area.right() {
            let cell = &mut buffer[(x, y)];
            if level == ColorLevel::None {
                if cell.bg != Color::Reset {
                    cell.modifier.toggle(Modifier::REVERSED);
                }
                cell.fg = Color::Reset;
                cell.bg = Color::Reset;
            } else {
                cell.fg = convert(cell.fg);
                cell.bg = convert(cell.bg);
            }
        }
    }
}
