import AppKit
import OrchestratorCore
import SwiftUI
import UniformTypeIdentifiers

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
    @ObservedObject var model: AppModel
    @ObservedObject var bench: Workbench
    var now: Date?
    @Environment(\.textScale) private var scale
    @Environment(\.mayEase) private var mayEase
    @AppStorage("stageTreeWidth") private var treeWidth = Double(Stage.tree)
    @AppStorage("stageRailWidth") private var railWidth = Double(Stage.rail)

    var body: some View {
        GeometryReader { proxy in
            let widths = Self.widths(window: proxy.size.width, tree: treeWidth, rail: railWidth, treeShown: bench.treeShown, railShown: bench.railShown)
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
                        EditorArea(bench: bench)
                    }
                    // A bar comes down over the editor and goes up again, and the editor
                    // moves with it. Nothing jumps.
                    .eased(Stage.Motion.panel, value: ChoiceBar.shows(bench))
                    .eased(Stage.Motion.panel, value: bench.notice != nil)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Stage.ground)
                    .probe("editor")
                    Rail(model: model, now: now)
                        .frame(width: max(widths.rail, Stage.railLeast), alignment: .leading)
                        .frame(width: widths.rail, alignment: .leading)
                        .clipped()
                        .probe("rail")
                        .accessibilityHidden(widths.rail == 0)
                        .overlay(alignment: .leading) {
                            Hairline(vertical: true).opacity(widths.rail > 0 ? 1 : 0)
                                .overlay(handle { railWidth = min(max(railWidth - $0, Stage.railLeast), Stage.railMost) })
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
    static func widths(window: CGFloat, tree: Double, rail: Double, treeShown: Bool, railShown: Bool) -> (tree: CGFloat, rail: CGFloat) {
        var treeWide = treeShown ? min(max(CGFloat(tree), Stage.treeLeast), Stage.treeMost) : 0
        var railWide = railShown ? min(max(CGFloat(rail), Stage.railLeast), Stage.railMost) : 0
        if window < Stage.narrow { treeWide = 0 }
        let over = treeWide + railWide + Stage.editorLeast - window
        if over > 0, railWide > 0 { railWide = max(railWide - over, min(Stage.railLeast, max(window - Stage.editorLeast, 0))) }
        if treeWide + railWide + Stage.editorLeast > window { treeWide = 0 }
        if railWide + Stage.editorLeast > window { railWide = max(window - Stage.editorLeast, 0) }
        return (treeWide, railWide)
    }

    private var bar: some View {
        HStack(spacing: 10) {
            Theme.clear.frame(width: Crew.lights - 10, height: 1)
            MarkView(height: 18)
            SwiftUI.Text(bench.project.name).font(Crew.font(13, scale, .semibold)).foregroundStyle(Theme.text)
                .lineLimit(1).truncationMode(.middle).layoutPriority(1)
                .help(bench.project.name)
            SwiftUI.Text(bench.project.shownPath).font(Crew.font(12, scale)).foregroundStyle(Theme.muted)
                .lineLimit(1).truncationMode(.head)
                .help(bench.project.root.path)
            if TestRun.isOn { SwiftUI.Text("TEST, not the app").font(Crew.tiny(scale)).foregroundStyle(Theme.color(.needsYou)) }
            Spacer(minLength: 0)
            barButton("magnifyingglass", "Open a file by its name") { bench.showQuickOpen() }
            barButton("sidebar.left", bench.treeShown ? "Hide the files" : "Show the files") { bench.treeShown.toggle() }
            barButton("sidebar.right", bench.railShown ? "Hide the agents and the conversation" : "Show the agents and the conversation") { bench.railShown.toggle() }
        }
        .padding(.trailing, 12)
        .frame(height: Crew.bar)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Project \(bench.project.name)")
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
                EditorHost(bridge: bridge)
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
        case refused(String)
        case failed(String)
    }

    var state: Shown {
        if case let .failed(why) = bench.editor { return .failed(why) }
        guard let tab = bench.activeTab else { return .empty }
        switch tab.body {
        case let .refused(why): return .refused(why)
        case .loading: return .loading
        case .text: return bench.editor == .ready ? .editor : .loading
        }
    }

    private var showsEditor: Bool { state == .editor }

    @ViewBuilder private func word(for state: Shown) -> some View {
        switch state {
        case .editor, .loading:
            EmptyView()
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

    func makeNSView(context: Context) -> NSView {
        let holder = NSView()
        holder.addSubview(bridge.view)
        bridge.view.frame = holder.bounds
        bridge.view.autoresizingMask = [.width, .height]
        return holder
    }

    func updateNSView(_ holder: NSView, context: Context) {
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

/// The open files, one tab each. The one that is shown has the editor's own ground.
struct TabBar: View {
    @ObservedObject var bench: Workbench
    @Environment(\.textScale) private var scale
    @Environment(\.mayEase) private var mayEase

    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(bench.tabs) { tab in
                        TabView(
                            id: tab.id, name: tab.name, path: bench.project.relative(tab.id), isShown: tab.id == bench.active,
                            isDirty: bench.dirty.contains(tab.id), marks: bench.live, lane: bench.laneLabels[tab.id],
                            select: { bench.select(tab.id) }, close: { bench.close(tab.id) })
                            .id(tab.id)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                // A tab that opens comes in from the side, one that closes goes, and the
                // others move to their places.
                .eased(Stage.Motion.panel, value: bench.tabs.map(\.id))
            }
            .onChange(of: bench.active) { _, id in
                guard let id else { return }
                withAnimation(Stage.Motion.ease(Stage.Motion.panel, reduced: !mayEase)) { reader.scrollTo(id) }
            }
        }
        .frame(height: Stage.tabs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Open files")
        .overlay(alignment: .trailing) { FollowControl(bench: bench).padding(.trailing, 6) }
        .background(Stage.chrome)
    }
}

/// Whether the editor goes to where agents write. Its eye is open while it does.
struct FollowControl: View {
    @ObservedObject var bench: Workbench
    @Environment(\.textScale) private var scale

    var words: String {
        if bench.follow == .off { return "Not following" }
        if bench.followPaused { return "Following paused" }
        if case let .agent(pane) = bench.follow { return "Following \(bench.nameOf(pane) ?? "one agent")" }
        return "Following"
    }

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
        .accessibilityHint(on ? "The editor goes to where agents write. Press to stop that." : "Press and the editor goes to where agents write.")
        .help(on ? "The editor opens what agents write and goes to the lines as they land. Press to stop that." : bench.followPaused ? "Paused because you moved in the editor. Press to go on following." : "Press and the editor goes to where agents write.")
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
                .foregroundStyle(isShown ? Theme.text : Theme.muted)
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
        .help(lane.map { "\($0): \(path)" } ?? path)
        .probe("tab")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(name)\(lane.map { ", \($0)" } ?? "")\(isDirty ? ", not saved" : "")\(changes > 0 ? ", \(changes) change\(changes == 1 ? "" : "s") you have not seen" : "")")
        .accessibilityHint(path)
        .accessibilityAddTraits(isShown ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction { select() }
    }
}

/// The project's folders and files. A folder opens in place.
struct FileTreeView: View {
    @ObservedObject var bench: Workbench
    @ObservedObject var tree: TreeModel
    @ObservedObject var marks: StageMarks
    @Environment(\.textScale) private var scale

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SwiftUI.Text("FILES").font(Crew.font(11, scale, .semibold)).kerning(0.8).foregroundStyle(Theme.muted)
                .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
                .accessibilityHidden(true)
            switch tree.phase {
            case .loading:
                Theme.clear
            case .unreadable:
                word("This folder can not be read.")
            case .shown where tree.rows.isEmpty:
                word("This folder is empty.")
            case .shown:
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(tree.rows) { row in
                            // With lanes a change in a lane's copy counts on the project's own file.
                            FileRowView(row: row, isShown: row.entry.path == bench.frontInProject, scale: scale,
                                changes: Self.changes(row, bench.lanes.lanes.isEmpty ? marks.shown : bench.marks)) {
                                if row.entry.isFolder { tree.toggle(row.entry.path) } else { bench.open(row.entry.path) }
                            }
                            .equatable()
                        }
                    }
                    .padding(.horizontal, 8).padding(.bottom, 12)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Stage.chrome)
        // A folder dropped here opens as a project in a window of its own, a file opens in a tab.
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            var took = false
            for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                took = true
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    DispatchQueue.main.async { MainActor.assumeIsolated { FileTreeView.dropped(url, on: bench) } }
                }
            }
            return took
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Files of \(bench.project.name)")
    }

    /// What a dropped file or folder does. Said in words where a folder can not be opened.
    static func dropped(_ url: URL, on bench: Workbench) {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { return }
        guard isFolder.boolValue else { return bench.open(url.path) }
        if let windows = AppModel.windows {
            if case let .refused(why) = windows.open(url.path) { bench.notice = why }
        } else {
            bench.notice = "This window can not open another folder."
        }
    }

    private func word(_ text: String) -> some View {
        SwiftUI.Text(text).font(Crew.small(scale)).foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16).padding(.top, 6)
            .probe("tree-word")
    }

    /// The changes he has not seen in a file, or in everything under a closed folder.
    static func changes(_ row: FileRow, _ unseen: [String: Int]) -> Int {
        guard !unseen.isEmpty else { return 0 }
        if !row.entry.isFolder { return unseen[row.entry.path] ?? 0 }
        guard !row.isOpen else { return 0 }
        let under = row.entry.path + "/"
        return unseen.reduce(0) { $0 + ($1.key.hasPrefix(under) ? $1.value : 0) }
    }
}

