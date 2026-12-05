import Foundation

/// One skill or slash command the orchestrator's Claude Code offers, as the `/` menu
/// shows it. The stream host writes them (`src/stream_master/commands.rs`), and
/// without a host they are read from the skill folders (`SkillFolders`).
public struct SlashCommand: Equatable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Sendable { case skill, command }

    public enum Source: Equatable, Hashable, Sendable {
        /// Claude Code's own, built in or bundled.
        case builtin
        /// `~/.claude/skills` and `~/.claude/commands`.
        case user
        /// `.claude/skills` and `.claude/commands` of the orchestrator's folder.
        case project
        case plugin(String)
        /// A prompt of an MCP server.
        case mcp
        case other

        /// The word the menu shows at the end of the row.
        public var label: String {
            switch self {
            case .builtin: return "Claude Code"
            case .user: return "Personal"
            case .project: return "Project"
            case let .plugin(name): return name
            case .mcp: return "MCP"
            case .other: return ""
            }
        }
    }

    public var name: String
    public var description: String
    public var argumentHint: String
    public var aliases: [String]
    public var kind: Kind
    public var source: Source
    public var id: String { name }

    public init(name: String, description: String = "", argumentHint: String = "", aliases: [String] = [], kind: Kind = .skill, source: Source = .other) {
        self.name = name
        self.description = description
        self.argumentHint = argumentHint
        self.aliases = aliases
        self.kind = kind
        self.source = source
    }
}

public enum SlashCommands {
    /// The file the stream host writes beside its live file, as `commands_file` names it.
    public static func file(forLive live: String) -> String {
        live.replacingOccurrences(of: "master-live", with: "master-commands").replacingOccurrences(of: ".jsonl", with: ".json")
    }

    /// The commands of the host's file. Nil when there is none or it can not be read.
    public static func read(_ url: URL) -> [SlashCommand]? {
        guard let data = try? Data(contentsOf: url), data.count < 4 << 20 else { return nil }
        return parse(data)
    }

