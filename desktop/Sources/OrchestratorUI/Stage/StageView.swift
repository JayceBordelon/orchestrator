import AppKit
import OrchestratorCore
import SwiftUI

/// How far the conversation stands from the edges of what holds it. Narrower in the rail.
private struct GutterKey: EnvironmentKey { static let defaultValue: CGFloat = 28 }

extension EnvironmentValues {
    var crewGutter: CGFloat {
        get { self[GutterKey.self] }
        set { self[GutterKey.self] = newValue }
    }
}

/// The window on a project: its files in an editor in the middle, the tree on one
/// side, and a rail with the agents and the conversation on the other.
struct StageView: View {
    @ObservedObject var bench: Workbench
    /// What stands beside the editor: the rail of a project, or the panes of an agent.
    let side: AnyView
    /// An agent's window: who it is of, and wider room beside the editor.
    var agent: AgentPaneContext?

    /// A project with the agents and the conversation in its rail.
    init(model: AppModel, bench: Workbench, now: Date? = nil) {
        self.bench = bench
        side = AnyView(Rail(model: model, now: now))
    }

    /// One agent at work in its directory, with its panes beside the editor.
    init(bench: Workbench, agent: AgentPaneContext) {
        self.bench = bench
        self.agent = agent
        side = AnyView(AgentSide(context: agent))
    }

    @Environment(\.textScale) private var scale
    @Environment(\.mayEase) private var mayEase
    @AppStorage("stageTreeWidth") private var treeWidth = Double(Stage.tree)
    @AppStorage("stageRailWidth") private var railWidth = Double(Stage.rail)
    @AppStorage("stagePanesWidth") private var panesWidth = Double(Stage.panes)

    /// How wide the side is asked to be, and its bounds.
    private var sideWidth: Double { agent == nil ? railWidth : panesWidth }
    private var sideMost: CGFloat { agent == nil ? Stage.railMost : Stage.panesMost }

    var body: some View {
        GeometryReader { proxy in
            let widths = Self.widths(window: proxy.size.width, tree: treeWidth, rail: sideWidth, treeShown: bench.treeShown, railShown: bench.railShown, railMost: sideMost)
            VStack(spacing: 0) {
                bar
                Hairline()
                HStack(spacing: 0) {
                    FileTreeView(bench: bench, tree: bench.tree, marks: bench.live)
                        .frame(width: max(widths.tree, Stage.treeLeast), alignment: .leading)
                        .frame(width: widths.tree, alignment: .leading)
                        .clipped()
                        .probe("tree")
                        .accessibilityHidden(widths.tree == 0)
                        // The edge takes no room of its own, and can be dragged.
                        .overlay(alignment: .trailing) {
                            Hairline(vertical: true).opacity(widths.tree > 0 ? 1 : 0)
                                .overlay(handle { treeWidth = min(max(treeWidth + $0, Stage.treeLeast), Stage.treeMost) })
                                .allowsHitTesting(widths.tree > 0)
                        }
                    VStack(spacing: 0) {
                        TabBar(bench: bench)
                        Hairline()
                        LaneSwitcher(bench: bench)
                        ChoiceBar(bench: bench)
                        NoticeBar(bench: bench)
                        SaidBar(bench: bench)
                        EditorArea(bench: bench)
                    }
                    // A bar comes down over the editor and goes up again, and the editor
                    // moves with it. Nothing jumps.
                    .eased(Stage.Motion.panel, value: ChoiceBar.shows(bench))
                    .eased(Stage.Motion.panel, value: bench.notice != nil)
                    .eased(Stage.Motion.panel, value: SaidBar.words(bench))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Stage.ground)
                    .probe("editor")
                    side
                        .frame(width: max(widths.rail, Stage.railLeast), alignment: .leading)
                        .frame(width: widths.rail, alignment: .leading)
                        .clipped()
                        .probe("rail")
                        .accessibilityHidden(widths.rail == 0)
                        .overlay(alignment: .leading) {
                            Hairline(vertical: true).opacity(widths.rail > 0 ? 1 : 0)
                                .overlay(handle {
                                    let wide = min(max(sideWidth - $0, Double(Stage.railLeast)), Double(sideMost))
                                    if agent == nil { railWidth = wide } else { panesWidth = wide }
                                })
                                .allowsHitTesting(widths.rail > 0)
                        }
                }
            }
            .eased(Stage.Motion.panel, value: bench.treeShown)
            .eased(Stage.Motion.panel, value: bench.railShown)
        }
        .ignoresSafeArea()
        .background(Stage.chrome)
        .overlay(alignment: .top) {
            if bench.quickOpenShown {
                GeometryReader { proxy in
                    let top = min(10 * Theme.unit, proxy.size.height * 0.1)
                    QuickOpenView(bench: bench, most: proxy.size.height - 2 * top)
                        .frame(maxWidth: 600).padding(.horizontal, 38)
                        .frame(maxWidth: .infinity)
                        .padding(.top, top)
                }
                .transition(.opacity)
            }
        }
        .overlay(alignment: .top) {
            if bench.searchShown {
                GeometryReader { proxy in
                    let top = min(10 * Theme.unit, proxy.size.height * 0.1)
                    SearchInFilesView(bench: bench, most: proxy.size.height - 2 * top)
                        .frame(maxWidth: 720).padding(.horizontal, 38)
                        .frame(maxWidth: .infinity)
                        .padding(.top, top)
                }
                .transition(.opacity)
            }
        }
        .eased(Stage.Motion.quick, value: bench.quickOpenShown)
        .eased(Stage.Motion.quick, value: bench.searchShown)
    }

    /// How wide the tree and the rail are. In a narrow window the tree goes first, and
    /// the editor always keeps its least.
    static func widths(window: CGFloat, tree: Double, rail: Double, treeShown: Bool, railShown: Bool, railMost: CGFloat = Stage.railMost) -> (tree: CGFloat, rail: CGFloat) {
        var treeWide = treeShown ? min(max(CGFloat(tree), Stage.treeLeast), Stage.treeMost) : 0
        var railWide = railShown ? min(max(CGFloat(rail), Stage.railLeast), railMost) : 0
        // The editor is what the window is for: it keeps its share before the sides keep
        // theirs. The rail gives first down to its least, then the tree, then the tree
        // goes, and only then the rail gives more.
        let least = max(Stage.editorLeast, (window * Stage.editorShare).rounded())
        // A narrow window has no tree, and its rail is as narrow as a rail can be.
        if window < Stage.narrow {
            treeWide = 0
            railWide = min(railWide, Stage.railLeast)
        }
        var over = treeWide + railWide + least - window
        if over > 0, railWide > Stage.railLeast {
            let given = min(over, railWide - Stage.railLeast)
            railWide -= given
            over -= given
        }
        if over > 0, treeWide > Stage.treeLeast {
            let given = min(over, treeWide - Stage.treeLeast)
            treeWide -= given
            over -= given
        }
        if over > 0, treeWide > 0 {
            over -= treeWide
            treeWide = 0
        }
        if railWide + Stage.editorLeast > window { railWide = max(window - Stage.editorLeast, 0) }
        return (treeWide, railWide)
    }

    private var bar: some View {
        HStack(spacing: 10) {
            Theme.clear.frame(width: Crew.lights - 10, height: 1)
            MarkView(height: 18)
            if let agent {
                AgentTitle(context: agent, folder: bench.project.name, path: bench.project.root.path)
            } else {
                SwiftUI.Text(bench.project.name).font(Crew.font(13, scale, .semibold)).foregroundStyle(Theme.text)
                    .lineLimit(1).truncationMode(.middle).layoutPriority(1)
                    .help(bench.project.name)
                SwiftUI.Text(bench.project.shownPath).font(Crew.font(12, scale)).foregroundStyle(Theme.muted)
                    .lineLimit(1).truncationMode(.head)
                    .help(bench.project.root.path)
            }
            if TestRun.isOn { SwiftUI.Text("TEST, not the app").font(Crew.tiny(scale)).foregroundStyle(Theme.color(.needsYou)) }
            Spacer(minLength: 0)
            barButton("magnifyingglass", "Open a file by its name") { bench.showQuickOpen() }
            barButton("sidebar.left", bench.treeShown ? "Hide the files" : "Show the files") { bench.treeShown.toggle() }
            barButton("sidebar.right", sideWords) { bench.railShown.toggle() }
        }
        .padding(.trailing, 12)
        .frame(height: Crew.bar)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(agent.map { "\($0.agent) in \(bench.project.name)" } ?? "Project \(bench.project.name)")
    }

    private var sideWords: String {
        if agent != nil { return bench.railShown ? "Hide the preview, tests and progress" : "Show the preview, tests and progress" }
        return bench.railShown ? "Hide the agents and the conversation" : "Show the agents and the conversation"
    }

    private func barButton(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(Crew.font(13, 1, .medium)).foregroundStyle(Theme.muted)
                .frame(width: 28, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }

    /// An edge that can be dragged.
    private func handle(_ move: @escaping (Double) -> Void) -> some View {
        Theme.clear.frame(width: 9)
            .contentShape(Rectangle())
            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { drag in
                move(Double(drag.translation.width - last))
                last = drag.translation.width
            }.onEnded { _ in last = 0 })
    }

    @State private var last: CGFloat = 0
}

