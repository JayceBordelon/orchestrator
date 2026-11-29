//! What the board knows about each agent as it happens. Status changes are
//! pushed with every snapshot. Screens are not, so they are read, soon after
//! anything pushed says there is news and otherwise at a pace that follows
//! how busy the agent is. Everything that moves is drawn on one slow grid,
//! and only when what it shows has changed.

use super::screen::{activity_line, detect_question, preview_lines, Question, StyledLine};
use super::*;
use crate::api::schema::AgentStatus;
use std::collections::hash_map::DefaultHasher;
use std::hash::{Hash, Hasher};
use std::time::{Duration, Instant};

/// Motion runs on this grid, and reads only repaint on it.
pub(super) const FRAME: Duration = Duration::from_millis(200);
/// A wire flows this long after its agent last produced output.
const FLOW_WINDOW: Duration = Duration::from_millis(1600);
/// How long a status change lights up its row.
const FLASH_WINDOW: Duration = Duration::from_millis(1000);
/// One cell of the trace.
const BUCKET: Duration = Duration::from_secs(5);
pub(super) const TRACE_CELLS: usize = 12;
/// News kept for the feed.
const FEED_LIMIT: usize = 40;
/// The soonest a pane is read again, however much is pushed about it.
const MIN_READ_GAP: Duration = Duration::from_millis(250);

/// Output rate per bucket, newest last, with the state it happened in.
#[derive(Debug, Default, Clone)]
pub(super) struct Trace {
    cells: [(u16, Option<AgentStatus>); TRACE_CELLS],
    bucket: u64,
}

impl Trace {
    fn advance(&mut self, bucket: u64, status: Option<AgentStatus>) {
        let steps = bucket.saturating_sub(self.bucket).min(TRACE_CELLS as u64) as usize;
        self.cells.rotate_left(steps);
        for cell in &mut self.cells[TRACE_CELLS - steps..] {
            *cell = (0, status);
        }
        self.bucket = self.bucket.max(bucket);
    }

    fn add(&mut self, lines: u16, status: Option<AgentStatus>) {
        let newest = &mut self.cells[TRACE_CELLS - 1];
        newest.0 = newest.0.saturating_add(lines);
        newest.1 = status;
    }

    /// The newest `count` cells as a glyph and the state behind it.
    pub(super) fn glyphs(
        &self,
        count: usize,
    ) -> impl Iterator<Item = (&'static str, Option<AgentStatus>)> + '_ {
        self.cells[TRACE_CELLS - count.min(TRACE_CELLS)..]
            .iter()
            .map(|(lines, status)| {
                const LEVELS: [&str; 7] = ["▁", "▂", "▃", "▄", "▅", "▆", "▇"];
                let glyph = match (lines, status) {
                    (0, Some(AgentStatus::Blocked)) => "╍",
                    (0, Some(AgentStatus::Working)) => "·",
                    (0, _) => " ",
                    // Each step is twice the output of the one before.
                    (lines, _) => LEVELS[(lines.ilog2() as usize).min(LEVELS.len() - 1)],
                };
                (glyph, *status)
            })
    }
}

/// One pane as the board sees it.
#[derive(Debug)]
pub(super) struct Track {
    pub(super) name: String,
    pub(super) status: Option<AgentStatus>,
    pub(super) since: Instant,
    /// When its status last changed, which lights up its row for a moment.
    changed: Option<Instant>,
    /// When it last finished something, until it starts again. The client
    /// reports a seen completion as idle, which this still tells apart.
    pub(super) finished: Option<Instant>,
    text: Option<String>,
    pub(super) lines: Vec<StyledLine>,
    pub(super) activity: Option<String>,
    pub(super) question: Option<Question>,
    pub(super) trace: Trace,
    last_output: Option<Instant>,
    read_at: Option<Instant>,
    next_read: Instant,
    interval: Duration,
    /// What was last pushed about it, so real news prompts a read.
    pushed: u64,
}

impl Track {
    fn new(now: Instant) -> Self {
        Self {
            name: String::new(),
            status: None,
            since: now,
            changed: None,
            finished: None,
            text: None,
            lines: Vec::new(),
            activity: None,
            question: None,
            trace: Trace::default(),
            last_output: None,
            read_at: None,
            next_read: now,
            interval: MIN_READ_GAP,
            pushed: 0,
        }
    }

    pub(super) fn has_screen(&self) -> bool {
        self.text.is_some()
    }

    /// Asks for a read as soon as the gap allows.
    fn poke(&mut self, now: Instant) {
        let soonest = self.read_at.map_or(now, |at| (at + MIN_READ_GAP).max(now));
        self.next_read = self.next_read.min(soonest);
        self.interval = MIN_READ_GAP;
    }

