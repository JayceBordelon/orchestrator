import BuildCore
import SwiftUI

/// One agent beside master: what it was asked, its terminal, what it changed.
struct DetailView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var store: SessionStore
    let row: AgentRow
    var now: Date?
    @Environment(\.textScale) private var scale
    @State private var tab = Tab.terminal
    @State private var reply = ""
    @State private var changes: [String]?

    enum Tab: String, CaseIterable { case terminal = "Terminal", prompt = "Prompt", changes = "Changes", timeline = "Timeline" }

    private var steps: [JournalEntry] { store.journal.filter { $0.paneID == row.id || $0.fromPaneID == row.id } }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
            HStack(alignment: .top, spacing: Theme.unit) {
                RowHead(row: row, now: now)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4)
                icon(model.pinned.contains(row.id) ? "pin.fill" : "pin",
                    model.pinned.contains(row.id) ? "Unpin" : "Keep beside master") {
                    model.togglePin(row.id)
                }
                icon("xmark", "Hide. The agent keeps running.") { model.dismiss(row.id) }
            }
            .padding(.leading, 1.25 * Theme.unit).padding(.trailing, Theme.unit)
            .padding(.vertical, Theme.unit)
            .frame(minHeight: 6 * Theme.unit)
            .fixedSize(horizontal: false, vertical: true)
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
            .padding(.horizontal, Theme.unit)
            .padding(.bottom, Theme.unit)
            }
            .modifier(Tall(limit: 200))
            // The terminal stays in place under the other tabs, so leaving it
            // and coming back costs nothing.
            ZStack {
                TerminalGlass()
                TerminalSurface(pool: model.pool, paneID: row.id)
                    .opacity(tab == .terminal ? 1 : 0)
                    .accessibilityHidden(tab != .terminal)
                if tab != .terminal {
                    ScrollView {
                        content.padding(1.5 * Theme.unit)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .modifier(Card()).padding(Theme.unit)
                    }
                }
            }
            footer
        }
        .task(id: tab) { if tab == .changes { changes = await Self.changes(in: row.cwd) } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(row.name), \(row.state.word)")
    }

    private func icon(_ name: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(TextStyle.glyph.font(1)).foregroundStyle(Theme.muted)
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .terminal: EmptyView()
        case .prompt:
            Text(row.prompt.map { prompt in
                prompt.split(separator: "\n", omittingEmptySubsequences: false)
                    .map { Text_clean(String($0)) }.joined(separator: "\n")
            } ?? "This server did not record the prompt.")
                .font(TextStyle.body.font(scale)).foregroundStyle(row.prompt == nil ? Theme.muted : Theme.text)
                .textSelection(.enabled)
        case .changes:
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
        case .timeline:
            if steps.isEmpty {
                Text("Nothing recorded for this agent.").font(TextStyle.body.font(scale)).foregroundStyle(Theme.muted)
            } else {
                VStack(alignment: .leading, spacing: Theme.unit) {
                    ForEach(steps) { entry in
                        Button { model.showInHistory(entry) } label: {
                            StepLine(
                                entry: entry,
                                name: entry.paneID == row.id
                                    ? nil : store.rows.first { $0.id == entry.paneID }?.name,
                                now: now)
                        }
                        .buttonStyle(.plain)
                        .onHover { if $0 { model.replay(entry) } }
                    }
                }
            }
        }
    }

    private var footer: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Theme.unit) {
                field.frame(minWidth: 160, maxWidth: .infinity)
                buttons.fixedSize()
            }
            VStack(alignment: .leading, spacing: Theme.unit) {
                field.frame(maxWidth: .infinity)
                buttons
            }
        }
        .padding(.horizontal, 1.5 * Theme.unit)
        .padding(.vertical, Theme.unit)
        .frame(minHeight: 6 * Theme.unit)
        .fixedSize(horizontal: false, vertical: true)
        .modifier(Tall(limit: 130))
    }

    private var field: some View {
        TextField("Reply to \(row.name)", text: $reply, axis: .vertical)
            // Grows with what is typed, then scrolls.
            .lineLimit(1...6)
            .textFieldStyle(.plain).font(TextStyle.body.font(scale))
            .padding(.horizontal, 1.25 * Theme.unit).padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.field, style: .continuous)
                    .fill(Theme.white.opacity(0.07)))
            .onSubmit { send() }
            .disabled(row.state == .needsYou)
    }

    private var buttons: some View {
        WrapLayout(spacing: Theme.unit) {
            Button("Send") { send() }
                .disabled(reply.isEmpty || row.state == .needsYou)
            Button("Stop") { Task { await store.interrupt(row) } }
                .help("Ends its current turn. The agent stays open.")
                .disabled(row.state != .working)
            Button("Close") { model.confirmClose = row }
                .help("Ends the agent.")
        }
        .buttonStyle(GlassButton())
    }

    private func send() {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        Task { if await store.reply(row, text: text) { reply = "" } }
    }

    private func Text_clean(_ text: String) -> String { BuildCore.Text.clean(text) }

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
