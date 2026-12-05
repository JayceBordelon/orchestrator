import AppKit
import OrchestratorCore
import SwiftUI

/// What the `/` menu shows: the commands that fit what is written, which one is
/// chosen, and the argument hint after a name that waits for its arguments.
struct SlashMenuState: Equatable {
    var items: [SlashCommand] = []
    var selected = 0
    /// The menu is shown (a `/` name is being written and something fits).
    var open = false
    /// The hint drawn after "/name " in the field, while no argument is written.
    var hint: String?
    /// Escape closed the menu for this text: it opens again when the text changes.
    var closedFor: String?
    /// The letters the items were filtered by.
    var query: String?

    var chosen: SlashCommand? { items.indices.contains(selected) ? items[selected] : nil }
}

/// The skills and commands of the orchestrator. With the stream host, the list
/// Claude Code gave it (`master-commands.json`). Without one, the skill folders.
/// Read again whenever the menu opens and the file or folders changed.
@MainActor
final class SlashCatalog {
    private(set) var commands: [SlashCommand] = []
    private var hostRead: (url: URL, changed: Date)?
    private var scanned: (key: String, at: Date)?
    private var scanning = false
    var onChange: () -> Void = {}

    /// Claude Code's own commands that work typed in its terminal too, offered when
    /// no host says what this session has.
    static let terminalBuiltins: [SlashCommand] = [
        SlashCommand(name: "clear", description: "Start a new session with empty context", argumentHint: "", kind: .command, source: .builtin),
        SlashCommand(name: "compact", description: "Free up context by summarizing the conversation so far", argumentHint: "<optional custom summarization instructions>", kind: .command, source: .builtin),
        SlashCommand(name: "context", description: "Show current context usage", kind: .command, source: .builtin),
        SlashCommand(name: "init", description: "Initialize a new CLAUDE.md file with codebase documentation", kind: .command, source: .builtin),
        SlashCommand(name: "model", description: "Set the AI model for Claude Code", argumentHint: "<model>", kind: .command, source: .builtin),
        SlashCommand(name: "usage", description: "Show session cost, plan usage, and what's contributing to your limits", aliases: ["cost"], kind: .command, source: .builtin),
    ]

    /// Fixed commands, for tests and pictures.
    func show(_ fixed: [SlashCommand]) {
        commands = fixed
        hostRead = (URL(fileURLWithPath: "/fixed"), .distantFuture)
    }

    func refresh(hostFile: URL, hosted _: Bool, home: ClaudeHome?, cwd: String?) {
        if hostRead?.url.path == "/fixed" { return }
        // The host removes its file when it ends, so a file means a host runs. Whether
        // the live file says so yet does not matter: that is known only later.
        if let changed = Self.changed(hostFile) {
            guard hostRead?.url != hostFile || hostRead?.changed != changed else { return }
            if let read = SlashCommands.read(hostFile), !read.isEmpty {
                hostRead = (hostFile, changed)
                commands = read
                onChange()
                return
            }
        }
        hostRead = nil
        guard let home else { return }
        let key = "\(home.home.path)\n\(cwd ?? "")"
        // Folders are read off the main thread, at most every 5 s for the same place.
        if let scanned, scanned.key == key, Date().timeIntervalSince(scanned.at) < 5 { return }
        guard !scanning else { return }
        scanning = true
        Task.detached(priority: .userInitiated) {
            let found = SkillFolders.scan(home: home, cwd: cwd)
            await MainActor.run {
                self.scanning = false
                self.scanned = (key, Date())
                var all = found
                for builtin in Self.terminalBuiltins where !all.contains(where: { $0.name == builtin.name }) { all.append(builtin) }
                if all != self.commands {
                    self.commands = all
                    self.onChange()
                }
            }
        }
    }

    private static func changed(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }
}

extension AppModel {
    static let recentKey = "slashRecent"

    var recentCommands: RecentCommands {
        get { RecentCommands(defaults.stringArray(forKey: Self.recentKey) ?? []) }
        set { defaults.set(newValue.names, forKey: Self.recentKey) }
    }

    /// The file the orchestrator's stream host writes its commands to.
    var commandsFile: URL {
        store.location.directory.appendingPathComponent(SlashCommands.file(forLive: store.scope.liveFile))
    }