    public static func parse(_ data: Data) -> [SlashCommand]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            object["version"] as? Int == 1, let list = object["commands"] as? [[String: Any]]
        else { return nil }
        var seen = Set<String>()
        return list.compactMap { entry in
            guard let name = entry["name"] as? String, valid(name), seen.insert(name).inserted else { return nil }
            let source: SlashCommand.Source = switch entry["source"] as? String {
            case "builtin": .builtin
            case "user": .user
            case "project": .project
            case "plugin": .plugin(Text.clean(entry["plugin"] as? String ?? name.split(separator: ":").first.map(String.init) ?? ""))
            case "mcp": .mcp
            default: .other
            }
            return SlashCommand(
                name: name,
                description: Text.clean(entry["description"] as? String ?? ""),
                argumentHint: Text.clean(entry["argument_hint"] as? String ?? ""),
                aliases: (entry["aliases"] as? [String] ?? []).filter(valid),
                kind: entry["kind"] as? String == "command" ? .command : .skill,
                source: source)
        }
    }

    /// A name Claude Code can run: letters, digits and `-_:.`, never a space or a slash.
    public static func valid(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 200 && name.unicodeScalars.allSatisfy {
            ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || "-_:.".unicodeScalars.contains($0)
        }
    }

    /// What the menu filters by while the person writes a command's name: the letters
    /// after a `/` at the very start, before any space. Nil when no menu is wanted.
    public static func query(_ draft: String) -> String? {
        guard draft.hasPrefix("/") else { return nil }
        let rest = draft.dropFirst()
        guard !rest.contains(where: { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "/" }) else { return nil }
        return String(rest)
    }

    /// The command a message runs and its arguments, as Claude Code reads it.
    public static func invocation(_ text: String) -> (name: String, args: String)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }
        let body = trimmed.dropFirst()
        let end = body.firstIndex { $0 == " " || $0 == "\n" || $0 == "\t" } ?? body.endIndex
        let name = String(body[..<end])
        guard valid(name) else { return nil }
        return (name, body[end...].trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The command a name or one of its aliases stands for.
    public static func find(_ name: String, in commands: [SlashCommand]) -> SlashCommand? {
        commands.first { $0.name == name } ?? commands.first { $0.aliases.contains(name) }
    }

    /// The menu in order. With nothing written, those used last come first, then the
    /// person's and the project's own, Claude Code's, plugins and the rest, each by
    /// name. With letters, a name that starts with them first, then one with them in
    /// order, then a description that holds them. Recent use breaks a tie.
    public static func rank(_ query: String, _ commands: [SlashCommand], recent: [String] = [], limit: Int = 200) -> [SlashCommand] {
        let used = Dictionary(recent.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let wanted = query.lowercased()
        guard !wanted.isEmpty else {
            func group(_ command: SlashCommand) -> Int {
                switch command.source {
                case .project: return 0
                case .user: return 1
                case .builtin: return 2
                case .plugin: return 3
                case .mcp: return 5
                case .other: return 4
                }
            }
            return Array(commands.sorted { a, b in
                switch (used[a.name], used[b.name]) {
                case let (x?, y?): return x < y
                case (.some, nil): return true
                case (nil, .some): return false
                case (nil, nil): return group(a) != group(b) ? group(a) < group(b) : a.name < b.name
                }
            }.prefix(limit))
        }
        let letters = Array(wanted.utf8).filter { $0 != 0x20 }
        var scored: [(SlashCommand, Int)] = []
        for command in commands {
            let name = command.name.lowercased()
            let short = name.split(separator: ":").last.map(String.init) ?? name
            var score: Int?
            if name.hasPrefix(wanted) || short.hasPrefix(wanted) {
                score = 3000 - name.count
            } else if command.aliases.contains(where: { $0.lowercased().hasPrefix(wanted) }) {
                score = 2500 - name.count
            } else if let fuzzy = Fuzzy.score(letters, Array(name.utf8)) {
                score = 1000 + fuzzy
            } else if wanted.count >= 3, command.description.lowercased().contains(wanted) {
                score = 100
            }
            guard var found = score else { continue }
            if let at = used[command.name] { found += max(0, 60 - at) }
            scored.append((command, found))
        }
        scored.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.name < $1.0.name }
        return Array(scored.prefix(limit).map(\.0))
    }

    /// What the field shows after a command's name while no argument is written yet:
    /// its argument hint, when the draft is the name and one space.
    public static func pendingHint(_ draft: String, _ commands: [SlashCommand]) -> String? {
        guard let found = invocation(draft), found.args.isEmpty, draft.hasSuffix(" "), !draft.hasSuffix("  "),
            let command = find(found.name, in: commands), !command.argumentHint.isEmpty
        else { return nil }
        return command.argumentHint
    }
}

/// The names used last, newest first, kept by the app.
public struct RecentCommands: Equatable, Sendable {
    public private(set) var names: [String]
    public static let most = 12

    public init(_ names: [String] = []) { self.names = Array(names.filter(SlashCommands.valid).prefix(Self.most)) }

    public mutating func used(_ name: String) {
        guard SlashCommands.valid(name) else { return }
        names.removeAll { $0 == name }
        names.insert(name, at: 0)
        if names.count > Self.most { names.removeLast(names.count - Self.most) }
    }
}

/// The skills and commands that are in folders, for an orchestrator without the
/// stream host (Claude Code in a terminal), which says nothing of its own.
public enum SkillFolders {
    /// The person's, the project's (its folder and those above it up to the home),
    /// and each enabled plugin's, as Claude Code finds them.
    public static func scan(home: ClaudeHome, cwd: String?) -> [SlashCommand] {
        var out: [SlashCommand] = []
        var seen = Set<String>()
        func add(_ found: [SlashCommand]) {
            for command in found where seen.insert(command.name).inserted { out.append(command) }
        }
        if let cwd {
            var folder = URL(fileURLWithPath: cwd).standardizedFileURL
            let top = home.home.standardizedFileURL.path
            for _ in 0..<12 {
                let claude = folder.appendingPathComponent(".claude")
                if folder.path != top {
                    add(skills(in: claude.appendingPathComponent("skills"), source: .project))
                    add(commands(in: claude.appendingPathComponent("commands"), source: .project))
                }
                let parent = folder.deletingLastPathComponent()
                if parent.path == folder.path || folder.path == top { break }
                folder = parent
            }
        }
        add(skills(in: home.folder.appendingPathComponent("skills"), source: .user))
        add(commands(in: home.folder.appendingPathComponent("commands"), source: .user))
        for (plugin, root) in plugins(home) {
            add(skills(in: root.appendingPathComponent("skills"), source: .plugin(plugin)).map { prefixed($0, plugin) })
            add(commands(in: root.appendingPathComponent("commands"), source: .plugin(plugin)).map { prefixed($0, plugin) })
        }
        return out
    }

