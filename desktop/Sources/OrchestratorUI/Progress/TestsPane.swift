import OrchestratorCore
import SwiftUI

/// The inks of the tests, all from the theme.
enum TestInk {
    static let ok = Color(nsColor: Theme.okNS)
    static let bad = Color(nsColor: Theme.badNS)
    static let gold = Color(nsColor: Theme.goldNS)
    static let warm = Color(nsColor: Theme.warmNS)
    static let quiet = Theme.text.opacity(0.09)
    static let faint = Theme.muted.opacity(0.7)

    static func of(_ state: TestCase.State) -> Color {
        switch state {
        case .passed: ok
        case .failed: bad
        case .running: Theme.accent
        case .skipped: faint
        }
    }

    static func of(_ kind: ChangeKind) -> Color {
        switch kind {
        case .backend: Theme.accent
        case .frontend: warm
        case .test: ok
        case .shared: gold
        case .config, .docs, .other: faint
        }
    }

    static func status(_ code: Int?) -> Color {
        guard let code else { return Theme.muted }
        return code < 400 ? ok : bad
    }
}

/// The Tests pane of an agent's window: the run of the last change as it goes, each test
/// running, passed or failed, grouped by file, and for a failure what was expected and
/// what came, where, and for an API test the request and the answer.
struct TestsPane: View {
    @ObservedObject var session: ProgressSession
    /// Brings a file and line into the editor.
    let jump: (SourcePlace) -> Void
    @Environment(\.textScale) private var scale
    /// Tests a person opened, and failures a person closed.
    @State private var opened: Set<String> = []
    @State private var closed: Set<String> = []

    var body: some View {
        let tests = session.tests
        VStack(alignment: .leading, spacing: 0) {
            if let run = tests.shown {
                TestsHead(run: run, due: tests.due, runAll: session.runAll)
                    .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 12)
                Rectangle().fill(Theme.line).frame(height: Crew.hair)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(run.problems.enumerated()), id: \.offset) { _, problem in
                            ProblemView(problem: problem, jump: jump).padding(.horizontal, 18).padding(.top, 14)
                        }
                        ForEach(Self.failingFirst(run.files), id: \.file) { group in
                            FileGroup(file: group.file, tests: group.tests, opened: $opened, closed: $closed, jump: jump)
                        }
                        ForEach(Array(run.steps.enumerated()), id: \.offset) { _, step in
                            if let note = step.note, step.state == .broken {
                                StepNote(step: step, note: note).padding(.horizontal, 18).padding(.top, 14)
                            }
                        }
                        if run.outcome == .empty, let note = run.note {
                            Text(note).font(Crew.font(13, scale)).foregroundStyle(Theme.muted).padding(18)
                        }
                    }
                    .padding(.bottom, 18)
                    .eased(Stage.Motion.panel, value: run.tests.map(\.state))
                }
            } else {
                TestsWaiting(runners: tests.runners, due: tests.due, runAll: session.runAll)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Stage.ground)
    }
}

extension TestsPane {
    /// Files with a failure come first, each group keeps its order.
    static func failingFirst(_ files: [(file: String, tests: [TestCase])]) -> [(file: String, tests: [TestCase])] {
        files.filter { $0.tests.contains { $0.state == .failed } } + files.filter { !$0.tests.contains { $0.state == .failed } }
    }
}

/// What the pane says before the first run.
struct TestsWaiting: View {
    let runners: [TestRunner]
    let due: Date?
    let runAll: () -> Void
    @Environment(\.textScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if runners.isEmpty {
                Text("No tests here").font(Crew.font(15, scale, .semibold)).foregroundStyle(Theme.text)
                Text("Tests show here when this folder has Vitest, Jest, Playwright, node:test, pytest, go test or cargo test.")
                    .font(Crew.font(13, scale)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 8) {
                    if due != nil { Spinner(size: 12, active: true) }
                    Text(due != nil ? "Waiting for the agent to pause" : "Tests run when the agent changes server code")
                        .font(Crew.font(15, scale, .semibold)).foregroundStyle(Theme.text)
                }
                Text(Self.names(runners)).font(Crew.font(13, scale)).foregroundStyle(Theme.muted)
                RunAllButton(action: runAll).padding(.top, 4)
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func names(_ runners: [TestRunner]) -> String {
        var seen = Set<String>()
        let names = runners.map(\.kind.title).filter { seen.insert($0).inserted }
        return "Found " + ListFormatter.localizedString(byJoining: names) + "."
    }
}

struct RunAllButton: View {
    let action: () -> Void
    @Environment(\.textScale) private var scale
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Label("Run all", systemImage: "arrow.clockwise").font(Crew.font(12, scale, .medium)).foregroundStyle(hover ? Theme.text : Theme.muted)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: Stage.Radius.tab).fill(hover ? Theme.hover : Theme.clear))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .eased(Stage.Motion.quick, value: hover)
        .help("Run every test of this folder")
    }
}