    /// Reads the list again where it may have changed, and filters it for the draft.
    func updateSlash() {
        let query = SlashCommands.query(draft)
        if query != nil, !slash.open {
            catalog.onChange = { [weak self] in self?.filterSlash() }
            let master = store.master
            catalog.refresh(hostFile: commandsFile, hosted: masterHosted, home: store.claudeHome, cwd: master?.cwd ?? master?.foregroundCwd)
        }
        filterSlash()
    }

    func filterSlash() {
        var next = slash
        if next.closedFor != nil, next.closedFor != draft { next.closedFor = nil }
        if let query = SlashCommands.query(draft), next.closedFor == nil, !store.location.isWatched {
            let items = SlashCommands.rank(query, catalog.commands, recent: recentCommands.names)
            let kept = slash.chosen.flatMap { chosen in items.firstIndex(of: chosen) }
            next.items = items
            // The same command stays chosen while it still fits, else the best one.
            next.selected = query == slash.query ? (kept ?? 0) : 0
            next.query = query
            next.open = !items.isEmpty
        } else {
            next.query = nil
            next.items = []
            next.open = false
            next.selected = 0
        }
        next.hint = SlashCommands.pendingHint(draft, catalog.commands)
        if next != slash { slash = next }
        messageText?.needsDisplay = true
    }

    /// Arrow keys in the menu, wrapping at the ends.
    func moveSlash(_ step: Int) {
        guard slash.open, !slash.items.isEmpty else { return }
        slash.selected = (slash.selected + step + slash.items.count) % slash.items.count
    }

    func selectSlash(_ command: SlashCommand) {
        guard let at = slash.items.firstIndex(of: command), at != slash.selected else { return }
        slash.selected = at
    }

    /// Escape: the menu closes, what is written stays.
    func closeSlash() {
        slash.closedFor = draft
        filterSlash()
    }

    /// Tab puts the chosen name in the field with a space for its arguments. Enter
    /// (and a click) does the same for a command that takes arguments, and runs one
    /// that takes none, as Claude Code does.
    func acceptSlash(_ command: SlashCommand? = nil, run: Bool) {
        guard let command = command ?? slash.chosen else { return }
        let takesArguments = !command.argumentHint.isEmpty
        if run && !takesArguments {
            messageText?.put("/\(command.name)", replacing: true)
            draft = "/\(command.name)"
            sendMessage()
        } else {
            messageText?.put("/\(command.name) ", replacing: true)
            draft = "/\(command.name) "
        }
        focusMessage()
    }

    /// A command sent is the most recent one, for the menu's order.
    func noteCommandSent(_ text: String) {
        if catalog.commands.isEmpty {
            let master = store.master
            catalog.refresh(hostFile: commandsFile, hosted: masterHosted, home: store.claudeHome, cwd: master?.cwd ?? master?.foregroundCwd)
        }
        guard let run = SlashCommands.invocation(Outgoing(text).text), SlashCommands.find(run.name, in: catalog.commands) != nil else { return }
        var recent = recentCommands
        recent.used(SlashCommands.find(run.name, in: catalog.commands)?.name ?? run.name)
        recentCommands = recent
    }
}

/// The menu over the entry box, as Claude Code's under its prompt: name, argument
/// hint, description and where it comes from. Arrows, Tab, Return, the mouse, Escape.
struct SlashMenuView: View {
    @ObservedObject var model: AppModel
    @Environment(\.textScale) private var scale
    @State private var hover: String?

    static let rows = 8

    var body: some View {
        let state = model.slash
        ScrollViewReader { reader in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(state.items.enumerated()), id: \.element.id) { index, command in
                        SlashRow(command: command, chosen: index == state.selected)
                            .id(command.id)
                            .contentShape(Rectangle())
                            .onHover { inside in
                                if inside { model.selectSlash(command) }
                            }
                            .onTapGesture { model.acceptSlash(command, run: true) }
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(index == state.selected ? [.isButton, .isSelected] : .isButton)
                            .accessibilityAction { model.acceptSlash(command, run: true) }
                    }
                }
                .padding(6)
            }
            .scrollIndicators(.automatic)
            .frame(height: height(state.items.count))
            .onChange(of: state.chosen?.id) { _, id in
                if let id { reader.scrollTo(id) }
            }
        }
        .background(RoundedRectangle(cornerRadius: Crew.Radius.card, style: .continuous).fill(Crew.card))
        .overlay(RoundedRectangle(cornerRadius: Crew.Radius.card, style: .continuous).strokeBorder(Theme.line, lineWidth: Crew.hair))
        .shadow(color: Theme.black.opacity(0.08), radius: 16, y: 6)
        .probe("slash-menu")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Skills and commands")
    }

    private func height(_ count: Int) -> CGFloat {
        CGFloat(min(count, Self.rows)) * SlashRow.height(scale) + CGFloat(min(count, Self.rows) - 1) + 12
    }
}

