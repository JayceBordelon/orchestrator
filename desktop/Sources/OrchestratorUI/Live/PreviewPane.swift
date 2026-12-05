import AppKit
import OrchestratorCore
import SwiftUI

/// The Preview pane of an agent's window: the agent's app running, as its dev server
/// serves it, with hot reload as the framework does it. A quiet header (route, reload,
/// widths, the log, open in the browser), plain words where something is wrong, and a
/// short outline on what an agent's write changed. It takes one `LiveSession` and
/// nothing else of the window.
struct PreviewPane: View {
    @ObservedObject var session: LiveSession
    @StateObject private var bridge: PreviewBridge
    @State private var showsLog = false
    @State private var route = ""
    @State private var dismissed: [LiveProblem] = []
    @State private var handled = 0

    /// Brings a file and a line of the directory into the editor, where the pane stands
    /// in an agent's window.
    var jump: ((String, Int?) -> Void)?

    /// `bridge` is the page's, made here where none is given.
    init(session: LiveSession, bridge: PreviewBridge? = nil, jump: ((String, Int?) -> Void)? = nil) {
        self.jump = jump
        self.session = session
        _bridge = StateObject(wrappedValue: bridge ?? PreviewBridge())
    }

    private var device: Live.Device { bridge.device }
    @Environment(\.textScale) private var scale
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            PreviewHeader(session: session, bridge: bridge, showsLog: $showsLog, route: $route)
            Hairline()
            GeometryReader { space in
                ZStack(alignment: .bottom) {
                    Stage.ground
                    page(space.size)
                    status
                    if showsLog { PreviewLog(lines: session.tail, file: session.logFile).frame(height: space.size.height * Live.logShare).transition(.move(edge: .bottom).combined(with: .opacity)) }
                }
                .clipped()
            }
        }
        .background(Stage.ground)
        .eased(Stage.Motion.panel, value: showsLog)
        .onAppear(perform: connect)
        .onChange(of: session.url) { _, url in show(url) }
        .onChange(of: session.request) { _, request in perform(request) }
        .onChange(of: session.current) { _, path in route = path ?? "" }
        .probe("preview")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Preview of \(session.agent)'s app")
    }

    // MARK: The page

    @ViewBuilder private func page(_ size: CGSize) -> some View {
        let width = device.width.map { min($0, size.width) }
        let framed = width != nil && (width ?? 0) < size.width - 1
        ZStack(alignment: .top) {
            PreviewHost(view: bridge.view)
                .opacity(session.url != nil && bridge.hasPage && bridge.failure == nil ? 1 : 0)
            LoadLine(progress: bridge.progress, isLoading: bridge.isLoading)
        }
        .frame(width: width)
        .clipShape(RoundedRectangle(cornerRadius: framed ? Live.frameRadius : 0, style: .continuous))
        .overlay {
            if framed { RoundedRectangle(cornerRadius: Live.frameRadius, style: .continuous).stroke(Theme.line, lineWidth: Theme.Stroke.rim) }
        }
        .padding(.vertical, framed ? Theme.gap : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .eased(Stage.Motion.panel, value: device)
        .overlay(alignment: .bottom) {
            let shown = session.problems.filter { !dismissed.contains($0) }
            if !shown.isEmpty, session.url != nil {
                ProblemCard(problems: shown, showLog: { showsLog = true }, show: place(of: shown[0])) { dismissed = session.problems }
                    .padding(Theme.gap * 1.4)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .eased(Stage.Motion.panel, value: session.problems)
    }

    /// Where there is no page: starting, failed, nothing to show.
    @ViewBuilder private var status: some View {
        if let state = PreviewState(session.phase, failure: bridge.failure, waiting: session.url != nil && !bridge.hasPage, framework: session.stack?.framework, tail: session.tail) {
            PreviewStatus(state: state, retry: retry, showLog: { showsLog.toggle() })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Stage.ground)
                .transition(.opacity)
        }
    }

    // MARK: Steps

    private func connect() {
        bridge.onRoute = { [weak session] path in session?.pageIsAt(path) }
        bridge.onProblem = { [weak session] problem in session?.pageSaid(problem) }
        bridge.onLoaded = { [weak session] in session?.pageLoaded() }
        if session.phase == .reading { session.start() }
        show(session.url)
    }

    private func show(_ url: URL?) {
        guard let url, url != bridge.opened else { return }
        // The page comes back where it was after the dev server started again.
        bridge.open(url, path: session.current)
    }

    private func perform(_ request: LiveSession.Request?) {
        guard let request, request.id > handled else { return }
        handled = request.id
        dismissed = []
        switch request.kind {
        case let .go(path): bridge.go(path)
        case .reload: bridge.reload()
        case .mark: bridge.mark(dark: scheme == .dark, hints: request.hints)
        }
    }

    private func retry() {
        if bridge.failure != nil, session.url != nil {
            bridge.reload()
        } else {
            bridge.forget()
            session.restart()
        }
    }
}

/// The quiet row over the page.
struct PreviewHeader: View {
    @ObservedObject var session: LiveSession
    @ObservedObject var bridge: PreviewBridge
    @Binding var showsLog: Bool
    @Binding var route: String
    @FocusState private var editing: Bool
    @Environment(\.textScale) private var scale

    var body: some View {
        HStack(spacing: 6) {
            StatusDot(phase: session.phase, problems: !session.problems.isEmpty)
            TextField("", text: $route)
                .textFieldStyle(.plain)
                .font(Live.code(scale))
                .foregroundStyle(session.url == nil ? Stage.faint : Theme.text)
                .focused($editing)
                .onSubmit {
                    let path = route.hasPrefix("/") ? route : "/" + route
                    session.go(path)
                    editing = false
                }
                .modifier(Prompt(text: session.url == nil ? framework : "/", isEmpty: route.isEmpty))
                .disabled(session.url == nil)
                .accessibilityLabel("Route")
                .frame(maxWidth: .infinity)
            if let stack = session.stack, session.url != nil {
                SwiftUI.Text(stack.framework.title).font(Stage.tiny(scale)).foregroundStyle(Stage.faint).lineLimit(1).fixedSize()
                    .padding(.trailing, 4)
            }
            HeaderButton(symbol: "arrow.clockwise", words: "Reload") { session.reload() }
                .disabled(session.url == nil)
            Hairline(vertical: true).frame(height: Stage.row * 0.6)
            ForEach(Live.Device.allCases) { item in
                HeaderButton(symbol: item.symbol, words: item.words, on: bridge.device == item) { bridge.device = item }
            }
            Hairline(vertical: true).frame(height: Stage.row * 0.6)
            HeaderButton(symbol: "text.alignleft", words: showsLog ? "Hide the server's log" : "Show the server's log", on: showsLog) { showsLog.toggle() }
                .disabled(session.server == nil)
            HeaderButton(symbol: "arrow.up.right.square", words: "Open in the browser") {
                if let url = bridge.view.url ?? session.url { NSWorkspace.shared.open(url) }
            }
            .disabled(session.url == nil)
        }
        .padding(.horizontal, 10)
        .frame(height: Live.header)
        .background(Stage.chrome)
        .onAppear { route = session.current ?? "" }
    }

    private var framework: String {
        session.stack.map { "\($0.framework.title)" } ?? "Preview"
    }
}

/// One small button of the header: a symbol, its words as help and for VoiceOver.
struct HeaderButton: View {
    let symbol: String
    let words: String
    var on = false
    let action: () -> Void
    @State private var hover = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.textScale) private var scale

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(Stage.icon(scale))
                .foregroundStyle(on ? Theme.accent : (enabled ? Theme.muted : Stage.faint))
                .frame(width: Stage.row, height: Stage.row)
                .background(RoundedRectangle(cornerRadius: Stage.Radius.row, style: .continuous).fill(on ? Theme.selected : (hover ? Theme.hover : Theme.clear)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .eased(Stage.Motion.quick, value: hover)
        .help(words)
        .accessibilityLabel(words)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Green when the app runs, the working color while it starts, red when it can not.
struct StatusDot: View {
    let phase: LiveSession.Phase
    let problems: Bool

    var state: RowState {
        switch phase {
        case .running: problems ? .failed : .done
        case .installing, .starting, .reading, .restarting: .working
        case .failed: .failed
        case .nothing, .stopped: .idle
        }
    }

    var body: some View {
        Circle().fill(Theme.color(state)).frame(width: Crew.dot * 0.8, height: Crew.dot * 0.8)
            .padding(.horizontal, 4)
            .eased(Stage.Motion.quick, value: state)
            .accessibilityLabel(words)
    }

    var words: String {
        switch phase {
        case .running: problems ? "Running, with a problem" : "Running"
        case .installing: "Installing packages"
        case .starting, .reading: "Starting"
        case .restarting: "Starting again"
        case .failed: "Not running"
        case .nothing: "Nothing to preview"
        case .stopped: "Stopped"
        }
    }
}

/// The thin line at the top of the page while it loads.
struct LoadLine: View {
    let progress: Double
    let isLoading: Bool

    var body: some View {
        GeometryReader { space in
            Theme.accent.frame(width: space.size.width * max(progress, 0.08), height: Live.progress)
        }
        .frame(height: Live.progress)
        .opacity(isLoading ? 1 : 0)
        .eased(Stage.Motion.panel, value: isLoading)
        .eased(Stage.Motion.quick, value: progress)
        .accessibilityHidden(true)
    }
}

/// What the pane says where there is no page, as one value, so the view only reads it.
struct PreviewState: Equatable {
    enum Kind: Equatable { case working, failed, nothing }
    let kind: Kind
    let title: String
    let words: String
    let line: String?
    let canRetry: Bool

    init?(_ phase: LiveSession.Phase, failure: String?, waiting: Bool, framework: LiveStack.Framework?, tail: [String]) {
        let last = tail.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.hasPrefix("[orchestrator]") && !$0.hasPrefix("$ ") })
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let name = framework?.title ?? "the app"
        switch phase {
        case .running:
            if let failure {
                self.init(kind: .failed, title: "The page didn't load", words: failure, line: nil, canRetry: true)
            } else if waiting {
                self.init(kind: .working, title: "Opening \(name)", words: "The first page can take a moment while it builds.", line: last, canRetry: false)
            } else {
                return nil
            }
        case .reading: self.init(kind: .working, title: "Reading the folder", words: "", line: nil, canRetry: false)
        case .installing: self.init(kind: .working, title: "Installing packages", words: "node_modules was missing. This happens once.", line: last, canRetry: false)
        case .starting: self.init(kind: .working, title: "Starting \(name)", words: "On a port of its own, only on this Mac.", line: last, canRetry: false)
        case let .restarting(attempt, seconds):
            self.init(
                kind: .working, title: "The dev server stopped", words: "Starting it again in \(Int(seconds.rounded())) s (try \(attempt)).", line: last,
                canRetry: true)
        case let .failed(words): self.init(kind: .failed, title: "The preview can't run", words: words, line: last, canRetry: true)
        case let .nothing(words): self.init(kind: .nothing, title: "Nothing to preview", words: words, line: nil, canRetry: false)
        case .stopped: self.init(kind: .nothing, title: "The preview is stopped", words: "It starts with the agent's next change, or here.", line: nil, canRetry: true)
        }
    }

    init(kind: Kind, title: String, words: String, line: String?, canRetry: Bool) {
        self.kind = kind
        self.title = title
        self.words = words
        self.line = line
        self.canRetry = canRetry
    }
}

/// Starting, failed or nothing: a few calm words in the middle, and what can be done.
struct PreviewStatus: View {
    let state: PreviewState
    let retry: () -> Void
    let showLog: () -> Void
    @Environment(\.textScale) private var scale

    var body: some View {
        VStack(spacing: Theme.unit * 1.25) {
            ZStack {
                Spinner(size: 18, active: state.kind == .working).opacity(state.kind == .working ? 1 : 0)
                Image(systemName: state.kind == .failed ? "exclamationmark.triangle" : "rectangle.dashed")
                    .font(Live.title(scale)).foregroundStyle(state.kind == .failed ? Theme.color(.failed) : Theme.muted)
                    .opacity(state.kind == .working ? 0 : 1)
            }
            .frame(height: 24 * scale)
            SwiftUI.Text(state.title).font(Live.title(scale)).foregroundStyle(Theme.text)
            if !state.words.isEmpty {
                SwiftUI.Text(state.words).font(Stage.label(scale)).foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            if let line = state.line {
                SwiftUI.Text(line).font(Live.code(scale)).foregroundStyle(Stage.faint).lineLimit(2).multilineTextAlignment(.center)
            }
            if state.canRetry || state.kind == .failed {
                HStack(spacing: Theme.unit) {
                    if state.canRetry { Button("Try again", action: retry).buttonStyle(ChoiceButton(primary: true)) }
                    if state.kind == .failed { Button("Show the log", action: showLog).buttonStyle(ChoiceButton(primary: false, quiet: true)) }
                }
                .padding(.top, Theme.unit * 0.5)
            }
        }
        .frame(maxWidth: Live.cardMost * 0.8)
        .padding(Theme.unit * 3)
        .accessibilityElement(children: .combine)
    }
}

extension PreviewPane {
    /// Where a problem's file is: in the app's own folder, else in the directory.
    func place(of problem: LiveProblem) -> (() -> Void)? {
        guard let jump, let file = problem.file else { return nil }
        let places = file.hasPrefix("/") ? [file] : [session.stack?.root, session.folder].compactMap { $0?.appendingPathComponent(file).path }
        guard let found = places.first(where: { FileManager.default.fileExists(atPath: $0) }) else { return nil }
        return { jump(found, problem.line) }
    }
}

/// What is wrong, over the foot of the page, never over all of it.
struct ProblemCard: View {
    let problems: [LiveProblem]
    let showLog: () -> Void
    /// Shows the file the problem is in, at its line. Nil where it names none.
    var show: (() -> Void)?
    let dismiss: () -> Void
    @State private var open = false
    @Environment(\.textScale) private var scale

    var body: some View {
        let first = problems[0]
        VStack(alignment: .leading, spacing: Theme.unit * 0.75) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.unit) {
                Circle().fill(Theme.color(.failed)).frame(width: Crew.dot * 0.8, height: Crew.dot * 0.8)
                VStack(alignment: .leading, spacing: 2) {
                    SwiftUI.Text(first.title).font(Stage.label(scale, .semibold)).foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                    SwiftUI.Text(subtitle(first)).font(Stage.tiny(scale)).foregroundStyle(Theme.muted)
                }
                Spacer(minLength: Theme.unit)
                if let show {
                    Button("Open", action: show).buttonStyle(.plain).font(Stage.tiny(scale)).foregroundStyle(Theme.accent)
                        .help("Show the line in the editor").accessibilityLabel("Show the line in the editor")
                }
                Button(open ? "Less" : "Details") { open.toggle() }.buttonStyle(.plain).font(Stage.tiny(scale)).foregroundStyle(Theme.accent)
                if first.source == .build { Button("Log", action: showLog).buttonStyle(.plain).font(Stage.tiny(scale)).foregroundStyle(Theme.muted) }
                Button(action: dismiss) { Image(systemName: "xmark").font(Stage.icon(scale)).foregroundStyle(Theme.muted) }
                    .buttonStyle(.plain).help("Dismiss").accessibilityLabel("Dismiss")
            }
            if open {
                ScrollView {
                    SwiftUI.Text(first.detail).font(Live.code(scale)).foregroundStyle(Theme.text.opacity(0.85))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 160 * scale)
            }
        }
        .padding(.horizontal, Theme.unit * 1.75).padding(.vertical, Theme.unit * 1.25)
        .frame(maxWidth: Live.cardMost)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).fill(Crew.card))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous).stroke(Theme.line, lineWidth: Theme.Stroke.rim))
        .shadow(color: Theme.line, radius: Theme.unit * 2, y: Theme.unit * 0.5)
        .eased(Stage.Motion.panel, value: open)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(first.title)
    }

    private func subtitle(_ problem: LiveProblem) -> String {
        let kind = problem.source == .build ? "Build error" : "Error in the page"
        let more = problems.count > 1 ? " · \(problems.count - 1) more" : ""
        return kind + more
    }
}