/// The run in a sentence, its tally as a thin bar, and its steps.
struct TestsHead: View {
    let run: TestRunRecord
    let due: Date?
    let runAll: () -> Void
    @Environment(\.textScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                OutcomeGlyph(outcome: run.outcome)
                Text(Self.headline(run)).font(Crew.font(15, scale, .semibold)).foregroundStyle(Theme.text)
                Spacer(minLength: 8)
                if let seconds = run.seconds {
                    Text(Self.duration(seconds)).font(Crew.font(12, scale, mono: true)).foregroundStyle(Theme.muted)
                }
                RunAllButton(action: runAll)
            }
            TallyBar(passed: run.passed, failed: run.failed, running: run.running, skipped: run.skipped, live: run.outcome == .running)
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(run.steps.enumerated()), id: \.offset) { _, step in
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Circle().fill(Self.ink(step.state)).frame(width: 6, height: 6).alignmentGuide(.firstTextBaseline) { $0.height - 1 }
                        Text(step.reason).font(Crew.font(12, scale)).foregroundStyle(Theme.text.opacity(step.state == .waiting ? 0.5 : 0.85))
                        Text(step.runner.title + (step.seconds.map { " · " + Self.duration($0) } ?? ""))
                            .font(Crew.font(12, scale)).foregroundStyle(Theme.muted)
                    }
                }
                if due != nil || run.note != nil {
                    Text(due != nil ? "Another change waits for the agent to pause." : run.note ?? "")
                        .font(Crew.font(12, scale)).foregroundStyle(Theme.muted)
                }
            }
        }
    }

    static func headline(_ run: TestRunRecord) -> String {
        let total = run.tests.count
        switch run.outcome {
        case .running:
            return total == 0 ? "Starting the tests" : "Running \(run.passed + run.failed + run.skipped) of \(total)"
        case .passed: return total == 1 ? "The test passed" : "All \(run.passed) passed"
        case .failed:
            let failed = run.failed
            return run.tests.isEmpty ? "The tests did not load" : "\(failed) of \(total + run.problems.count) failed"
        case .cancelled: return "Stopped for a newer change"
        case .broken: return "The tests did not run"
        case .empty: return "No tests for this change"
        }
    }

    static func duration(_ seconds: Double) -> String {
        if seconds < 1 { return "\(Int((seconds * 1000).rounded())) ms" }
        if seconds < 60 { return String(format: "%.1f s", seconds) }
        return "\(Int(seconds) / 60) min \(Int(seconds) % 60) s"
    }

    static func ink(_ state: TestRunRecord.Step.State) -> Color {
        switch state {
        case .waiting: TestInk.quiet
        case .running: Theme.accent
        case .passed: TestInk.ok
        case .failed, .broken: TestInk.bad
        case .cancelled: TestInk.faint
        }
    }
}

/// The state of a run as one glyph that crosses into the next.
struct OutcomeGlyph: View {
    let outcome: TestRunRecord.Outcome
    @Environment(\.textScale) private var scale

    var body: some View {
        ZStack {
            Spinner(size: 13, active: outcome == .running).opacity(outcome == .running ? 1 : 0)
            Image(systemName: "checkmark.circle.fill").foregroundStyle(TestInk.ok).opacity(outcome == .passed ? 1 : 0)
            Image(systemName: "xmark.circle.fill").foregroundStyle(TestInk.bad).opacity(outcome == .failed || outcome == .broken ? 1 : 0)
            Image(systemName: "minus.circle").foregroundStyle(Theme.muted).opacity(outcome == .cancelled || outcome == .empty ? 1 : 0)
        }
        .font(Crew.font(14, scale, .semibold))
        .eased(Stage.Motion.quick, value: outcome)
        .accessibilityLabel(outcome.rawValue)
    }
}

/// Passed, failed and still running as shares of one thin bar.
struct TallyBar: View {
    let passed, failed, running, skipped: Int
    let live: Bool

