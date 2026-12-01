import BuildCore
import SwiftUI

/// One agent over the orchestrator: its terminal, what it changed, what happened.
struct DetailView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    let row: AgentRow
    var now: Date?
    @Environment(\.textScale) private var scale
    @State private var tab = Tab.terminal
    @State private var changes: [String]?

    enum Tab: String, CaseIterable { case terminal = "Terminal", changes = "Changes", history = "History" }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
            // The card above says who it is and what it does.
            HStack(alignment: .top, spacing: Theme.unit) {
            WrapLayout(spacing: 4) {
                ForEach(Tab.allCases, id: \.self) { item in
                    Button { tab = item } label: {
                        Fit(item.rawValue, .small, color: tab == item ? Theme.text : Theme.muted)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(
                                Capsule()
                                    .fill(tab == item ? Theme.button : .clear))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(tab == item ? .isSelected : [])
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            CloseButton("Hide. The agent keeps running.") { model.dismiss(row.id) }
            }
            .padding(.leading, TerminalHost.inset - 10).padding(.trailing, Theme.unit)
            .padding(.vertical, 1.25 * Theme.unit)
            .fixedSize(horizontal: false, vertical: true)
            }
            .modifier(Tall(limit: 200))
            // The terminal stays in place under the other tabs, so leaving it
            // and coming back costs nothing.
            ZStack {
                TerminalSurface(pool: model.pool, paneID: row.id)
                    .opacity(tab == .terminal ? 1 : 0)
                    .accessibilityHidden(tab != .terminal)
                if tab == .history {
                    HistoryView(model: model, store: store, now: now, only: row.id)
                } else if tab == .changes {
                    ScrollView {
                        content.padding(1.5 * Theme.unit)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .modifier(Card()).padding(Theme.unit)
                    }
                }
            }
        }
        .task(id: tab) { if tab == .changes { changes = await Self.changes(in: row.cwd) } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(row.name), \(row.state.word)")
    }

    private var content: some View {
            VStack(alignment: .leading, spacing: 4) {
                Text("Uncommitted in \(row.place.isEmpty ? "its directory" : row.place)")
                    .font(TextStyle.small.font(scale)).foregroundStyle(Theme.muted)
                if let changes {
                    if changes.isEmpty {
                        Text("Nothing").font(TextStyle.body.font(scale)).foregroundStyle(Theme.muted)
                    }
                    ForEach(changes, id: \.self) {
                        Text(Fit.breakable($0)).font(TextStyle.mono.font(scale))
                            .foregroundStyle(Theme.text).textSelection(.enabled)
                    }
                } else {
                    Text("Reading").font(TextStyle.body.font(scale)).foregroundStyle(Theme.muted)
                }
            }
    }

    /// Files that differ from the last commit. `git` may not write anything.
    nonisolated static func changes(in cwd: String?) async -> [String] {
        guard let cwd else { return [] }
        return await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", cwd, "status", "--porcelain=v1", "-z", "--untracked-files=normal"]
            process.environment = [
                "PATH": "/usr/bin:/bin", "GIT_OPTIONAL_LOCKS": "0",
                "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
            ]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return [] }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return data.split(separator: 0).prefix(500).map {
                BuildCore.Text.clean(String(decoding: $0, as: UTF8.self))
            }
        }.value
    }
}