    /// Reads speed up while the screen changes and back off while it does not.
    fn pace(&mut self, changed: bool) {
        let (busy, quiet) = match self.status {
            Some(AgentStatus::Working) => (400, 1200),
            Some(AgentStatus::Blocked) => (400, 2400),
            None => (600, 2400),
            Some(_) => (800, 6000),
        };
        self.interval = if changed {
            Duration::from_millis(busy)
        } else {
            (self.interval * 8 / 5).clamp(MIN_READ_GAP, Duration::from_millis(quiet))
        };
    }

    fn refresh(&mut self) {
        let plain = self
            .lines
            .iter()
            .map(|line| line.plain.as_str())
            .collect::<Vec<_>>();
        self.activity = activity_line(&plain, self.status);
        self.question = (self.status == Some(AgentStatus::Blocked))
            .then(|| detect_question(&plain))
            .flatten();
    }

    /// Takes in a screen. True when a card may now look different.
    fn receive(&mut self, text: String, now: Instant) -> bool {
        self.read_at = Some(now);
        if self.text.as_ref() == Some(&text) {
            self.pace(false);
            return false;
        }
        let first = self.text.is_none();
        let shown = |track: &Self| {
            let mut hasher = DefaultHasher::new();
            track.activity.hash(&mut hasher);
            track.question.hash(&mut hasher);
            for line in track.tail(TAIL_LIMIT) {
                line.plain.hash(&mut hasher);
            }
            hasher.finish()
        };
        let before = shown(self);
        let lines = preview_lines(&text);
        let known = self
            .lines
            .iter()
            .map(|line| line.plain.trim_end())
            .collect::<HashSet<_>>();
        let fresh = lines
            .iter()
            .filter(|line| !known.contains(line.plain.trim_end()))
            .count()
            .min(u16::MAX as usize) as u16;
        drop(known);
        self.lines = lines;
        self.text = Some(text);
        self.refresh();
        if !first && fresh > 0 {
            self.trace.add(fresh, self.status);
            self.last_output = Some(now);
        }
        self.pace(true);
        first || shown(self) != before
    }

    /// The last `count` lines worth showing: no blanks, and no live status
    /// line, which the activity already says.
    pub(super) fn tail(&self, count: usize) -> Vec<&StyledLine> {
        let mut tail = self
            .lines
            .iter()
            .rev()
            .filter(|line| !line.is_noise() && (self.echoes() || !self.says_activity(&line.plain)))
            .take(count)
            .collect::<Vec<_>>();
        tail.reverse();
        tail
    }

    fn says_activity(&self, line: &str) -> bool {
        self.activity
            .as_deref()
            .is_some_and(|activity| !activity.is_empty() && line.trim_end().ends_with(activity))
    }

    /// Its activity is only the last line it printed, which belongs at the end
    /// of its tail rather than above it.
    pub(super) fn echoes(&self) -> bool {
        !self.is_done()
            && self
                .lines
                .iter()
                .rev()
                .find(|line| !line.is_noise())
                .is_some_and(|line| self.activity.as_deref() == Some(line.plain.trim()))
    }

    /// Settled with something to show for it.
    pub(super) fn is_done(&self) -> bool {
        self.status == Some(AgentStatus::Done)
            || (self.status == Some(AgentStatus::Idle) && self.finished.is_some())
    }

    /// The step of a wire with output running along it, 0 to 2.
    pub(super) fn flow(&self, view: &ClientBoardView) -> Option<usize> {
        let now = view.now?;
        let flowing = self.status == Some(AgentStatus::Working)
            && self
                .last_output
                .is_some_and(|at| now.saturating_duration_since(at) < FLOW_WINDOW);
        flowing.then_some((view.frame % 3) as usize)
    }

    /// How bright a fresh status change still is, 4 down to 1.
    pub(super) fn flash(&self, view: &ClientBoardView) -> Option<u8> {
        let age = view.now?.saturating_duration_since(self.changed?);
        (age < FLASH_WINDOW).then(|| 4 - (age.as_millis() * 4 / FLASH_WINDOW.as_millis()) as u8)
    }