    var body: some View {
        GeometryReader { proxy in
            let parts = [(passed, TestInk.ok), (failed, TestInk.bad), (running, Theme.accent.opacity(0.45)), (skipped, TestInk.quiet)].filter { $0.0 > 0 }
            let total = max(parts.reduce(0) { $0 + $1.0 }, 1)
            let room = proxy.size.width - CGFloat(max(parts.count - 1, 0)) * 2
            ZStack(alignment: .leading) {
                Capsule().fill(TestInk.quiet)
                HStack(spacing: 2) {
                    ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                        Capsule().fill(part.1).frame(width: max(4, room * CGFloat(part.0) / CGFloat(total)))
                    }
                }
            }
            .eased(Stage.Motion.panel, value: [passed, failed, running, skipped])
        }
        .frame(height: 4)
        .opacity(passed + failed + running + skipped == 0 && !live ? 0.4 : 1)
        .accessibilityLabel("\(passed) passed, \(failed) failed")
    }
}

/// The tests of one file.
struct FileGroup: View {
    let file: String
    let tests: [TestCase]
    @Binding var opened: Set<String>
    @Binding var closed: Set<String>
    let jump: (SourcePlace) -> Void
    @Environment(\.textScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text((file as NSString).lastPathComponent).font(Crew.font(12, scale, .semibold)).foregroundStyle(Theme.text)
                Text((file as NSString).deletingLastPathComponent).font(Crew.font(12, scale)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.head)
                Spacer(minLength: 8)
                let failed = tests.filter { $0.state == .failed }.count
                let passed = tests.filter { $0.state == .passed }.count
                if failed > 0 { Text("\(failed) failed").font(Crew.font(11, scale, .medium)).foregroundStyle(TestInk.bad).fixedSize() }
                if passed > 0 { Text("\(passed) passed").font(Crew.font(11, scale, .medium)).foregroundStyle(Theme.muted).fixedSize() }
            }
            .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 6)
            ForEach(tests) { test in
                let isOpen = test.state == .failed ? !closed.contains(test.id) : opened.contains(test.id)
                TestRow(test: test, isOpen: isOpen, jump: jump) {
                    if test.state == .failed {
                        if closed.contains(test.id) { closed.remove(test.id) } else { closed.insert(test.id) }
                    } else if !test.exchanges.isEmpty {
                        if opened.contains(test.id) { opened.remove(test.id) } else { opened.insert(test.id) }
                    }
                }
            }
        }
    }
}

/// One test: its state, its name under its describe blocks, its time, and opened, why
/// it failed and what it asked of the server.
struct TestRow: View {
    let test: TestCase
    let isOpen: Bool
    let jump: (SourcePlace) -> Void
    let toggle: () -> Void
    @Environment(\.textScale) private var scale
    @State private var hover = false

    var canOpen: Bool { test.failure != nil || !test.exchanges.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                TestGlyph(state: test.state).frame(width: 14)
                (Text(test.title.dropLast().map { $0 + "  ›  " }.joined()).foregroundStyle(Theme.muted)
                    + Text(test.name).foregroundStyle(test.state == .skipped ? Theme.muted : Theme.text))
                    .font(Crew.font(13, scale))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let first = test.exchanges.first, !isOpen {
                    Text(first.method + " " + first.path).font(Crew.font(11, scale, mono: true)).foregroundStyle(Theme.muted).lineLimit(1)
                }
                if let seconds = test.seconds, test.state != .running {
                    Text(TestsHead.duration(seconds)).font(Crew.font(11, scale, mono: true)).foregroundStyle(TestInk.faint)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: Stage.Radius.row).fill(hover && canOpen ? Theme.hover : Theme.clear))
            .contentShape(Rectangle())
            .onTapGesture { if canOpen { toggle() } }
            .onHover { hover = $0 }
            if isOpen {
                VStack(alignment: .leading, spacing: 10) {
                    if let failure = test.failure { FailureView(failure: failure, jump: jump) }
                    if !test.exchanges.isEmpty { ExchangesView(exchanges: test.exchanges) }
                }
                .padding(.leading, 33).padding(.trailing, 12).padding(.top, 2).padding(.bottom, 12)
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 8)
        .eased(Stage.Motion.quick, value: hover)
        .eased(Stage.Motion.panel, value: isOpen)
    }
}

struct TestGlyph: View {
    let state: TestCase.State
    @Environment(\.textScale) private var scale

    var body: some View {
        ZStack {
            Spinner(compact: true, active: state == .running).opacity(state == .running ? 1 : 0)
            Image(systemName: "checkmark").foregroundStyle(TestInk.ok).opacity(state == .passed ? 1 : 0)
            Image(systemName: "xmark").foregroundStyle(TestInk.bad).opacity(state == .failed ? 1 : 0)
            Image(systemName: "minus").foregroundStyle(TestInk.faint).opacity(state == .skipped ? 1 : 0)
        }
        .font(Crew.font(11, scale, .bold))
        .eased(Stage.Motion.quick, value: state)
        .accessibilityLabel(state.rawValue)
    }
}