/// Over the editor while something waits for him in the file in front: an agent
/// changed it while he has unsaved text in it, or it was deleted. Nothing is done to
/// his text or to the disk until he chooses here.
struct ChoiceBar: View {
    @ObservedObject var bench: Workbench
    @Environment(\.textScale) private var scale

    /// Whether the bar is up for the file in front.
    static func shows(_ bench: Workbench) -> Bool {
        guard let path = bench.active, let state = bench.conflicts[path] else { return false }
        return state.asks
    }

    var body: some View {
        if let path = bench.active, let state = bench.conflicts[path], state.asks, let words = state.words(file: (path as NSString).lastPathComponent) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Circle().fill(Theme.color(.needsYou)).frame(width: Crew.dot, height: Crew.dot)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                    .accessibilityHidden(true)
                SwiftUI.Text(words).font(Stage.label(scale)).foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if state.gone {
                    button("Write it again", "Writes the text that is in the editor to the file again") { bench.keepMine(path) }
                    button("Close it", "Closes the file. Its text in the editor goes with it") { bench.close(path) }
                } else {
                    button(state.comparing ? "Hide diff" : "Show diff", "Your text beside theirs") { bench.toggleCompare() }
                    button("Take theirs", "The editor gets what is on disk. You can undo that") { bench.takeTheirs(path) }
                    button("Keep mine", "Your text is written to disk over theirs") { bench.keepMine(path) }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Theme.color(.needsYou).opacity(bench.nudged == path ? 0.22 : 0.10))
            .eased(Stage.Motion.quick, value: bench.nudged == path)
            .overlay(alignment: .bottom) { Hairline() }
            .clipped()
            .transition(.move(edge: .top).combined(with: .opacity))
            .probe("choice")
            .accessibilityElement(children: .contain)
            .accessibilityLabel("A change waits for you. \(words)")
        }
    }

    private func button(_ title: String, _ hint: String, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(Stage.label(scale, .medium)).foregroundStyle(Theme.text)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: Stage.Radius.row, style: .continuous).fill(Theme.button))
            .fixedSize()
            .help(hint)
            .accessibilityHint(hint)
    }
}

/// Something the stage has to say about a file: it could not be saved, or it changed
/// into something that can not be shown. It stays until he dismisses it.
struct NoticeBar: View {
    @ObservedObject var bench: Workbench
    @Environment(\.textScale) private var scale

