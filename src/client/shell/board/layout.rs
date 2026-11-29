//! Where everything on the board goes. Master's box depends only on the
//! window and how many agents there are, never on what they say, so nothing
//! an agent does resizes master's terminal.

use super::*;

/// The rail sits beside master at this width, below it otherwise.
pub(super) const SIDE_BY_SIDE_WIDTH: u16 = 90;
/// A stacked rail opens another column for every this many cells.
const STACKED_COLUMN: u16 = 38;
/// The narrowest column an agent can still be told apart in.
const MIN_COLUMN: u16 = 4;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(in crate::client::shell) struct BoardLayout {
    pub(super) header: Rect,
    /// Master's terminal with one column of air on each side.
    pub(super) master: Rect,
    /// Everything right of and including the trunk, or below and including
    /// the beam when stacked. Empty while master is alone.
    pub(super) rail: Rect,
    /// The trunk runs across instead of down, and the rail is under it.
    pub(super) stacked: bool,
}

impl BoardLayout {
    /// The row or column that separates master from the agents.
    pub(super) fn beam(&self) -> Rect {
        match (self.rail.is_empty(), self.stacked) {
            (true, _) => Rect::default(),
            (_, true) if self.rail.height < 2 => Rect::default(),
            (_, true) => Rect::new(self.rail.x, self.rail.y, self.rail.width, 1),
            (_, false) => Rect::new(self.rail.x, self.rail.y, 1, self.rail.height),
        }
    }

    /// Where cards go: the trunk column is their first one.
    pub(super) fn cards(&self) -> Rect {
        let rail = self.rail;
        if self.stacked {
            let beam = self.beam().height;
            Rect::new(rail.x, rail.y + beam, rail.width, rail.height - beam)
        } else {
            rail
        }
    }
}

pub(in crate::client::shell) fn board_layout(area: Rect, subagents: usize) -> BoardLayout {
    let header = Rect::new(area.x, area.y, area.width, u16::from(area.height > 0));
    let body = Rect::new(
        area.x,
        area.y + header.height,
        area.width,
        area.height.saturating_sub(1),
    );
    let stacked = body.width < SIDE_BY_SIDE_WIDTH;
    if subagents == 0 || body.height < 2 {
        return BoardLayout {
            header,
            master: body,
            rail: Rect::default(),
            stacked,
        };
    }
    let (master, rail) = if stacked {
        let columns = stacked_columns(body.width, subagents);
        let rows = subagents.div_ceil(columns).min(u16::MAX as usize - 1) as u16 + 1;
        // Master keeps two fifths, unless the agents only fit in more.
        let dense = subagents
            .div_ceil(usize::from((body.width / MIN_COLUMN).max(1)))
            .min(u16::MAX as usize - 1) as u16
            + 1;
        let height = (body.height * 2 / 5)
            .max(rows)
            .min(body.height * 3 / 5)
            .max(dense)
            .clamp(1, body.height - 1);
        (
            Rect::new(body.x, body.y, body.width, body.height - height),
            Rect::new(body.x, body.bottom() - height, body.width, height),
        )
    } else {
        let width = (body.width * 3 / 10).clamp(34, 60);
        (
            Rect::new(body.x, body.y, body.width - width, body.height),
            Rect::new(body.right() - width, body.y, width, body.height),
        )
    };
    BoardLayout {
        header,
        master,
        rail,
        stacked,
    }
}

/// How wide a card will be, before anything is placed.
pub(super) fn column_width(area: Rect, stacked: bool, agents: usize) -> u16 {
    area.width / columns(area, stacked, agents).max(1) as u16
}

/// As many columns as it takes for every agent to have a row.
fn columns(area: Rect, stacked: bool, agents: usize) -> usize {
    let wanted = if stacked {
        stacked_columns(area.width, agents)
    } else {
        1
    };
    wanted
        .max(agents.div_ceil(usize::from(area.height).max(1)))
        .min(usize::from((area.width / MIN_COLUMN).max(1)))
}

fn stacked_columns(width: u16, agents: usize) -> usize {
    (usize::from(width / STACKED_COLUMN)).clamp(1, agents.max(1))
}

/// Master's terminal inside its box.
pub(super) fn master_content(master: Rect) -> Rect {
    if master.width < 3 || master.height == 0 {
        return Rect::default();
    }
    Rect::new(master.x + 1, master.y, master.width - 2, master.height)
}

/// What a card would like to show.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub(super) struct Wants {
    /// Rows under the title: its question, or its activity.
    pub(super) detail: u16,
    /// Rows of its screen, for whatever room is left.
    pub(super) tail: u16,
    /// It waits on the user, so its question comes before anyone's details.
    pub(super) asking: bool,
    pub(super) selected: bool,
    /// Work in progress gets spare rows before settled agents do.
    pub(super) busy: bool,
}

/// Where each card goes, and how the rail's spare rows are spent.
#[derive(Debug, Default, PartialEq, Eq)]
pub(super) struct RailPlan {
    /// The trunk's x for each column, and how wide the column is.
    pub(super) columns: Vec<(u16, u16)>,
    /// Card index, its area, and how many of its rows are screen tail.
    pub(super) cards: Vec<(usize, Rect, u16)>,
    /// Rows at the bottom for news.
    pub(super) feed: Rect,
    /// Agents that fit nowhere, and the cell that says so.
    pub(super) hidden: usize,
    pub(super) overflow: Rect,
}