    private static func prefixed(_ command: SlashCommand, _ plugin: String) -> SlashCommand {
        var named = command
        named.name = "\(plugin):\(command.name)"
        return named
    }

    /// `<folder>/<name>/SKILL.md`, named by its front matter or its folder.
    static func skills(in folder: URL, source: SlashCommand.Source) -> [SlashCommand] {
        ClaudeHome.names(in: folder, most: 500).sorted().compactMap { entry in
            let file = folder.appendingPathComponent(entry).appendingPathComponent("SKILL.md")
            guard let text = small(file) else { return nil }
            let front = FrontMatter(text)
            if front.values["user-invocable"] == "false" { return nil }
            let name = front.values["name"].flatMap { SlashCommands.valid($0) ? $0 : nil } ?? entry
            guard SlashCommands.valid(name) else { return nil }
            return SlashCommand(name: name, description: Text.clean(front.values["description"] ?? ""),
                argumentHint: Text.clean(front.values["argument-hint"] ?? ""), kind: .skill, source: source)
        }
    }

    /// `<folder>/<name>.md`, and `<folder>/<sub>/<name>.md` as `sub:name`.
    static func commands(in folder: URL, source: SlashCommand.Source) -> [SlashCommand] {
        var out: [SlashCommand] = []
        for entry in ClaudeHome.names(in: folder, most: 500).sorted() {
            let url = folder.appendingPathComponent(entry)
            if entry.hasSuffix(".md") {
                if let found = command(url, name: String(entry.dropLast(3)), source: source) { out.append(found) }
            } else if ClaudeHome.isFolder(url) {
                for inner in ClaudeHome.names(in: url, most: 200).sorted() where inner.hasSuffix(".md") {
                    if let found = command(url.appendingPathComponent(inner), name: "\(entry):\(inner.dropLast(3))", source: source) { out.append(found) }
                }
            }
        }
        return out
    }

    private static func command(_ url: URL, name: String, source: SlashCommand.Source) -> SlashCommand? {
        guard SlashCommands.valid(name), let text = small(url) else { return nil }
        let front = FrontMatter(text)
        var description = front.values["description"] ?? ""
        if description.isEmpty {
            description = front.body.split(separator: "\n").first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map(String.init) ?? ""
        }
        return SlashCommand(name: name, description: Text.clean(String(description.prefix(300))),
            argumentHint: Text.clean(front.values["argument-hint"] ?? ""), kind: .command, source: source)
    }

    /// The enabled plugins and their folders, from Claude Code's own lists.
    static func plugins(_ home: ClaudeHome) -> [(String, URL)] {
        let listed = home.folder.appendingPathComponent("plugins/installed_plugins.json")
        guard let data = try? Data(contentsOf: listed),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let plugins = object["plugins"] as? [String: Any]
        else { return [] }
        let enabled = home.readSettings()?["enabledPlugins"] as? [String: Bool] ?? [:]
        var out: [(String, URL)] = []
        for key in plugins.keys.sorted() where enabled[key] != false {
            let installs = plugins[key] as? [[String: Any]] ?? []
            guard let path = installs.first?["installPath"] as? String else { continue }
            let name = String(key.split(separator: "@").first ?? Substring(key))
            out.append((name, URL(fileURLWithPath: path)))
        }
        return out
    }

    private static func small(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 64 << 10) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
