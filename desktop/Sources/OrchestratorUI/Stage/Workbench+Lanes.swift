import Combine
import OrchestratorCore
import SwiftUI

/// One checkout's copy of the file in front: his own, or a lane's.
struct FileCopy: Equatable, Identifiable {
    /// The file's own path in that checkout.
    var id: String
    /// "Your checkout", or the agents whose lane it is.
    var label: String
    var isMine: Bool
    /// The one that is shown now.
    var isShown: Bool
    /// False where that checkout has no such file.
    var isThere: Bool
}

/// Lanes in the stage. Agents write in worktrees of their own, so their edits are
/// not in the folder that is open. A lane's folder is watched like the project's,
/// and a lane's file is a tab by its own path: what is shown and what he types
/// there is exactly the file the agent writes. Nothing is copied between checkouts.
extension Workbench {
    static let mine = "Your checkout"

    /// The lanes are other ones: other folders are watched, and what is marked and
    /// named by lane is told anew.
    func lanesChanged() {
        watcher?.also(lanes.roots)
        if laneBag.isEmpty {
            // Published values come before they are set, so each is used as given.
            // What is drawn of the unseen changes says when they changed.
            live.$shown.sink { [weak self] _ in
                // The counts themselves are set before what is drawn of them.
                guard let self else { return }
                self.mark(self.unseen)
            }.store(in: &laneBag)
            $active.combineLatest($tabs).sink { [weak self] active, tabs in self?.name(active: active, tabs: tabs) }.store(in: &laneBag)
        } else {
            mark(unseen)
            name(active: active, tabs: tabs)
        }
    }

    /// Something changed on disk. Where it is a copy of the file in front that came
    /// or went, the choice under the tabs is told anew.
    func lanesHeard(_ batch: DiskBatch) {
        guard !copies.isEmpty else { return }
        let ids = Set(copies.map(\.id))
        if batch.changes.contains(where: { ids.contains($0.path) }) { name(active: active, tabs: tabs) }
    }

    /// What the tree marks: with lanes, a change in a lane's copy counts on the
    /// project's own file. Without lanes it is `unseen` itself and nothing is kept twice.
    var marks: [String: Int] { lanes.lanes.isEmpty ? unseen : laneMarks }

    private func mark(_ unseen: [String: Int]) {
        var out: [String: Int] = [:]
        if !lanes.lanes.isEmpty {
            for (path, count) in unseen { out[lanes.place(of: path)?.projectPath ?? path, default: 0] += count }
        }
        if out != laneMarks { laneMarks = out }
    }

    private func name(active: String?, tabs: [StageTab]) {
        var labels: [String: String] = [:]
        if !lanes.lanes.isEmpty {
            for tab in tabs {
                if let place = lanes.place(of: tab.id), !place.lanes.isEmpty { labels[tab.id] = Self.label(place.lanes) + "'s copy" }
            }
        }
        if labels != laneLabels { laneLabels = labels }
        let found = Self.copies(of: active, in: lanes)
        if found != copies { copies = found }
    }