/// Every agent gets a row before anything else does. With more agents than
/// rows the rail opens more columns, and only when no column is wide enough
/// does the list become a window that follows the selection.
pub(super) fn plan_rail(area: Rect, stacked: bool, wants: &[Wants], news: usize) -> RailPlan {
    let mut plan = RailPlan::default();
    if area.is_empty() || wants.is_empty() {
        return plan;
    }
    let rows = usize::from(area.height);
    let columns = columns(area, stacked, wants.len());
    let capacity = columns * rows;
    let selected = wants.iter().position(|want| want.selected);
    let (start, shown) = if wants.len() > capacity {
        // The last cell says how many are out of view.
        let shown = capacity - 1;
        let start = selected
            .map_or(0, |selected| (selected + 1).saturating_sub(shown))
            .min(wants.len() - shown);
        plan.hidden = wants.len() - shown;
        (start, shown)
    } else {
        (0, wants.len())
    };
    let width = area.width / columns as u16;
    plan.columns = (0..columns as u16)
        .map(|column| {
            let extra = if column + 1 == columns as u16 {
                area.width - width * columns as u16
            } else {
                0
            };
            (area.x + column * width, width + extra)
        })
        .collect();
    // Split evenly, the fuller columns first.
    let cells = shown + usize::from(plan.hidden > 0);
    let mut next = start;
    for (at, (x, width)) in plan.columns.iter().enumerate() {
        let share = cells / columns + usize::from(at < cells % columns);
        let count = share.min(start + shown - next);
        if plan.hidden > 0 && count < share {
            plan.overflow = Rect::new(*x, area.y + count as u16, *width, 1);
        }
        // News only goes under a single column, where there is one bottom.
        let feed = if columns == 1 && !stacked { news } else { 0 };
        let (heights, gaps, tails, feed) = spend_rows(
            &wants[next..next + count],
            area.height,
            feed,
            plan.hidden > 0,
        );
        let mut y = area.y;
        for (offset, height) in heights.iter().enumerate() {
            plan.cards.push((
                next + offset,
                Rect::new(*x, y, *width, *height),
                tails[offset],
            ));
            y += height + u16::from(gaps);
        }
        if feed > 0 {
            plan.feed = Rect::new(*x, area.bottom() - feed, *width, feed);
        }
        next += count;
    }
    plan
}

/// Rows for each card, whether a blank row separates them, the tail rows in
/// each, and the rows left for news. Titles first, then one row of news, the
/// selected card, the others' details, air, and live screens last.
fn spend_rows(
    wants: &[Wants],
    height: u16,
    news: usize,
    crowded: bool,
) -> (Vec<u16>, bool, Vec<u16>, u16) {
    let mut rows = vec![1u16; wants.len()];
    let mut tails = vec![0u16; wants.len()];
    let mut spare = height.saturating_sub(wants.len() as u16);
    if crowded || wants.is_empty() {
        return (rows, false, tails, 0);
    }
    let mut feed = u16::from(spare > 0 && news > 0);
    spare -= feed;
    for (index, want) in wants.iter().enumerate() {
        if want.selected {
            let detail = want.detail.min(spare);
            rows[index] += detail;
            spare -= detail;
        }
    }
    // A question that does not fit whole still gets a row to be read in.
    for (index, want) in wants.iter().enumerate() {
        if want.asking && !want.selected {
            let detail = if want.detail <= spare {
                want.detail
            } else {
                spare.min(1)
            };
            rows[index] += detail;
            spare -= detail;
        }
    }
    for (index, want) in wants.iter().enumerate() {
        if !want.asking && !want.selected {
            let detail = want.detail.min(spare);
            rows[index] += detail;
            spare -= detail;
        }
    }
    // With news there is a gap above it too.
    let air = wants.len() as u16 - u16::from(feed == 0);
    let gaps = spare >= air && wants.len() < usize::from(u16::MAX);
    if gaps {
        spare -= air;
    }
    let more = (news.saturating_sub(usize::from(feed)).min(3) as u16).min(spare);
    feed += more;
    spare -= more;
    type Pass = fn(&Wants) -> bool;
    let passes: [(Pass, u16); 4] = [
        (|want| want.selected, 14),
        (|want| want.busy, 6),
        (|_| true, 6),
        (|_| true, u16::MAX),
    ];
    for (pass, cap) in passes {
        loop {
            let mut spent = false;
            for (index, want) in wants.iter().enumerate() {
                let limit = want.tail.min(cap);
                if spare > 0 && pass(want) && tails[index] < limit {
                    tails[index] += 1;
                    rows[index] += 1;
                    spare -= 1;
                    spent = true;
                }
            }
            if !spent {
                break;
            }
        }
    }
    let more = (news.saturating_sub(usize::from(feed)).min(9) as u16).min(spare);
    (rows, gaps, tails, feed + more)
}