    /// A clock for work and waiting, a coarse age for everything settled.
    pub(super) fn clock(&self, view: &ClientBoardView) -> String {
        match self.status {
            Some(AgentStatus::Working | AgentStatus::Blocked) => clock(view.seconds(self.since)),
            _ if self.is_done() => age(view.seconds(self.finished.unwrap_or(self.since))),
            _ => String::new(),
        }
    }
}

/// Lines of its screen a card can ever show.
pub(super) const TAIL_LIMIT: usize = 32;

/// `0:07`, `12:04`, `2:01:09`.
pub(super) fn clock(seconds: u64) -> String {
    match seconds {
        0..3600 => format!("{}:{:02}", seconds / 60, seconds % 60),
        _ => format!(
            "{}:{:02}:{:02}",
            seconds / 3600,
            seconds % 3600 / 60,
            seconds % 60
        ),
    }
}

/// `now`, `4m`, `2h`, `3d`.
pub(super) fn age(seconds: u64) -> String {
    match seconds {
        0..60 => "now".into(),
        60..3600 => format!("{}m", seconds / 60),
        3600..86400 => format!("{}h", seconds / 3600),
        _ => format!("{}d", seconds / 86400),
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum News {
    NeedsYou,
    Finished,
    Started,
    Closed,
}

#[derive(Debug, Clone)]
pub(super) struct BoardEvent {
    pub(super) name: String,
    pub(super) news: News,
    pub(super) at: Instant,
}

/// First sight is not news, only real transitions are. The client reports a
/// seen completion as idle, so working to idle is a finish too.
fn news(previous: Option<AgentStatus>, status: Option<AgentStatus>) -> Option<News> {
    match (previous?, status?) {
        (from, to) if from == to => None,
        (_, AgentStatus::Blocked) => Some(News::NeedsYou),
        (AgentStatus::Done, AgentStatus::Idle) => None,
        (_, AgentStatus::Done) | (AgentStatus::Working, AgentStatus::Idle) => Some(News::Finished),
        (AgentStatus::Idle | AgentStatus::Done | AgentStatus::Unknown, AgentStatus::Working) => {
            Some(News::Started)
        }
        _ => None,
    }
}

impl ClientBoardView {
    pub(super) fn track(&self, pane_id: &str) -> Option<&Track> {
        self.tracks.get(pane_id)
    }

    fn epoch(&mut self, now: Instant) -> Instant {
        *self.epoch.get_or_insert(now)
    }

    /// Whole seconds since `at`, counted so every clock ticks at once.
    pub(super) fn seconds(&self, at: Instant) -> u64 {
        let Some((now, epoch)) = self.now.zip(self.epoch) else {
            return 0;
        };
        let whole = |at: Instant| at.saturating_duration_since(epoch).as_secs();
        let before = epoch.saturating_duration_since(at).as_secs();
        before + whole(now).saturating_sub(whole(at))
    }

    /// The alarm beats once a second, with the clocks.
    pub(super) fn beat(&self) -> bool {
        self.now
            .zip(self.epoch)
            .is_some_and(|(now, epoch)| now.saturating_duration_since(epoch).as_secs() % 2 == 1)
    }

    fn push_news(&mut self, name: String, news: News, at: Instant) {
        if self.events.len() >= FEED_LIMIT {
            self.events.remove(0);
        }
        self.events.push(BoardEvent { name, news, at });
    }

    /// Takes in a pushed snapshot: states, clocks, news, and which screens
    /// are worth reading now.
    pub(super) fn observe(&mut self, snapshot: &ClientShellSnapshot, now: Instant) {
        self.epoch(now);
        self.now = Some(self.now.map_or(now, |at| at.max(now)));
        let gone = self
            .tracks
            .keys()
            .filter(|id| !snapshot.panes.iter().any(|pane| pane.pane_id == **id))
            .cloned()
            .collect::<Vec<_>>();
        for pane_id in gone {
            if let Some(track) = self.tracks.remove(&pane_id) {
                if track.status.is_some() {
                    self.push_news(track.name, News::Closed, now);
                }
            }
        }
        for pane in &snapshot.panes {
            let pane_id = pane.pane_id.as_str();
            let agent = snapshot
                .agents
                .iter()
                .find(|agent| agent.pane_id == pane_id);
            let status = agent.map(|agent| agent.agent_status);
            let mut hasher = DefaultHasher::new();
            if let Some(agent) = agent {
                agent.state_change_seq.hash(&mut hasher);
                agent.title.hash(&mut hasher);
                agent.terminal_title.hash(&mut hasher);
                agent.tokens.hash(&mut hasher);
            }
            let pushed = hasher.finish();
            let name = display_name(snapshot, pane_id);
            let track = self
                .tracks
                .entry(pane_id.to_owned())
                .or_insert_with(|| Track::new(now));
            track.name = name;
            let previous = track.status;
            if previous != status {
                track.status = status;
                track.since = now;
                track.finished = match status {
                    Some(AgentStatus::Done) => track.finished.or(Some(now)),
                    Some(AgentStatus::Idle) if previous == Some(AgentStatus::Working) => Some(now),
                    Some(AgentStatus::Idle) => track.finished,
                    _ => None,
                };
                track.refresh();
                if previous.is_some() {
                    track.changed = Some(now);
                }
            }
            if previous != status || track.pushed != pushed {
                track.pushed = pushed;
                track.poke(now);
            }
            if let Some(news) = news(previous, status) {
                let name = track.name.clone();
                self.push_news(name, news, now);
            }
        }
    }

    /// Takes in a screen that was read. The next frame shows it.
    pub(super) fn receive(&mut self, pane_id: &str, text: String, now: Instant) {
        if let Some(track) = self.tracks.get_mut(pane_id) {
            let changed = track.receive(text, now);
            track.next_read = now + track.interval;
            self.dirty |= changed;
        }
    }

    /// Panes to read now. Master's own screen streams, so it is only read
    /// while that stream is not there.
    pub(super) fn due_reads(&mut self, now: Instant, skip_master: bool) -> Vec<String> {
        let selected = self
            .pane_ids
            .get(self.selected)
            .filter(|_| self.selected > 0);
        let mut due = Vec::new();
        // One wakeup of the server answers a batch for little more than one
        // read, so a read that is due takes along those that nearly are.
        let mut batch = Vec::new();
        for (index, pane_id) in self.pane_ids.iter().enumerate() {
            let Some(track) = self.tracks.get(pane_id) else {
                continue;
            };
            if index == 0 && skip_master {
                continue;
            }
            let wait = if Some(pane_id) == selected {
                track.interval.min(Duration::from_millis(400))
            } else {
                track.interval
            };
            let at = match track.read_at {
                Some(read_at) => track.next_read.min(read_at + wait),
                None => track.next_read,
            };
            if at <= now {
                due.push(pane_id.clone());
            } else if at <= now + wait / 2 {
                batch.push(pane_id.clone());
            }
        }
        if !due.is_empty() {
            due.append(&mut batch);
        }
        for pane_id in &due {
            if let Some(track) = self.tracks.get_mut(pane_id) {
                // Until the answer comes back, which sets the real pace.
                track.next_read = now + track.interval.max(Duration::from_secs(1));
                track.read_at = Some(now);
            }
        }
        due
    }

    /// Reads a screen again soon, such as after answering its question.
    pub(super) fn poke(&mut self, pane_id: &str, now: Instant) {
        if let Some(track) = self.tracks.get_mut(pane_id) {
            track.poke(now);
        }
    }

    /// Moves time on. True when something on screen looks different now.
    pub(super) fn advance(&mut self, now: Instant) -> bool {
        let epoch = self.epoch(now);
        self.now = Some(now);
        let elapsed = now.saturating_duration_since(epoch);
        let frame = (elapsed.as_millis() / FRAME.as_millis()) as u64;
        if self.frame == frame && self.painted.is_some() {
            return false;
        }
        self.frame = frame;
        let bucket = elapsed.as_secs() / BUCKET.as_secs();
        for track in self.tracks.values_mut() {
            track.trace.advance(bucket, track.status);
        }
        let key = self.motion_key();
        let changed = std::mem::take(&mut self.dirty) || self.painted != Some(key);
        self.painted = Some(key);
        changed
    }

    /// Everything time alone can change on screen.
    fn motion_key(&self) -> u64 {
        let mut hasher = DefaultHasher::new();
        let mut alarm = false;
        for (index, pane_id) in self.pane_ids.iter().enumerate() {
            let Some(track) = self.tracks.get(pane_id) else {
                continue;
            };
            alarm |= track.status == Some(AgentStatus::Blocked);
            track.clock(self).hash(&mut hasher);
            if index > 0 {
                track.flow(self).hash(&mut hasher);
                track.flash(self).hash(&mut hasher);
                for (glyph, status) in track.trace.glyphs(TRACE_CELLS) {
                    glyph.hash(&mut hasher);
                    (glyph != " ").then(|| urgency(status)).hash(&mut hasher);
                }
            }
        }
        (alarm && self.beat()).hash(&mut hasher);
        for event in &self.events {
            age(self.seconds(event.at)).hash(&mut hasher);
        }
        hasher.finish()
    }

    #[cfg(test)]
    pub(super) fn set_screen(&mut self, pane_id: &str, text: &str, now: Instant) {
        self.tracks
            .entry(pane_id.to_owned())
            .or_insert_with(|| Track::new(now))
            .receive(text.to_owned(), now);
    }
}