    var body: some View {
        if let words = bench.notice {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                SwiftUI.Text(words).font(Stage.label(scale)).foregroundStyle(Theme.color(.needsYou))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Dismiss") { bench.notice = nil }
                    .buttonStyle(.plain).font(Stage.label(scale)).foregroundStyle(Theme.muted)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Stage.ground)
            .overlay(alignment: .bottom) { Hairline() }
            .transition(.move(edge: .top).combined(with: .opacity))
            .probe("notice")
            .accessibilityElement(children: .contain)
            .accessibilityLabel(words)
        }
    }
}

/// The editor's place: Monaco where a file is shown, and a quiet word where none is.
struct EditorArea: View {
    @ObservedObject var bench: Workbench
    @Environment(\.textScale) private var scale

    var body: some View {
        ZStack {
            Stage.ground
            if let bridge = bench.bridge {
                EditorHost(bridge: bridge, scale: scale)
                    .opacity(showsEditor ? 1 : 0)
                    .allowsHitTesting(showsEditor)
                    .accessibilityHidden(!showsEditor)
            }
            // One set of views, of which one is seen: nothing is put in or taken out.
            word(for: state).transition(.opacity)
        }
        .eased(Stage.Motion.quick, value: state)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    enum Shown: Equatable {
        case editor, empty, loading
        case picture(String)
        case refused(String)
        case failed(String)
    }

    var state: Shown {
        if case let .failed(why) = bench.editor { return .failed(why) }
        guard let tab = bench.activeTab else { return .empty }
        switch tab.body {
        case let .refused(why): return .refused(why)
        case .loading: return .loading
        case .image: return .picture(tab.id)
        case .text: return bench.editor == .ready ? .editor : .loading
        }
    }

    private var showsEditor: Bool { state == .editor }

    @ViewBuilder private func word(for state: Shown) -> some View {
        switch state {
        case .editor, .loading:
            EmptyView()
        case let .picture(path):
            PicturePreview(path: path)
        case .empty:
            VStack(spacing: 2 * Theme.unit) {
                MarkView(height: 44).opacity(0.3)
                SwiftUI.Text("Open a file from the tree, or find one by name with Command P.")
                    .font(Stage.label(scale)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            }
            .padding(3 * Theme.unit)
            .probe("editor-word")
        case let .refused(why):
            SwiftUI.Text(why).font(Stage.label(scale)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                .padding(3 * Theme.unit)
                .probe("editor-word")
        case let .failed(why):
            VStack(spacing: 1.5 * Theme.unit) {
                SwiftUI.Text(why.isEmpty ? "The editor could not be loaded." : why)
                    .font(Stage.label(scale)).foregroundStyle(Theme.text).multilineTextAlignment(.center)
                Button("Try again") { bench.retryEditor() }.buttonStyle(GlassButton())
            }
            .padding(3 * Theme.unit)
            .probe("editor-word")
        }
    }
}

/// The one web view of the stage, as it is.
struct EditorHost: NSViewRepresentable {
    let bridge: EditorBridge
    /// The app's text size. The code follows it as every other text does.
    var scale: CGFloat = 1

    func makeNSView(context: Context) -> NSView {
        let holder = NSView()
        holder.addSubview(bridge.view)
        bridge.view.frame = holder.bounds
        bridge.view.autoresizingMask = [.width, .height]
        return holder
    }

    func updateNSView(_ holder: NSView, context: Context) {
        if bridge.scale != scale {
            bridge.scale = scale
            bridge.sendTheme()
        }
        guard bridge.view.superview !== holder else { return }
        // A renewed page takes the place of the old one at once, with nothing between.
        let old = holder.subviews
        bridge.view.frame = holder.bounds
        bridge.view.autoresizingMask = [.width, .height]
        bridge.view.alphaValue = 1
        holder.addSubview(bridge.view)
        for view in old {
            // The window must not hold the old page as the one that has the keys, or it
            // would stay for good with all its memory.
            if let first = holder.window?.firstResponder as? NSView, first.isDescendant(of: view) { holder.window?.makeFirstResponder(nil) }
            view.removeFromSuperview()
            EditorBridge.end(view)
        }
    }
}

/// How wide the tabs are together, against the room they have.
private struct TabsWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// A quiet line under the tabs: what just happened and how to take it back, or that
/// the file in front is shown read only. It asks for nothing.
struct SaidBar: View {
    @ObservedObject var bench: Workbench
    @Environment(\.textScale) private var scale

    static func words(_ bench: Workbench) -> String? {
        if let said = bench.said { return said }
        if let tab = bench.activeTab, let encoding = tab.encoding {
            return "\(tab.name) is \(encoding) text, not UTF-8. It is shown read only, so nothing in it is changed by mistake."
        }
        return nil
    }

    var body: some View {
        if let words = Self.words(bench) {
            SwiftUI.Text(words).font(Stage.label(scale)).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(Stage.ground)
                .overlay(alignment: .bottom) { Hairline() }
                .transition(.move(edge: .top).combined(with: .opacity))
                .probe("said")
                .accessibilityLabel(words)
        }
    }
}

/// A picture of the project, shown as one: fitted to the room, never larger than it is.
struct PicturePreview: View {
    let path: String
    @State private var image: NSImage?
    @State private var words = ""
    @Environment(\.textScale) private var scale

    var body: some View {
        VStack(spacing: 1.5 * Theme.unit) {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .frame(maxWidth: image.size.width, maxHeight: image.size.height)
                    .background(Theme.hover)
                    .probe("picture")
                    .accessibilityLabel("Picture \((path as NSString).lastPathComponent)")
            }
            SwiftUI.Text(words).font(Stage.tiny(scale)).foregroundStyle(Theme.muted)
        }
        .padding(3 * Theme.unit)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: path) {
            let data = await Task.detached(priority: .userInitiated) { FileManager.default.contents(atPath: path) }.value
            guard let data, let made = NSImage(data: data) else {
                image = nil
                words = "This picture can not be shown."
                return
            }
            let pixels = made.representations.first.map { "\($0.pixelsWide) by \($0.pixelsHigh) pixels, " } ?? ""
            image = made
            words = pixels + ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
        }
    }
}

/// The open files, one tab each. The one that is shown has the editor's own ground.
/// What stands beside the tabs has room of its own, so no tab is ever under it, and
/// where the tabs are wider than their room both edges fade to say that there are more.
struct TabBar: View {
    @ObservedObject var bench: Workbench
    @Environment(\.textScale) private var scale
    @Environment(\.mayEase) private var mayEase
    @State private var content: CGFloat = 0

