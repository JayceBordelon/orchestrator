import OrchestratorCore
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
    @State private var wasRead = false

    enum Tab: String, CaseIterable { case terminal = "Terminal", assignments = "Assignments", changes = "Changes", history = "History" }

    private var tabs: [Tab] { Tab.allCases.filter { $0 != .assignments || row.progress?.assignments.isEmpty == false } }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
            // The card above says who it is and what it does.
            HStack(alignment: .top, spacing: Theme.unit) {
            WrapLayout(spacing: 4) {
                ForEach(tabs, id: \.self) { item in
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
                if tab == .terminal { LostView(model: model, pane: row.id) }
                if tab == .history {
                    HistoryView(model: model, store: store, now: now, only: row.id)
                } else if tab == .assignments, let progress = row.progress {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(progress.assignments.enumerated()), id: \.offset) { _, item in
                                HStack(alignment: .firstTextBaseline, spacing: Theme.unit) {
                                    Circle().fill(Self.tone(item.state)).frame(width: 8, height: 8).accessibilityHidden(true)
                                    Fit(item.text, color: item.state == .done ? Theme.muted : Theme.text)
                                    Spacer(minLength: 0)
                                }
                                .accessibilityElement(children: .combine)
                                .accessibilityValue(Self.said(item.state))
                            }
                        }
                        .padding(1.5 * Theme.unit).frame(maxWidth: .infinity, alignment: .leading)
                        .modifier(Card()).padding(Theme.unit)
                    }
                } else if tab == .changes {
                    ScrollView {
                        content.padding(1.5 * Theme.unit)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .modifier(Card()).padding(Theme.unit)
                    }
                }
            }
        }
        .task(id: tab) { if tab == .changes { changes = await Self.changes(in: row.cwd); wasRead = true } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(row.name), \(row.state.word)")
    }

    static func tone(_ step: AgentProgress.Step) -> Color {
        switch step {
        case .done: Theme.color(.done)
        case .current: Theme.color(.working)
        case .blocked: Theme.color(.needsYou)
        case .open, .unknown: Theme.button
        }
    }

    static func said(_ step: AgentProgress.Step) -> String {
        switch step {
        case .done: "done"
        case .current: "now"
        case .blocked: "needs you"
        case .open, .unknown: "open"
        }
    }

    private var content: some View {
            VStack(alignment: .leading, spacing: 4) {
                Text("Uncommitted in \(row.place.isEmpty ? "its directory" : row.place)")
                    .font(TextStyle.small.font(scale)).foregroundStyle(Theme.muted)
                if let changes {
                    if changes.isEmpty {
                        Text("Nothing").font(TextStyle.body.font(scale)).foregroundStyle(Theme.muted)
                    }
                    ForEach(Array(changes.enumerated()), id: \.offset) { _, line in
                        Text(Fit.breakable(line)).font(TextStyle.mono.font(scale))
                            .foregroundStyle(Theme.text).textSelection(.enabled)
                    }
                } else if wasRead {
                    Text("Not a repository, or it could not be read").font(TextStyle.body.font(scale)).foregroundStyle(Theme.muted)
                } else {
                    Text("Reading").font(TextStyle.body.font(scale)).foregroundStyle(Theme.muted)
                }
            }
    }

    /// Files that differ from the last commit. `git` may not write anything, and no
    /// command a repository names for itself may run.
    nonisolated static func changes(in cwd: String?) async -> [String]? {
        guard let cwd else { return [] }
        return await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = [
                "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "-C", cwd, "status", "--porcelain=v1", "-z",
                "--untracked-files=normal", "--ignore-submodules=all",
            ]
            process.environment = [
                "PATH": "/usr/bin:/bin", "GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0",
                "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
            ]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            // A folder on a disk that does not answer is not waited for.
            let end = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: end)
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            end.cancel()
            return process.terminationStatus == 0 ? listed(data) : nil
        }.value
    }

    /// A rename is one line: where it is now, and where it was.
    nonisolated static func listed(_ data: Data) -> [String] {
        var parts = data.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }[...], lines: [String] = []
        while let part = parts.popFirst(), lines.count < 500 {
            if part.hasPrefix("R") || part.hasPrefix("C") || part.dropFirst().hasPrefix("R"), let from = parts.popFirst() {
                lines.append(OrchestratorCore.Text.clean("\(part), was \(from)"))
            } else {
                lines.append(OrchestratorCore.Text.clean(part))
            }
        }
        return lines
    }
}
