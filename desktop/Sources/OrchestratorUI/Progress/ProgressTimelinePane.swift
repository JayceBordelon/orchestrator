import OrchestratorCore
import SwiftUI

/// The Progress pane of an agent's window: where the agent says it is (n of m, what it
/// does now, its assignments), its test runs as a strip of bars that goes from red to
/// green, and its steps, newest first, each with the files it changed and how its runs
/// went. Open and quiet: no axes, no grid, no legend.
struct ProgressTimelinePane: View {
    @ObservedObject var session: ProgressSession
    /// Brings a file of the directory into the editor.
    let jump: (String) -> Void
    @Environment(\.textScale) private var scale

    var body: some View {
        let timeline = session.timeline
        let steps = timeline.steps
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ProgressHead(progress: session.progress, latest: timeline.latest)
                if !timeline.assignments.isEmpty {
                    Assignments(list: timeline.assignments)
                }
                if !timeline.runs.isEmpty || session.tests.current != nil {
                    VStack(alignment: .leading, spacing: 8) {
                        RunStrip(runs: timeline.runs, running: session.tests.current != nil)
                        HStack(alignment: .firstTextBaseline) {
                            Text(timeline.story ?? "The first run goes on").font(Crew.font(12, scale)).foregroundStyle(Theme.muted)
                            Spacer(minLength: 8)
                            if let last = timeline.runs.last {
                                Text("\(last.passed) of \(last.total) passing").font(Crew.font(12, scale, .medium)).foregroundStyle(last.isGreen ? TestInk.ok : TestInk.bad)
                            }
                        }
                    }
                }
                if steps.isEmpty {
                    Text("The agent's steps show here as it reports them and changes files.")
                        .font(Crew.font(13, scale)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(steps.reversed().enumerated()), id: \.element.id) { index, step in
                            StepView(step: step, isNow: index == 0, isLast: index == steps.count - 1, jump: jump)
                        }
                    }
                    .eased(Stage.Motion.panel, value: steps.map(\.id))
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Stage.ground)
    }
}

/// What the agent does now, and how far along it says it is.
struct ProgressHead: View {
    let progress: AgentProgress?
    let latest: ProgressTimeline.Mark?
    @Environment(\.textScale) private var scale