    var body: some View {
        HStack(spacing: 0) {
            GeometryReader { room in
                let overflows = content > room.size.width + 1
                ScrollViewReader { reader in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 0) {
                            ForEach(bench.tabs) { tab in
                                TabView(
                                    id: tab.id, name: tab.name, path: bench.project.relative(tab.id), isShown: tab.id == bench.active,
                                    isDirty: bench.dirty.contains(tab.id), marks: bench.live, lane: bench.laneLabels[tab.id], isGone: tab.gone,
                                    select: { bench.select(tab.id) }, close: { bench.shut(tab.id) })
                                    .id(tab.id)
                                    .transition(.move(edge: .trailing).combined(with: .opacity))
                            }
                        }
                        // A tab that opens comes in from the side, one that closes goes, and the
                        // others move to their places.
                        .eased(Stage.Motion.panel, value: bench.tabs.map(\.id))
                        // Room at both ends where the row goes on, so the tab at an edge is not in the fade.
                        .padding(.horizontal, overflows ? Stage.tabFade : 0)
                        .background(GeometryReader { Theme.clear.preference(key: TabsWidthKey.self, value: $0.size.width - (overflows ? 2 * Stage.tabFade : 0)) })
                    }
                    .onPreferenceChange(TabsWidthKey.self) { content = $0 }
                    // The shown tab is brought into the row whole. A tab that has just opened is
                    // laid out a moment later, so it is asked for again then.
                    .onChange(of: bench.active) { _, id in bring(id, reader) }
                    .onChange(of: bench.tabs.count) { _, _ in bring(bench.active, reader) }
                }
                // More tabs than fit: the edges fade, so it shows that the row goes on.
                .mask(HStack(spacing: 0) {
                    LinearGradient(colors: [Theme.black.opacity(overflows ? 0 : 1), Theme.black], startPoint: .leading, endPoint: .trailing).frame(width: Stage.tabFade)
                    Theme.black
                    LinearGradient(colors: [Theme.black, Theme.black.opacity(overflows ? 0 : 1)], startPoint: .leading, endPoint: .trailing).frame(width: Stage.tabFade)
                })
                .probe(overflows ? "tabs-more" : "tabs-fit")
            }
            .frame(height: Stage.tabs)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Open files")
            ChangesControl(bench: bench, marks: bench.live).padding(.leading, 4)
            FollowControl(bench: bench).padding(.trailing, 6)
        }
        .frame(height: Stage.tabs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Stage.chrome)
    }
}

extension TabBar {
    fileprivate func bring(_ id: String?, _ reader: ScrollViewProxy) {
        guard let id else { return }
        let ease = Stage.Motion.ease(Stage.Motion.panel, reduced: !mayEase)
        withAnimation(ease) { reader.scrollTo(id) }
        Task { @MainActor in
            // Once when it is laid out, and once when it has slid in.
            for wait in [Stage.Motion.quick, Stage.Motion.panel + Stage.Motion.quick] {
                try? await Task.sleep(for: .milliseconds(Int(wait * 1000)))
                guard bench.active == id else { return }
                withAnimation(ease) { reader.scrollTo(id, anchor: .trailing) }
                reader.scrollTo(id)
            }
        }
    }
}

/// What the agents changed here, and what git says changed since the last commit. It
/// stays after their tabs have gone: the lasting record of a turn.
struct ChangesControl: View {
    @ObservedObject var bench: Workbench
    @ObservedObject var marks: StageMarks
    @Environment(\.textScale) private var scale
    @State private var shown = false

    var body: some View {
        let count = Set(marks.changed.values.flatMap { $0.map(\.path) }).union(marks.git.keys).union(marks.gitGone).count
        Button { shown.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: "list.bullet.rectangle").font(Stage.icon(scale))
                SwiftUI.Text(count == 0 ? "Changes" : "Changes \(count)").font(Stage.tiny(scale)).monospacedDigit().lineLimit(1).fixedSize()
            }
            .foregroundStyle(count > 0 ? Theme.text : Theme.muted)
            .padding(.horizontal, 8).frame(height: Stage.row)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .probe("changes")
        .help("What the agents changed here, and what changed since the last commit")
        .accessibilityLabel(count == 0 ? "Changes, none" : "Changes, \(count) files")
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            ChangesList(bench: bench, marks: marks) { shown = false }
                .environment(\.textScale, scale)
        }
    }
}

/// The list itself: each agent with the files it changed, newest first, then what git
/// says of the project. A click opens the file with what the agent changed marked.
struct ChangesList: View {
    @ObservedObject var bench: Workbench
    @ObservedObject var marks: StageMarks
    var done: () -> Void = {}
    @Environment(\.textScale) private var scale

    struct Row: Identifiable, Equatable {
        var id: String
        var letter: String
        var name: String
        var folder: String
        var detail: String
        var tone: GitMark?
    }