/// Why a test failed: a sentence, what was expected and what came, and where.
struct FailureView: View {
    let failure: TestFailure
    let jump: (SourcePlace) -> Void
    @Environment(\.textScale) private var scale
    @State private var details = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(failure.summary).font(Crew.font(13, scale)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if failure.expected != nil || failure.actual != nil {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 4) {
                    if let expected = failure.expected { pair("Expected", expected, TestInk.ok) }
                    if let actual = failure.actual { pair("Received", actual, TestInk.bad) }
                }
            }
            HStack(spacing: 14) {
                if let place = failure.place {
                    Button { jump(place) } label: {
                        Label("\((place.file as NSString).lastPathComponent):\(place.line)", systemImage: "arrow.up.forward.square")
                            .font(Crew.font(12, scale, .medium)).foregroundStyle(Theme.accent)
                    }
                    .buttonStyle(.plain)
                    .help("Show \(place.file) at line \(place.line) in the editor")
                }
                if !failure.detail.isEmpty, failure.detail != failure.summary {
                    Button { details.toggle() } label: {
                        Text(details ? "Hide the runner's words" : "The runner's words").font(Crew.font(12, scale)).foregroundStyle(Theme.muted)
                    }
                    .buttonStyle(.plain)
                }
            }
            if details {
                Text(Self.trimmed(failure.detail)).font(Crew.font(11, scale, mono: true)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
        .padding(.leading, 12)
        .overlay(alignment: .leading) { Capsule().fill(TestInk.bad.opacity(0.55)).frame(width: 2) }
    }

    @ViewBuilder func pair(_ label: String, _ value: String, _ ink: Color) -> some View {
        GridRow {
            Text(label).font(Crew.font(11, scale, .medium)).foregroundStyle(Theme.muted)
            Text(value).font(Crew.font(12, scale, mono: true)).foregroundStyle(ink).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }

    static func trimmed(_ text: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.contains("node_modules/") && !$0.contains("node:internal") }
        return lines.prefix(30).joined(separator: "\n")
    }
}

/// The requests an API test made, and what came back.
struct ExchangesView: View {
    let exchanges: [HTTPExchange]
    @Environment(\.textScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(exchanges.enumerated()), id: \.offset) { _, exchange in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(exchange.method).font(Crew.font(11, scale, .semibold, mono: true)).foregroundStyle(Theme.accent)
                            .frame(minWidth: 44 * scale, alignment: .leading)
                        Text(exchange.path).font(Crew.font(12, scale, mono: true)).foregroundStyle(Theme.text).lineLimit(2)
                        Image(systemName: "arrow.right").font(Crew.font(10, scale)).foregroundStyle(TestInk.faint)
                        Text(exchange.status.map { String($0) + (exchange.statusText.map { " " + $0 } ?? "") } ?? "no answer")
                            .font(Crew.font(12, scale, .medium, mono: true)).foregroundStyle(TestInk.status(exchange.status))
                    }
                    if let request = exchange.request, !request.isEmpty { body("Sent", request) }
                    if let response = exchange.response, !response.isEmpty { body("Answer", response) }
                }
            }
        }
    }

    func body(_ label: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).font(Crew.font(11, scale, .medium)).foregroundStyle(Theme.muted).frame(minWidth: 44 * scale, alignment: .leading)
            Text(text.split(separator: "\n").prefix(12).joined(separator: "\n")).font(Crew.font(11, scale, mono: true)).foregroundStyle(Theme.text.opacity(0.8))
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }
}

/// A file that did not load, or an error outside any test.
struct ProblemView: View {
    let problem: TestRunRecord.Problem
    let jump: (SourcePlace) -> Void
    @Environment(\.textScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(TestInk.bad).font(Crew.font(11, scale))
                Text(problem.file.map { "\(($0 as NSString).lastPathComponent) did not load" } ?? "An error outside the tests")
                    .font(Crew.font(13, scale, .semibold)).foregroundStyle(Theme.text)
            }
            FailureView(failure: problem.failure, jump: jump)
        }
    }
}

/// A step whose runner did not run, and its last words.
struct StepNote: View {
    let step: TestRunRecord.Step
    let note: String
    @Environment(\.textScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(step.runner.title) did not run").font(Crew.font(13, scale, .semibold)).foregroundStyle(Theme.text)
            if !step.command.isEmpty { Text(step.command).font(Crew.font(11, scale, mono: true)).foregroundStyle(Theme.muted).lineLimit(2) }
            Text(note).font(Crew.font(11, scale, mono: true)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }
}