struct FileRowView: View, Equatable {
    let row: FileRow
    let isShown: Bool
    let scale: CGFloat
    var changes = 0
    let action: () -> Void
    @State private var hover = false
    /// Lights once when a change comes, and fades.
    @State private var lit = false
    @State private var litAt = Date.distantPast
    @Environment(\.mayEase) private var mayEase

    static func == (a: FileRowView, b: FileRowView) -> Bool { a.row == b.row && a.isShown == b.isShown && a.scale == b.scale && a.changes == b.changes }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "chevron.right").font(Stage.icon(scale * 0.8)).foregroundStyle(Theme.muted)
                    .rotationEffect(.degrees(row.isOpen ? 90 : 0))
                    .frame(width: 12)
                    .opacity(row.entry.isFolder ? 1 : 0)
                SwiftUI.Text(row.entry.name).font(Stage.label(scale))
                    .foregroundStyle(row.entry.isFolder || isShown ? Theme.text : Theme.text.opacity(0.82))
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                // The same views always: a count that shows from two on, and the dot.
                SwiftUI.Text(changes > 99 ? "99+" : changes > 1 ? "\(changes)" : "").font(Stage.tiny(scale)).monospacedDigit().foregroundStyle(Theme.accent)
                    .lineLimit(1).fixedSize()
                Circle().fill(Theme.accent).frame(width: 6, height: 6).opacity(changes > 0 ? 1 : 0)
                    .eased(Stage.Motion.quick, value: changes > 0)
            }
            .padding(.leading, 6 + CGFloat(row.depth) * Stage.indent).padding(.trailing, 8)
            .frame(height: Stage.row * max(scale, 1))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Stage.Radius.row, style: .continuous).fill(isShown ? Theme.selected : (hover ? Theme.hover : Theme.clear))
                .eased(Stage.Motion.quick, value: hover))
            .background(RoundedRectangle(cornerRadius: Stage.Radius.row, style: .continuous).fill(Theme.accent.opacity(lit ? 0.18 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .onChange(of: changes) { old, new in
            // Once, and not again while it still fades: an agent that writes many times a
            // second must not start an animation for each write.
            // With motion reduced, or where nobody sees it, the dot alone says it.
            guard new > old, mayEase, !Stage.Motion.still, Date().timeIntervalSince(litAt) > Stage.Motion.wash else { return }
            litAt = Date()
            lit = true
            withAnimation(Stage.Motion.ease(Stage.Motion.wash)) { lit = false }
        }
        .probe("file")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel((row.entry.isFolder ? "Folder \(row.entry.name), \(row.isOpen ? "open" : "closed")" : row.entry.name)
            + (changes > 0 ? ", \(changes) change\(changes == 1 ? "" : "s") you have not seen" : ""))
        .accessibilityAddTraits(isShown ? [.isSelected, .isButton] : .isButton)
        // A name that is cut in its row is whole where the pointer rests.
        .help(row.entry.name)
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
    var followed = false
    var follow: (() -> Void)?
    let action: () -> Void
    @State private var hover = false
    @Environment(\.mayEase) private var mayEase

    /// What it is at: the file it writes while it works, else its own sentence.
    private var line: String {
        if let file, row.state == .working { return "Writing \((file as NSString).lastPathComponent)" }
        let sentence = Gist.of(row)
        return sentence.isEmpty ? row.state.word : sentence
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