    static func rows(_ changes: [Workbench.Changed], _ bench: Workbench) -> [Row] {
        changes.map { change in
            let relative = bench.project.relative(change.path)
            let tone: GitMark = switch change.kind { case .wrote: .modified; case .made: .untracked; case .removed: .deleted; case .renamed: .renamed }
            let word = switch change.kind { case .wrote: "changed"; case .made: "new"; case .removed: "removed"; case .renamed: "renamed" }
            return Row(id: change.path, letter: change.kind.rawValue, name: (relative as NSString).lastPathComponent, folder: (relative as NSString).deletingLastPathComponent,
                detail: change.writes > 1 ? "\(word), \(change.writes) writes" : word, tone: tone)
        }
    }

    static func rows(git: [String: GitMark], gone: [String], _ bench: Workbench) -> [Row] {
        let all = git.map { ($0.key, $0.value) } + gone.map { ($0, GitMark.deleted) }
        return all.sorted { $0.0 < $1.0 }.map { path, mark in
            let relative = bench.project.relative(path)
            return Row(id: path, letter: mark.rawValue, name: (relative as NSString).lastPathComponent, folder: (relative as NSString).deletingLastPathComponent, detail: "", tone: mark)
        }
    }

    var body: some View {
        let agents = bench.changedOrder.filter { !(marks.changed[$0] ?? []).isEmpty }
        let git = Self.rows(git: marks.git, gone: marks.gitGone, bench)
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                if agents.isEmpty && git.isEmpty {
                    SwiftUI.Text("Nothing changed yet. What agents write here is listed, and stays after their tabs have gone.")
                        .font(Stage.label(scale)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true).padding(10)
                }
                ForEach(agents, id: \.self) { pane in
                    let changes = marks.changed[pane] ?? []
                    head("\(bench.called(pane)) changed \(changes.count) file\(changes.count == 1 ? "" : "s")")
                    ForEach(Array(zip(Self.rows(changes, bench), changes)), id: \.0.id) { row, change in
                        line(row, hint: change.kind == .removed ? "It is gone" : change.before == nil ? "Opens the file" : "Opens the file beside what it was before \(bench.called(pane))") {
                            done()
                            bench.show(change, of: pane)
                        }
                    }
                }
                if !git.isEmpty {
                    head("Since the last commit")
                    ForEach(git) { row in
                        line(row, hint: row.tone?.words ?? "") {
                            done()
                            if row.tone != .deleted { bench.open(row.id) }
                        }
                    }
                }
            }
            .padding(8)
        }
        .frame(width: 340 * scale)
        .frame(maxHeight: 420 * scale)
        .probe("changes-list")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Changes")
    }

    private func head(_ text: String) -> some View {
        SwiftUI.Text(text).font(Stage.tiny(scale, .semibold)).foregroundStyle(Theme.muted)
            .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }

    private func line(_ row: Row, hint: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                SwiftUI.Text(row.letter).font(Stage.tiny(scale, .medium)).foregroundStyle(FileRowView.tone(row.tone)).frame(width: 12 * scale)
                SwiftUI.Text(row.name).font(Stage.label(scale)).foregroundStyle(Theme.text).strikethrough(row.tone == .deleted).lineLimit(1).truncationMode(.middle)
                SwiftUI.Text(row.folder).font(Stage.tiny(scale)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.head)
                Spacer(minLength: 4)
                SwiftUI.Text(row.detail).font(Stage.tiny(scale)).foregroundStyle(Theme.muted).lineLimit(1).fixedSize()
            }
            .padding(.horizontal, 8).frame(height: Stage.row * max(scale, 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(hint)
        .probe("change")
        .accessibilityLabel("\(row.name), \(row.detail.isEmpty ? (row.tone?.words ?? "") : row.detail)")
        .accessibilityHint(hint)
    }
}

/// Whether the editor goes to where agents write. Its eye is open while it does.
struct FollowControl: View {
    @ObservedObject var bench: Workbench
    @Environment(\.textScale) private var scale

    var words: String {
        if bench.follow == .off || bench.followPaused { return "Not following agents" }
        if case let .agent(pane) = bench.follow { return "Following \(bench.nameOf(pane) ?? "one agent")" }
        return "Following agents"
    }

    static let onWords = "The editor opens the files agents write, goes to the lines as they land, and comes back to your file after. It never leaves a file you are typing in. Press here or Shift Command F to stay where you are."
    static let offWords = "The editor stays where you are. Files that agents write are only marked in the tree and listed under Changes. Press here or Shift Command F to follow them again."

    var body: some View {
        let on = bench.follow != .off && !bench.followPaused
        Button { bench.toggleFollow() } label: {
            HStack(spacing: 5) {
                Image(systemName: on ? "eye" : "eye.slash").font(Stage.icon(scale))
                SwiftUI.Text(words).font(Stage.tiny(scale)).lineLimit(1).fixedSize()
            }
            .foregroundStyle(on ? Theme.accent : Theme.muted)
            .padding(.horizontal, 8).frame(height: Stage.row)
            .background(Capsule().fill(Stage.chrome))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .probe("follow")
        .accessibilityLabel(words)
        .accessibilityHint(on ? Self.onWords : Self.offWords)
        .help(on ? Self.onWords : Self.offWords)
    }
}

struct TabView: View {
    let id: String
    let name: String
    let path: String
    let isShown: Bool
    let isDirty: Bool
    @ObservedObject var marks: StageMarks
    /// Whose copy it is, where it is not his own: "scout's copy".
    var lane: String?
    /// Its file is not on disk any more.
    var isGone = false
    let select: () -> Void
    let close: () -> Void
    @Environment(\.textScale) private var scale
    @State private var hover = false