struct SlashRow: View {
    let command: SlashCommand
    let chosen: Bool
    @Environment(\.textScale) private var scale

    static func height(_ scale: CGFloat) -> CGFloat { (40 * scale).rounded() }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: command.kind == .skill ? "sparkle" : "chevron.right")
                .font(Crew.font(10, scale, .semibold))
                .foregroundStyle(chosen ? Theme.accent : Theme.muted)
                .frame(width: 14 * scale)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    SwiftUI.Text("/" + command.name).font(Crew.font(13, scale, .medium)).foregroundStyle(Theme.text)
                        .lineLimit(1)
                    if !command.argumentHint.isEmpty {
                        SwiftUI.Text(command.argumentHint).font(Crew.font(12, scale)).foregroundStyle(Theme.muted)
                            .lineLimit(1).truncationMode(.tail)
                    }
                }
                if !command.description.isEmpty {
                    SwiftUI.Text(command.description).font(Crew.font(12, scale)).foregroundStyle(Theme.muted)
                        .lineLimit(1).truncationMode(.tail)
                }
            }
            Spacer(minLength: 8)
            if !command.source.label.isEmpty {
                SwiftUI.Text(command.source.label).font(Crew.tiny(scale)).foregroundStyle(Theme.muted)
                    .lineLimit(1).fixedSize()
            }
        }
        .padding(.horizontal, 10)
        .frame(height: Self.height(scale))
        .background(RoundedRectangle(cornerRadius: Crew.Radius.row, style: .continuous).fill(chosen ? Theme.selected : .clear))
        .help(command.description)
    }
}

/// A skill or command the person ran, in the conversation: its name and arguments in
/// one quiet line, and what a command of Claude Code's own printed under it. What a
/// skill answers follows as the orchestrator's reply.
struct CommandRunView: View {
    let text: String
    var output: String?
    var pending = false
    @Environment(\.textScale) private var scale
    @State private var open = false
    @Environment(\.mayEase) private var mayEase

    /// Output longer than this many lines is folded, with a line to open it.
    static let foldLines = 10

    var body: some View {
        let run = SlashCommands.invocation(text) ?? (name: String(text.dropFirst()), args: "")
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "sparkle").font(Crew.font(10, scale, .semibold)).foregroundStyle(Theme.muted)
                SwiftUI.Text("/" + run.name).font(Crew.font(14, scale, .medium)).foregroundStyle(Theme.text)
                if !run.args.isEmpty {
                    SwiftUI.Text(run.args).font(Crew.font(14, scale)).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .textSelection(.enabled)
            if let output, !output.isEmpty {
                let lines = output.split(separator: "\n", omittingEmptySubsequences: false).count
                if lines <= Self.foldLines || open {
                    MarkdownText(text: output, color: Theme.muted).equatable().padding(.leading, 18 * scale)
                }
                if lines > Self.foldLines {
                    Button { withAnimation(Stage.Motion.ease(Stage.Motion.quick, reduced: !mayEase)) { open.toggle() } } label: {
                        HStack(spacing: 6) {
                            Image(systemName: open ? "chevron.down" : "chevron.right").font(Crew.font(9, 1, .semibold))
                            SwiftUI.Text(open ? "Hide output" : "Show output, \(lines) lines").font(Crew.small(scale))
                        }
                        .foregroundStyle(Theme.muted)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, 18 * scale)
                }
            }
        }
        .opacity(pending ? 0.6 : 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Ran /\(run.name)" + (run.args.isEmpty ? "" : " " + run.args))
    }
}
