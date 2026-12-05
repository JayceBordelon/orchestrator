import AppKit
import OrchestratorCore
import SwiftUI
import UniformTypeIdentifiers

/// The measures of the tree.
enum Tree {
    /// The side of a file's or a folder's icon.
    static let icon: CGFloat = 16
    static let row: CGFloat = 26
    /// How far each level of folders steps in.
    static let indent: CGFloat = 14
    /// Where the first icon starts inside its row.
    static let lead: CGFloat = 8
    static let gap: CGFloat = 7
    /// The thin lines that show which folder a row is in.
    static let guide = Theme.text.opacity(0.08)
    /// The rows fade and slide this far as a folder opens.
    static let slide: CGFloat = -4
}

/// The project's folders and files. A folder opens in place.
struct FileTreeView: View {
    @ObservedObject var bench: Workbench
    @ObservedObject var tree: TreeModel
    @ObservedObject var marks: StageMarks
    /// The icon theme of the app, shared by every window.
    @ObservedObject var icons = IconThemeStore.shared
    @Environment(\.textScale) private var scale
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let variant = IconThemeStore.variant(dark: scheme == .dark, contrast: contrast == .increased)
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
                                changes: Self.changes(row, bench.lanes.lanes.isEmpty ? marks.shown : bench.marks),
                                git: marks.gitMark(row.entry.path, folderClosed: row.entry.isFolder && !row.isOpen),
                                writer: Self.writer(row, marks.files, bench),
                                faint: marks.isIgnored(row.entry.path, root: bench.project.root.path),
                                // Changed only in an agent's own copy: his file here is untouched.
                                inLane: !bench.lanes.lanes.isEmpty && Self.changes(row, marks.shown) == 0,
                                picture: Self.picture(row, icons.theme, variant)) {
                                if row.entry.isFolder { tree.toggle(row.entry.path) } else { bench.open(row.entry.path) }
                            }
                            .equatable()
                            .transition(.opacity.combined(with: .offset(y: Tree.slide)))
                        }
                    }
                    // A folder's rows come and go with it. Only the list of rows starts it.
                    .eased(Stage.Motion.panel, value: tree.rows.map(\.id))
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
        // A theme that could not be read says so once, quietly, where notices are.
        .onChange(of: icons.notice) { _, said in if let said { bench.notice = said } }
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

    /// The theme's picture of a row, nil where our own icon stands in.
    static func picture(_ row: FileRow, _ theme: IconTheme?, _ variant: IconTheme.Variant) -> URL? {
        guard let theme else { return nil }
        if row.entry.isFolder { return theme.folder(row.entry.name, open: row.isOpen, variant: variant) }
        let parent = (row.entry.path as NSString).deletingLastPathComponent
        return theme.file(row.entry.name, parent: (parent as NSString).lastPathComponent, variant: variant)
    }

    /// The agent that wrote this file last, by its name, so the tree says who is where.
    static func writer(_ row: FileRow, _ files: [String: String], _ bench: Workbench) -> String? {
        guard !row.entry.isFolder, !files.isEmpty else { return nil }
        let panes = files.filter { $0.value == row.entry.path }.keys.sorted()
        guard let pane = panes.first else { return nil }
        return bench.called(pane)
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
    /// What git says of it against the last commit.
    var git: GitMark?
    /// The agent that wrote it last.
    var writer: String?
    /// Left out by git, or kept by tools for themselves: there, and not what he works on.
    var faint = false
    /// The changes counted here are in an agent's copy of the file, not in his own.
    var inLane = false
    /// The icon theme's picture, nil for our own icon.
    var picture: URL?
    let action: () -> Void
    @State private var hover = false
    /// Lights once when a change comes, and fades.
    @State private var lit = false
    @State private var litAt = Date.distantPast
    @Environment(\.mayEase) private var mayEase

    static let dot: CGFloat = 6
    static let markGap: CGFloat = 4

    static func count(_ changes: Int) -> String { changes > 99 ? "99+" : changes > 1 ? "\(changes)" : "" }

    /// The most room the name of the agent that wrote last may take.
    static let writerMost: CGFloat = 64

    /// The room the marks take at the end of a row: the writer's name, git's letter,
    /// the count and the dot. Nothing where there is none of them.
    static func marksWidth(_ changes: Int, _ scale: CGFloat, git: GitMark? = nil, writer: String? = nil) -> CGFloat {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11 * scale, weight: .medium)
        func wide(_ text: String) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) }
        var parts: [CGFloat] = []
        if let writer { parts.append(min(wide(writer) + 2, writerMost * scale)) }
        if let git, !git.rawValue.isEmpty { parts.append(wide(git.rawValue) + 1) }
        if changes > 0 {
            let digits = count(changes)
            if !digits.isEmpty { parts.append(wide(digits)) }
            parts.append(dot)
        }
        guard !parts.isEmpty else { return 0 }
        return Tree.gap * scale + parts.reduce(0, +) + CGFloat(parts.count - 1) * markGap * scale
    }

    static func == (a: FileRowView, b: FileRowView) -> Bool { a.row == b.row && a.isShown == b.isShown && a.scale == b.scale && a.changes == b.changes && a.picture == b.picture && a.git == b.git && a.writer == b.writer && a.faint == b.faint && a.inLane == b.inLane }

    /// The quiet tone of git's letter.
    static func tone(_ mark: GitMark?) -> Color {
        switch mark {
        case .added, .untracked: Theme.color(.done)
        case .deleted: Theme.color(.failed)
        case .modified, .renamed: Color(nsColor: Theme.goldNS)
        case .ignored, nil: Theme.clear
        }
    }

    /// Who wrote here last and what git says, at the trailing side of the row.
    @ViewBuilder private var marksOfOthers: some View {
        // Who wrote here last, quietly, so a glance at the tree says who is where.
        if let writer {
            SwiftUI.Text(writer).font(Stage.tiny(scale)).foregroundStyle(Theme.accent).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: Self.writerMost * scale, alignment: .trailing).fixedSize(horizontal: true, vertical: false)
                .probe("tree-writer")
        }
        // What git says: one quiet letter. It stays when the agents' marks are gone.
        if let git, !git.rawValue.isEmpty {
            SwiftUI.Text(git.rawValue).font(Stage.tiny(scale, .medium)).foregroundStyle(Self.tone(git))
                .lineLimit(1).fixedSize().opacity(0.85)
                .probe("tree-git")
        }
    }

    /// The row as it is read out.
    private var spoken: String {
        var text = row.entry.isFolder ? "Folder \(row.entry.name), \(row.isOpen ? "open" : "closed")" : row.entry.name
        if changes > 0 { text += ", \(changes) change\(changes == 1 ? "" : "s") by agents that you have not looked at yet" }
        if let git { text += ", " + git.words }
        if let writer { text += ", \(writer) wrote here last" }
        return text
    }

    /// What the marks of the row mean, in words, where the pointer rests.
    private var hint: String {
        var parts = [row.entry.name]
        if let writer { parts.append("\(writer) wrote here last") }
        if changes > 0 {
            parts.append(inLane ? "\(changes) change\(changes == 1 ? "" : "s") in an agent's own copy of it that you have not looked at yet. Your file is as it was"
                : "\(changes) change\(changes == 1 ? "" : "s") by agents that you have not looked at yet")
        }
        if let git { parts.append(row.entry.isFolder && git == .modified ? "Something in it changed since the last commit" : git.words) }
        if faint, git == nil { parts.append("Left out by .gitignore, or kept by tools for themselves") }
        return parts.joined(separator: ". ")
    }

    var body: some View {
        let indent = Tree.indent * scale
        Button(action: action) {
            HStack(spacing: Tree.gap * scale) {
                // The folder itself says whether it is open, so there is no arrow.
                if let picture, ThemeIconCache.image(picture, side: Tree.icon * scale) != nil {
                    ThemedIconView(url: picture, scale: scale)
                } else if row.entry.isFolder {
                    FolderIconView(isOpen: row.isOpen, scale: scale)
                } else {
                    FileIconView(look: FileIcons.cached(row.entry.name), scale: scale)
                }
                SwiftUI.Text(row.entry.name).font(Stage.label(scale, isShown ? .medium : .regular))
                    .foregroundStyle(row.entry.isFolder || isShown ? Theme.text : Theme.text.opacity(0.82))
                    .opacity(faint ? Stage.absent : 1)
                    .lineLimit(1).truncationMode(.middle)
                    .layoutPriority(1)
                    .probe("file-name")
            }
            // No Spacer: it would take a gap of its own after the name.
            .frame(maxWidth: .infinity, alignment: .leading)
            // The marks take room only while there are any: a row without changes gives
            // its whole width to the name, so at large text short names are not cut
            // beside an empty space kept for a dot that is not there (UX-14).
            .padding(.trailing, Self.marksWidth(changes, scale, git: git, writer: writer))
            .overlay(alignment: .trailing) {
                // The same views always: a count that shows from two on, and the dot.
                HStack(spacing: Self.markGap * scale) {
                    marksOfOthers
                    if changes > 0 {
                        if !Self.count(changes).isEmpty {
                            SwiftUI.Text(Self.count(changes)).font(Stage.tiny(scale)).monospacedDigit().foregroundStyle(Theme.accent)
                                .lineLimit(1).fixedSize()
                        }
                        // A ring where the change is in an agent's copy and his own file is as it was.
                        ZStack {
                            Circle().fill(Theme.accent).opacity(inLane ? 0 : 1)
                            Circle().strokeBorder(Theme.accent, lineWidth: Theme.Stroke.light).opacity(inLane ? 1 : 0)
                        }
                        .frame(width: Self.dot, height: Self.dot)
                        .transition(.opacity)
                        .probe(inLane ? "tree-ring" : "tree-dot")
                    }
                }
                .eased(Stage.Motion.quick, value: changes > 0)
                .accessibilityHidden(true)
            }
            .padding(.leading, Tree.lead * scale + CGFloat(row.depth) * indent).padding(.trailing, 8)
            .frame(height: Tree.row * max(scale, 1))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Stage.Radius.tab, style: .continuous).fill(isShown ? Theme.selected : (hover ? Theme.hover : Theme.clear))
                .eased(Stage.Motion.quick, value: hover))
            .background(RoundedRectangle(cornerRadius: Stage.Radius.tab, style: .continuous).fill(Theme.accent.opacity(lit ? 0.18 : 0)))
            // One thin line for each folder the row is in, under the middle of that folder's icon.
            .background(alignment: .leading) {
                if row.depth > 0 {
                    HStack(spacing: 0) {
                        ForEach(0..<row.depth, id: \.self) { _ in
                            Tree.guide.frame(width: 1).padding(.leading, (Tree.icon * scale) / 2).frame(width: indent, alignment: .leading)
                        }
                    }
                    .padding(.leading, Tree.lead * scale)
                    .accessibilityHidden(true)
                }
            }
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
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(isShown ? [.isSelected, .isButton] : .isButton)
        // A name that is cut in its row is whole where the pointer rests, and the marks say what they mean.
        .help(hint)
    }
}