    var body: some View {
        let changes = marks.shown[id] ?? 0
        HStack(spacing: 6) {
            // An agent wrote in it and he has not looked yet.
            Circle().fill(Theme.accent).frame(width: 6, height: 6).opacity(changes > 0 ? 1 : 0)
                .frame(width: changes > 0 ? 6 : 0)
                .eased(Stage.Motion.quick, value: changes > 0)
                .accessibilityHidden(true)
            SwiftUI.Text(name).font(Stage.label(scale, isShown ? .medium : .regular))
                .foregroundStyle(isShown && !isGone ? Theme.text : Theme.muted)
                .strikethrough(isGone)
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: Stage.tabMost * scale, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
            if let lane { LaneChip(text: lane) }
            // The same two views always: the dot of unsaved text, and the x under the pointer.
            ZStack {
                Circle().fill(Theme.muted).frame(width: 7, height: 7).opacity(isDirty && !hover ? 1 : 0)
                Button(action: close) {
                    Image(systemName: "xmark").font(Stage.icon(scale)).foregroundStyle(Theme.muted)
                        .frame(width: 18, height: 18).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(hover || (isShown && !isDirty) ? 1 : 0)
                .accessibilityLabel("Close \(name)")
            }
            .frame(width: 18, height: 18)
        }
        .padding(.leading, 14).padding(.trailing, 8)
        .frame(height: Stage.tabs)
        .background(isShown ? Stage.ground : (hover ? Theme.hover : Theme.clear))
        .overlay(alignment: .top) { Theme.accent.frame(height: Stage.tabMark).opacity(isShown ? 1 : 0) }
        // The tab that is shown, and the one under the pointer, cross into their look.
        .eased(Stage.Motion.quick, value: isShown)
        .eased(Stage.Motion.quick, value: hover)
        .overlay(alignment: .trailing) { Hairline(vertical: true) }
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .onHover { hover = $0 }
        .help((lane.map { "\($0): \(path)" } ?? path) + (isGone ? ". The file was deleted on disk" : "") + (changes > 0 ? ". An agent wrote in it and you have not looked yet" : ""))
        .probe(isGone ? "tab-gone" : "tab")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(name)\(lane.map { ", \($0)" } ?? "")\(isGone ? ", deleted on disk" : "")\(isDirty ? ", not saved" : "")\(changes > 0 ? ", \(changes) change\(changes == 1 ? "" : "s") you have not seen" : "")")
        .accessibilityHint(path)
        .accessibilityAddTraits(isShown ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { select() }
    }
}

/// The rail beside the editor: the agents small on top, and the conversation with its
/// entry box under them.
struct Rail: View {
    @ObservedObject var model: AppModel
    var now: Date?

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                CompactAgents(model: model, store: model.store, bench: model.workbench, most: (proxy.size.height * Stage.agentsShare).rounded())
                Hairline()
                CrewView(model: model, now: now, embedded: true)
                    .environment(\.crewGutter, 14)
            }
        }
        .background(Stage.chrome)
    }
}

/// One row for each agent, small: its state, name, model, what it is at, and how far.
struct CompactAgents: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    /// Nil only for a moment while a project closes.
    var bench: Workbench?
    /// The height it may take before it scrolls.
    let most: CGFloat
    @Environment(\.textScale) private var scale
    @State private var generation = 0
    @State private var changes = 0

    var body: some View {
        let rows = AgentList.ordered(store.rows)
        let tall = Stage.agentRow * max(scale, 1)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                SwiftUI.Text("AGENTS").font(Crew.font(11, scale, .semibold)).kerning(0.8).foregroundStyle(Theme.muted)
                Spacer(minLength: 0)
                let waiting = store.waiting.count
                SwiftUI.Text("\(waiting) need\(waiting == 1 ? "s" : "") you").font(Crew.tiny(scale)).foregroundStyle(Theme.color(.needsYou))
                    .opacity(waiting > 0 ? 1 : 0)
                    .accessibilityHidden(waiting == 0)
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 6)
            .accessibilityElement(children: .combine)
            if rows.isEmpty {
                SwiftUI.Text("No agents yet. Ask the orchestrator for work and they show here.")
                    .font(Crew.small(scale)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16).padding(.bottom, 12)
                    .transition(.opacity)
                    .probe("agents-word")
            } else {
                // Renewed after many changes, as the list of the crew is: AppKit keeps a
                // record of every text that changed until its scroll view goes.
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { row in
                            AgentInStage(model: model, bench: bench, row: row, scale: scale)
                                .onHover { model.hovered = $0 ? row.id : (model.hovered == row.id ? nil : model.hovered) }
                                .transition(.opacity)
                        }
                    }
                    .padding(.horizontal, 8).padding(.bottom, 8)
                }
                .id(generation)
                .frame(height: min(CGFloat(rows.count) * tall + 8, max(most - 40, tall + 8)))
                .transition(.opacity)
                .onChange(of: store.rows) { renewWhenQuiet() }
            }
        }
        // A row that comes fades in where the others make room, one that goes fades out,
        // and one that comes to need you moves to the top. Only who is there and in what
        // order starts it, never what a row says.
        .eased(Stage.Motion.panel, value: rows.map(\.id))
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agents")
    }

    private func renewWhenQuiet() {
        changes += 1
        guard changes >= AgentList.renewAfter, model.hovered == nil, NSEvent.pressedMouseButtons == 0 else { return }
        changes = 0
        generation += 1
    }
}

/// One agent's row with what the stage knows of it: the file it writes, and whether
/// the editor follows it. A click goes to where it wrote last.
struct AgentInStage: View {
    @ObservedObject var model: AppModel
    var bench: Workbench?
    let row: AgentRow
    let scale: CGFloat

    var body: some View {
        if let bench {
            Watching(bench: bench, marks: bench.live, model: model, row: row, scale: scale)
        } else {
            CompactAgentRow(row: row, selected: model.open.contains(row.id), scale: scale) { model.toggle(row.id) }
        }
    }

    private struct Watching: View {
        @ObservedObject var bench: Workbench
        @ObservedObject var marks: StageMarks
        let model: AppModel
        let row: AgentRow
        let scale: CGFloat