/// The dev server's log under the page.
struct PreviewLog: View {
    let lines: [String]
    let file: URL?
    @Environment(\.textScale) private var scale

    var body: some View {
        VStack(spacing: 0) {
            Hairline()
            HStack {
                SwiftUI.Text("Server log").font(Stage.tiny(scale)).foregroundStyle(Theme.muted)
                Spacer()
                if let file {
                    Button("Open the file") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                        .buttonStyle(.plain).font(Stage.tiny(scale)).foregroundStyle(Theme.accent)
                }
            }
            .padding(.horizontal, 12).frame(height: Stage.row)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(lines.suffix(300).enumerated()), id: \.offset) { index, line in
                            SwiftUI.Text(line.isEmpty ? " " : line).font(Live.code(scale)).foregroundStyle(Theme.text.opacity(0.85))
                                .frame(minHeight: Live.logLine * scale, alignment: .leading).id(index)
                        }
                    }
                    .textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.bottom, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onAppear { reader.scrollTo(min(lines.count, 300) - 1, anchor: .bottom) }
                .onChange(of: lines.count) { _, _ in reader.scrollTo(min(lines.count, 300) - 1, anchor: .bottom) }
            }
        }
        .background(Stage.chrome)
    }
}

/// The web view in SwiftUI. The view belongs to the bridge, which outlives redraws.
struct PreviewHost: NSViewRepresentable {
    let view: PreviewWebView

    func makeNSView(context: Context) -> NSView {
        let holder = NSView()
        holder.addSubview(view)
        view.frame = holder.bounds
        view.autoresizingMask = [.width, .height]
        return holder
    }

    func updateNSView(_ holder: NSView, context: Context) {
        if view.superview !== holder {
            view.removeFromSuperview()
            holder.addSubview(view)
            view.frame = holder.bounds
        }
    }
}