    /// The agents of one checkout as they are said: "scout", "scout and fixer".
    static func label(_ lanes: [Lane]) -> String {
        let names = lanes.map { Masked.seen($0.agent) }
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        case 2: return names[0] + " and " + names[1]
        default: return names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        }
    }

    /// His own copy first, then each lane's checkout once, in the order of the lanes.
    /// None for a file that is in no checkout of the project, and none without lanes.
    static func copies(of path: String?, in lanes: LaneSet, isThere: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [FileCopy] {
        guard let path, !lanes.lanes.isEmpty, let place = lanes.place(of: path) else { return [] }
        let shownRoot = place.lanes.first?.root
        var out = [FileCopy(id: place.projectPath, label: mine, isMine: true, isShown: shownRoot == nil, isThere: isThere(place.projectPath))]
        var seen = Set<String>()
        for lane in lanes.lanes where seen.insert(lane.root).inserted {
            guard let copy = lanes.path(of: place.projectPath, in: lane) else { continue }
            let sharing = lanes.lanes.filter { $0.root == lane.root }
            out.append(FileCopy(id: copy, label: label(sharing), isMine: false, isShown: lane.root == shownRoot, isThere: isThere(copy)))
        }
        return out
    }

    /// An agent turned to another file. The log says who writes where, and in whose
    /// copy, so what the window knew can be told from outside it.
    func noteWriter(_ pane: String, _ edit: Edit) {
        let lane = lanes.place(of: edit.path).flatMap { $0.lanes.isEmpty ? nil : Self.label($0.lanes) + "'s copy" }
        Log.shared.info("\(nameOf(pane) ?? pane) is writing in \(project.relative(edit.path))\(lane.map { " (\($0))" } ?? "")")
    }

    /// The project's own path of the file in front, also while a lane's copy of it is
    /// shown, so the tree marks the row he is in.
    var frontInProject: String? { copies.first(where: \.isMine)?.id ?? active }

    /// Shows another checkout's copy of the file in front.
    func show(_ copy: FileCopy) {
        guard copy.isThere, !copy.isShown else { return }
        open(copy.id)
    }

    /// The next copy of the file in front, round and round. For a key.
    func stepCopy(_ by: Int = 1) {
        let there = copies.filter { $0.isThere || $0.isShown }
        guard there.count > 1, let at = there.firstIndex(where: \.isShown) else { return }
        show(there[(at + by + there.count) % there.count])
    }
}

/// Whose copy a tab is, small beside its name.
struct LaneChip: View {
    let text: String
    @Environment(\.textScale) private var scale

    var body: some View {
        // Quiet: it names a place, it does not ask for anything.
        SwiftUI.Text(text).font(Stage.tiny(scale)).foregroundStyle(Theme.muted)
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: Stage.Radius.tag, style: .continuous).fill(Theme.hover))
            .probe("lane-chip")
            .accessibilityHidden(true)
    }
}

/// Under the tabs while agents work in checkouts of their own: whose copy of the
/// file in front is shown, and a click away the others. It has its height for as
/// long as there are lanes, so the editor does not move when another file comes.
struct LaneSwitcher: View {
    @ObservedObject var bench: Workbench
    @Environment(\.textScale) private var scale

    var body: some View {
        if !bench.lanes.lanes.isEmpty {
            HStack(spacing: 2) {
                if bench.copies.isEmpty {
                    SwiftUI.Text(bench.active == nil ? "Agents work in copies of their own. Open a file to see theirs." : "This file is in no agent's copy.")
                        .font(Stage.tiny(scale)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.tail)
                        .padding(.horizontal, 8)
                        .probe("lane-word")
                } else {
                    ForEach(bench.copies) { copy in LaneChoice(copy: copy, scale: scale) { bench.show(copy) } }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(height: Stage.lanes * max(scale, 1))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Stage.chrome)
            .overlay(alignment: .bottom) { Hairline() }
            .probe("lanes")
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Whose copy of this file is shown")
        }
    }
}

struct LaneChoice: View {
    let copy: FileCopy
    let scale: CGFloat
    let action: () -> Void
    @State private var hover = false

    private var hint: String {
        if copy.isShown { return copy.isMine ? "Your own file is shown" : "\(copy.label)'s copy is shown. What you type here is written to it" }
        if !copy.isThere { return copy.isMine ? "Your checkout has no such file" : "\(copy.label)'s copy has no such file" }
        return copy.isMine ? "Show your own file" : "Show \(copy.label)'s copy of this file"
    }

    var body: some View {
        Button(action: action) {
            SwiftUI.Text(copy.label).font(Stage.tiny(scale, copy.isShown ? .semibold : .regular))
                .foregroundStyle(copy.isShown ? Theme.text : Theme.muted)
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: Stage.tabMost * scale)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 8).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: Stage.Radius.row, style: .continuous).fill(copy.isShown ? Theme.selected : (hover && copy.isThere ? Theme.hover : Theme.clear)))
                .opacity(copy.isThere || copy.isShown ? 1 : Stage.absent)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Not disabled, which would dim the one that is shown: it just takes no click.
        .allowsHitTesting(copy.isThere && !copy.isShown)
        .onHover { hover = $0 }
        .help(hint)
        .probe("lane")
        .accessibilityLabel(copy.label)
        .accessibilityHint(hint)
        .accessibilityAddTraits(copy.isShown ? [.isSelected, .isButton] : .isButton)
    }
}