        var body: some View {
            CompactAgentRow(
                row: row, selected: model.open.contains(row.id), scale: scale,
                file: marks.files[row.id].map { bench.project.relative($0) },
                changed: marks.changed[row.id]?.count ?? 0,
                followed: bench.follow == .agent(row.id) && !bench.followPaused,
                follow: { bench.followOnly(row.id) }
            ) {
                // To where it wrote last. Its page where it has written nothing here.
                if !bench.jump(to: row.id) { model.toggle(row.id) }
            }
            .contextMenu {
                Button("Show What It Says") { model.select(row.id) }
                Button(bench.follow == .agent(row.id) ? "Follow Everyone" : "Follow Only \(row.shownName)") { bench.followOnly(row.id) }
            }
        }
    }
}

struct CompactAgentRow: View {
    let row: AgentRow
    let selected: Bool
    let scale: CGFloat
    /// The file it wrote last, from the project's root.
    var file: String?
    /// How many files it changed here.
    var changed = 0
    var followed = false
    var follow: (() -> Void)?
    let action: () -> Void
    @State private var hover = false
    @Environment(\.mayEase) private var mayEase

    /// What it is at: the file it writes while it works, else its own sentence.
    private var line: String {
        if let file, row.state == .working { return "Writing \((file as NSString).lastPathComponent)" }
        // What it did here, once it has done something: never the words it was given.
        if changed > 0, let file { return "Changed \(changed) file\(changed == 1 ? "" : "s"), last \((file as NSString).lastPathComponent)" }
        // The words it was given are not what it does: its own sentence, or its state.
        var own = row
        own.task = ""
        let sentence = Gist.of(own)
        return sentence.isEmpty ? row.state.word.prefix(1).uppercased() + row.state.word.dropFirst() : sentence
    }

    var body: some View {
        let sentence = line
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    StateDot(state: row.state)
                    SwiftUI.Text(row.shownName).font(Stage.label(scale, .semibold)).foregroundStyle(Theme.text)
                        .lineLimit(1).truncationMode(.middle).layoutPriority(1)
                    if let model = row.model { ModelTag(name: model) }
                    Spacer(minLength: 4)
                    SwiftUI.Text(row.progress.flatMap { $0.total > 0 ? "\($0.done)/\($0.total)" : nil } ?? "")
                        .font(Stage.tiny(scale)).monospacedDigit().foregroundStyle(Theme.muted).lineLimit(1).fixedSize()
                }
                // Its color crosses with the state. The words themselves change at once:
                // a text that animates leaves a record in AppKit for every frame.
                SwiftUI.Text(sentence).font(Stage.tiny(scale))
                    .animation(Stage.Motion.ease(Stage.Motion.quick, reduced: !mayEase)) {
                        $0.foregroundStyle(row.state == .needsYou ? Theme.color(.needsYou) : Theme.muted)
                    }
                    .lineLimit(1).truncationMode(.tail)
                    .padding(.leading, 14)
                ProgressBar(done: row.progress?.done ?? 0, total: row.progress?.total ?? 0, state: row.state)
                    .padding(.leading, 14)
                    .opacity((row.progress?.total ?? 0) > 0 ? 1 : 0)
                    .eased(Stage.Motion.quick, value: (row.progress?.total ?? 0) > 0)
            }
            .padding(.horizontal, 8)
            .frame(height: Stage.agentRow * max(scale, 1))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Stage.Radius.row, style: .continuous).fill(selected ? Theme.selected : (hover ? Theme.hover : Theme.clear))
                .eased(Stage.Motion.quick, value: hover)
                .eased(Stage.Motion.quick, value: selected))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // A name or a sentence that is cut in its row is whole where the pointer rests.
        .help("\(row.shownName). \(sentence)\(file.map { ". \($0)" } ?? "")")
        .overlay(alignment: .topTrailing) {
            // The eye: the editor follows only this agent. It shows under the pointer, and stays while it is on.
            if let follow {
                Button(action: follow) {
                    Image(systemName: "eye").font(Stage.icon(scale)).foregroundStyle(followed ? Theme.accent : Theme.muted)
                        .frame(width: 22, height: 20).background(RoundedRectangle(cornerRadius: Stage.Radius.tag, style: .continuous).fill(Stage.chrome))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(hover || followed ? 1 : 0)
                .eased(Stage.Motion.quick, value: hover || followed)
                .padding(.trailing, 4).padding(.top, 2)
                .accessibilityLabel(followed ? "Follow everyone" : "Follow only \(row.shownName)")
                .help(followed ? "The editor follows only \(row.shownName). Press to follow everyone." : "Follow only \(row.shownName)")
            }
        }
        .onHover { hover = $0 }
        .probe("agent")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(row.shownName), \(row.model.map { "\($0), " } ?? "")\(row.word). \(sentence)\(file.map { ". In \($0)" } ?? "")")
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
        .help("\(row.shownName). \(sentence)\(file.map { ". \($0)" } ?? "")")
    }
}

/// Command P: a file by a few letters of its name.
struct QuickOpenView: View {
    @ObservedObject var bench: Workbench
    var most: CGFloat = 520
    @State private var query = ""
    @State private var index = 0
    @State private var found: [Fuzzy.Match] = []
    @FocusState private var focused: Bool
    @Environment(\.textScale) private var scale