    var body: some View {
        let done = progress?.done ?? latest?.done ?? 0
        let total = progress?.total ?? latest?.total ?? 0
        let now = progress?.now ?? latest?.now ?? ""
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(total > 0 ? "\(done) of \(total)" : "No report yet")
                    .font(Crew.font(22, scale, .semibold)).foregroundStyle(Theme.text).monospacedDigit()
                if total > 0, done >= total {
                    Text("finished").font(Crew.font(13, scale, .medium)).foregroundStyle(TestInk.ok)
                }
            }
            if total > 0 {
                ProgressBar(done: done, total: total, state: done >= total ? .done : .working)
            }
            if !now.isEmpty {
                Text(now).font(Crew.font(14, scale)).foregroundStyle(Theme.text.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The agent's assignments as a short list: done, the one now, the ones to come.
struct Assignments: View {
    let list: [AgentProgress.Assignment]
    @Environment(\.textScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(list.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Image(systemName: Self.symbol(item.state)).font(Crew.font(11, scale, .semibold)).foregroundStyle(Self.ink(item.state)).frame(width: 14)
                    Text(item.text).font(Crew.font(13, scale, item.state == .current ? .medium : .regular))
                        .foregroundStyle(item.state == .done ? Theme.muted : Theme.text).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    static func symbol(_ state: AgentProgress.Step) -> String {
        switch state {
        case .done: "checkmark"
        case .current: "arrow.right"
        case .blocked: "exclamationmark"
        case .open, .unknown: "circle"
        }
    }

    static func ink(_ state: AgentProgress.Step) -> Color {
        switch state {
        case .done: TestInk.ok
        case .current: Theme.accent
        case .blocked: TestInk.warm
        case .open, .unknown: TestInk.faint
        }
    }
}

/// Each run a thin bar: green for what passed, red on top for what failed, as tall as
/// the run was large. The newest is on the right, and one that goes on breathes there.
struct RunStrip: View {
    let runs: [ProgressTimeline.RunPoint]
    let running: Bool
    static let most = 60
    static let height: CGFloat = 56
    static let bar: CGFloat = 9

    var body: some View {
        let shown = Array(runs.suffix(Self.most))
        let tallest = max(shown.map(\.total).max() ?? 1, 1)
        HStack(alignment: .bottom, spacing: 4) {
            ForEach(shown) { run in
                RunBar(run: run, tallest: tallest)
                    .transition(.opacity.combined(with: .scale(scale: 0.6, anchor: .bottom)))
            }
            if running {
                RoundedRectangle(cornerRadius: Stage.Radius.tag).fill(Theme.accent.opacity(0.35))
                    .frame(width: RunStrip.bar, height: Self.height * 0.35)
                    .transition(.opacity)
            }
            Spacer(minLength: 0)
        }
        .frame(height: Self.height, alignment: .bottom)
        .eased(Stage.Motion.panel, value: shown.map(\.id))
        .eased(Stage.Motion.panel, value: running)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(runs.last.map { "Last run: \($0.passed) passed, \($0.failed) failed" } ?? "No runs yet")
    }
}

struct RunBar: View {
    let run: ProgressTimeline.RunPoint
    let tallest: Int

    var body: some View {
        let full = RunStrip.height * max(0.18, CGFloat(run.total) / CGFloat(tallest))
        let failed = run.total > 0 ? full * CGFloat(run.failed) / CGFloat(run.total) : (run.isGreen ? 0 : full)
        VStack(spacing: 1) {
            if failed > 0 { RoundedRectangle(cornerRadius: Stage.Radius.tag).fill(TestInk.bad).frame(height: max(failed - 1, 2)) }
            if full - failed > 0 { RoundedRectangle(cornerRadius: Stage.Radius.tag).fill(TestInk.ok).frame(height: full - failed) }
        }
        .frame(width: RunStrip.bar)
        .help(Self.words(run))
    }

    static func words(_ run: ProgressTimeline.RunPoint) -> String {
        let time = run.at.formatted(date: .omitted, time: .shortened)
        let result = run.failed == 0 ? "\(run.passed) passed" : "\(run.failed) failed, \(run.passed) passed"
        let after = run.trigger.isEmpty ? "" : " after " + run.trigger.map { ($0 as NSString).lastPathComponent }.prefix(3).joined(separator: ", ")
        return "\(time): \(result)\(after)"
    }
}

/// One step of the agent: a dot on a thin line, its title, when and how long, the files
/// it changed, and its runs as small dots.
struct StepView: View {
    let step: ProgressTimeline.Step
    let isNow: Bool
    let isLast: Bool
    let jump: (String) -> Void
    @Environment(\.textScale) private var scale

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                ZStack {
                    Circle().fill(Theme.accent.opacity(0.18)).frame(width: 18, height: 18).opacity(isNow ? 1 : 0)
                    Circle().fill(isNow ? Theme.accent : Theme.muted.opacity(0.45)).frame(width: isNow ? 9 : 7, height: isNow ? 9 : 7)
                }
                .frame(width: 18, height: 18)
                Rectangle().fill(Theme.line).frame(width: Crew.hair).frame(maxHeight: .infinity).opacity(isLast ? 0 : 1)
            }
            VStack(alignment: .leading, spacing: 7) {
                Text(step.title).font(Crew.font(14, scale, isNow ? .semibold : .medium)).foregroundStyle(isNow ? Theme.text : Theme.text.opacity(0.8))
                    .fixedSize(horizontal: false, vertical: true)
                Text(Self.meta(step)).font(Crew.font(12, scale)).foregroundStyle(Theme.muted)
                if !step.files.isEmpty {
                    WrapLayout(spacing: 6) {
                        ForEach(step.files.prefix(18), id: \.path) { touch in
                            FileChip(touch: touch) { jump(touch.path) }
                        }
                        if step.files.count > 18 {
                            Text("and \(step.files.count - 18) more").font(Crew.font(11, scale)).foregroundStyle(Theme.muted).padding(.vertical, 3)
                        }
                    }
                }
                if !step.runs.isEmpty {
                    HStack(spacing: 5) {
                        ForEach(step.runs.suffix(24)) { run in
                            Circle().fill(run.isGreen ? TestInk.ok : TestInk.bad).frame(width: 6, height: 6).help(RunBar.words(run))
                        }
                        Text(Self.runs(step.runs)).font(Crew.font(11, scale)).foregroundStyle(Theme.muted).padding(.leading, 3)
                    }
                }
            }
            .padding(.bottom, 20)
            Spacer(minLength: 0)
        }
    }

    static func meta(_ step: ProgressTimeline.Step) -> String {
        var parts: [String] = []
        if step.total > 0, step.id > 0 { parts.append("\(step.done) of \(step.total)") }
        parts.append(step.start.formatted(date: .omitted, time: .shortened))
        let end = step.end ?? Date()
        let minutes = Int(end.timeIntervalSince(step.start) / 60)
        parts.append(minutes < 1 ? (step.end == nil ? "just now" : "under a minute") : "\(minutes) min")
        return parts.joined(separator: " · ")
    }

    static func runs(_ runs: [ProgressTimeline.RunPoint]) -> String {
        guard let last = runs.last else { return "" }
        let count = runs.count == 1 ? "1 run" : "\(runs.count) runs"
        return last.isGreen ? "\(count), green at the end" : "\(count), red at the end"
    }
}

/// A changed file, by its name, tinted by what it is.
struct FileChip: View {
    let touch: ProgressTimeline.Touch
    let open: () -> Void
    @Environment(\.textScale) private var scale
    @State private var hover = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 5) {
                Circle().fill(TestInk.of(touch.kind)).frame(width: 5, height: 5)
                Text((touch.path as NSString).lastPathComponent).font(Crew.font(11, scale, mono: true)).foregroundStyle(Theme.text.opacity(0.85))
            }
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: Stage.Radius.tab).fill(hover ? Theme.button : TestInk.quiet.opacity(0.6)))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .eased(Stage.Motion.quick, value: hover)
        .help(touch.path)
    }
}