    var body: some View {
        VStack(spacing: 0) {
            TextField("", text: $query)
                .textFieldStyle(.plain)
                .modifier(Prompt(text: "Open a file by its name", isEmpty: query.isEmpty))
                .font(TextStyle.field.font(scale))
                .padding(2 * Theme.unit)
                .focused($focused)
                .onSubmit { run() }
                .onKeyPress(.downArrow) { move(1) }
                .onKeyPress(.upArrow) { move(-1) }
                .onKeyPress(.escape) {
                    bench.quickOpenShown = false
                    bench.focusEditor()
                    return .handled
                }
                .accessibilityLabel("Open a file by its name")
            Hairline()
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(found.prefix(12).enumerated()), id: \.element.path) { row, match in
                        Button {
                            index = row
                            run()
                        } label: {
                            HStack(spacing: Theme.unit) {
                                SwiftUI.Text((match.path as NSString).lastPathComponent).font(Stage.label(scale, .medium)).foregroundStyle(Theme.text)
                                    .lineLimit(1).truncationMode(.middle).layoutPriority(1)
                                SwiftUI.Text((match.path as NSString).deletingLastPathComponent).font(Stage.tiny(scale)).foregroundStyle(Theme.muted)
                                    .lineLimit(1).truncationMode(.head)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 2 * Theme.unit)
                            .frame(height: 4 * Theme.unit)
                            .background(
                                RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                                    .fill(row == index ? Theme.selected : Theme.clear).padding(.horizontal, Theme.unit))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(match.path)
                        .accessibilityLabel(match.path)
                        .accessibilityAddTraits(row == index ? .isSelected : [])
                    }
                    if found.isEmpty {
                        SwiftUI.Text(bench.index.isEmpty ? "Reading the files of this project." : "No file has these letters in its name.")
                            .font(Crew.small(scale)).foregroundStyle(Theme.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 2 * Theme.unit).padding(.vertical, Theme.unit)
                    }
                }
                .padding(.top, Theme.unit / 2)
            }
            .frame(maxHeight: 420)
        }
        .padding(.bottom, Theme.unit)
        .frame(maxHeight: most, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .background(Panel { Theme.clear })
        .shadow(color: Theme.black.opacity(0.25), radius: 30, y: 14)
        .onAppear {
            focused = true
            search()
        }
        .onChange(of: query) { search() }
        .onChange(of: bench.index) { search() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Quick open")
    }

    /// Off the main thread, and only the newest question's answer is taken.
    private func search() {
        let query = query, paths = bench.index
        index = 0
        Task {
            let ranked = await Task.detached(priority: .userInitiated) { Fuzzy.rank(query, in: paths, limit: 12) }.value
            if query == self.query { found = ranked }
        }
    }

    private func move(_ step: Int) -> KeyPress.Result {
        let shown = min(found.count, 12)
        if shown > 0 { index = (index + step + shown) % shown }
        return .handled
    }

    private func run() {
        guard found.indices.contains(index) else { return }
        bench.open(bench.project.root.appendingPathComponent(found[index].path).path)
    }
}

/// Option Command F: a text in the files of the project, each line that has it.
struct SearchInFilesView: View {
    @ObservedObject var bench: Workbench
    var most: CGFloat = 520
    @State private var query = ""
    @State private var index = 0
    @FocusState private var focused: Bool
    @Environment(\.textScale) private var scale

    var body: some View {
        let hits = bench.hits
        VStack(spacing: 0) {
            TextField("", text: $query)
                .textFieldStyle(.plain)
                .modifier(Prompt(text: "Find a text in the files of this project", isEmpty: query.isEmpty))
                .font(TextStyle.field.font(scale))
                .padding(2 * Theme.unit)
                .focused($focused)
                .onSubmit { run(hits) }
                .onKeyPress(.downArrow) { move(1, hits.count) }
                .onKeyPress(.upArrow) { move(-1, hits.count) }
                .onKeyPress(.escape) {
                    bench.searchShown = false
                    bench.focusEditor()
                    return .handled
                }
                .accessibilityLabel("Find a text in the files of this project")
            Hairline()
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(hits.enumerated()), id: \.element.id) { row, hit in
                            Button {
                                index = row
                                run(hits)
                            } label: {
                                HStack(alignment: .firstTextBaseline, spacing: Theme.unit) {
                                    SwiftUI.Text("\((hit.path as NSString).lastPathComponent):\(hit.line)").font(Stage.label(scale, .medium)).foregroundStyle(Theme.text)
                                        .lineLimit(1).truncationMode(.middle).fixedSize()
                                    SwiftUI.Text(hit.text).font(Crew.font(12, scale, mono: true)).foregroundStyle(Theme.muted)
                                        .lineLimit(1).truncationMode(.tail)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 2 * Theme.unit)
                                .frame(height: 3.5 * Theme.unit)
                                .background(
                                    RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                                        .fill(row == index ? Theme.selected : Theme.clear).padding(.horizontal, Theme.unit))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(row)
                            .help("\(hit.path), line \(hit.line): \(hit.text)")
                            .accessibilityLabel("\(hit.path), line \(hit.line): \(hit.text)")
                            .accessibilityAddTraits(row == index ? .isSelected : [])
                        }
                        if hits.isEmpty {
                            SwiftUI.Text(words).font(Crew.small(scale)).foregroundStyle(Theme.muted)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 2 * Theme.unit).padding(.vertical, Theme.unit)
                        }
                    }
                    .padding(.top, Theme.unit / 2)
                }
                .frame(maxHeight: 460)
                .onChange(of: index) { _, row in reader.scrollTo(row) }
            }
        }
        .padding(.bottom, Theme.unit)
        .frame(maxHeight: most, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
        .background(Panel { Theme.clear })
        .shadow(color: Theme.black.opacity(0.25), radius: 30, y: 14)
        .onAppear { focused = true }
        .onChange(of: query) {
            index = 0
            bench.search(query)
        }
        .probe("search")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Find in files")
    }

    /// What stands where no line is found: why.
    private var words: String {
        if query.trimmingCharacters(in: .whitespaces).count < 2 { return "Write two letters or more." }
        return bench.searching ? "Looking through the files." : "No line of this project has this text."
    }

    private func move(_ step: Int, _ count: Int) -> KeyPress.Result {
        if count > 0 { index = (index + step + count) % count }
        return .handled
    }

    private func run(_ hits: [TextSearch.Hit]) {
        guard hits.indices.contains(index) else { return }
        bench.open(hits[index])
    }
}
