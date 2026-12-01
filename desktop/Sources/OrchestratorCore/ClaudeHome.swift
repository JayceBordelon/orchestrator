import Foundation

/// Where Claude Code keeps what it knows, in one home.
public struct ClaudeHome: Equatable, Sendable {
    public let home: URL
    public var folder: URL { home.appendingPathComponent(".claude") }
    public var settings: URL { folder.appendingPathComponent("settings.json") }
    public var projects: URL { folder.appendingPathComponent("projects") }

    public init(home: URL) { self.home = home }

    /// The person's own. A test run names a copy, or has nothing at all.
    public static func forThisRun(environment: [String: String], isTest: Bool, home: URL) -> ClaudeHome {
        guard isTest else { return ClaudeHome(home: home) }
        let copy = environment["ORCHESTRATOR_RT_DESKTOP_HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil }
        let place = URL(fileURLWithPath: copy ?? "/nonexistent")
        // A copy is never the home itself, under whatever name.
        let same = place.resolvingSymlinksInPath().path == home.resolvingSymlinksInPath().path
        return ClaudeHome(home: same ? URL(fileURLWithPath: "/nonexistent") : place)
    }

    /// The name of a project's folder: its path, every other sign a dash.
    public static func folderName(_ cwd: String) -> String {
        String(cwd.unicodeScalars.map { scalar -> Character in
            let plain = scalar.isASCII && (("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar))
            return plain ? Character(scalar) : "-"
        })
    }

    public func project(_ cwd: String) -> URL { projects.appendingPathComponent(Self.folderName(cwd)) }

    /// A path as people say it.
    public func short(_ url: URL) -> String {
        let path = url.path, base = home.path
        return path == base ? "~" : path.hasPrefix(base + "/") ? "~" + path.dropFirst(base.count) : path
    }

    static func names(in folder: URL, most: Int = 2000) -> [String] {
        Array(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted().prefix(most))
    }

    static func isFolder(_ url: URL) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && isFolder.boolValue
    }

    static func changed(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path))?[.modificationDate] as? Date
    }

    /// The settings as they are, nil where the file can not be read as such.
    public func readSettings() -> [String: Any]? {
        guard let text = SafeFiles.read(settings).text, let json = try? JSONText(text) else { return nil }
        return json.value as? [String: Any]
    }
}

/// What stands between the dashes at the top of a file.
public struct FrontMatter: Equatable, Sendable {
    public var values: [String: String] = [:]
    public var body: String
    /// Nil when there is none or it does not end.
    public var isWhole: Bool

    public init(_ text: String) {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.hasSuffix("\r") ? $0.dropLast() : $0 }
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else {
            body = text
            isWhole = false
            return
        }
        isWhole = true
        body = lines[(end + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        var outer = "", folded: String?
        for line in lines[1..<end] {
            let inside = line.first == " " || line.first == "\t"
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if inside, let key = folded {
                values[key, default: ""] += (values[key, default: ""].isEmpty ? "" : " ") + trimmed
                continue
            }
            folded = nil
            guard !trimmed.hasPrefix("#"), let colon = trimmed.firstIndex(of: ":") else { continue }
            let name = String(trimmed[..<colon]), value = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            let key = inside && !outer.isEmpty ? outer + "." + name : name
            if [">", "|", ">-", "|-", ">+", "|+"].contains(value) {
                folded = key
            } else if value.isEmpty {
                if !inside { outer = name }
            } else {
                values[key] = Self.plain(value)
            }
        }
    }

    private static func plain(_ value: String) -> String {
        guard value.count >= 2, let quote = value.first, quote == value.last, quote == "\"" || quote == "'" else { return value }
        let inner = String(value.dropFirst().dropLast())
        return quote == "'" ? inner.replacingOccurrences(of: "''", with: "'") : inner.replacingOccurrences(of: "\\\"", with: "\"")
    }
}

// MARK: Memories

public struct Memory: Equatable, Sendable, Identifiable {
    public var url: URL
    public var name: String
    public var summary: String
    public var type: String
    public var body: String
    public var links: [String]
    public var changed: Date?
    /// What is wrong with it, in words.
    public var faults: [String]
    public var id: String { url.lastPathComponent }
    public var slug: String { url.deletingPathExtension().lastPathComponent }
}

/// The memories of one project.
public struct MemoryFolder: Equatable, Sendable {
    public static let indexName = "MEMORY.md"
    public var url: URL
    public var memories: [Memory] = []
    public var faults: [String] = []

    public init(url: URL) { self.url = url }

    public static func read(_ url: URL) -> MemoryFolder {
        var found = MemoryFolder(url: url)
        let index = SafeFiles.read(url.appendingPathComponent(indexName)).text ?? ""
        let listed = Set(listed(index))
        let names = ClaudeHome.names(in: url).filter { $0.hasSuffix(".md") && $0 != indexName && !$0.hasPrefix(".") }
        let inside = url.resolvingSymlinksInPath().path + "/"
        for name in names {
            let file = url.appendingPathComponent(name)
            // A link out of the folder is not a memory.
            guard file.resolvingSymlinksInPath().path.hasPrefix(inside) else { continue }
            found.memories.append(memory(file, SafeFiles.read(file), listed: listed.contains(name)))
        }
        let known = Set(found.memories.flatMap { [$0.slug, $0.name] })
        for index in found.memories.indices {
            let dead = found.memories[index].links.filter { !known.contains($0) }
            if !dead.isEmpty { found.memories[index].faults.append("Nothing is named \(dead.joined(separator: ", ")).") }
        }
        let gone = listed.subtracting(names).sorted()
        if !gone.isEmpty { found.faults.append("The index names \(gone.joined(separator: ", ")), which is not there.") }
        return found
    }

    static func memory(_ url: URL, _ content: FileContent, listed: Bool) -> Memory {
        let slug = url.deletingPathExtension().lastPathComponent
        var memory = Memory(
            url: url, name: slug, summary: "", type: "", body: "", links: [], changed: ClaudeHome.changed(url),
            faults: listed ? [] : ["The index does not name it, so it is not found at a start."])
        switch content {
        case let .text(raw):
            let text = Masked.text(raw)
            let front = FrontMatter(text)
            if let name = front.values["name"], !name.isEmpty { memory.name = name }
            memory.summary = front.values["description"] ?? ""
            memory.type = front.values["metadata.type"] ?? front.values["type"] ?? ""
            memory.body = front.body
            memory.links = links(front.body)
            if let problem = problem(text) { memory.faults.append(problem) }
        case let .tooLarge(size): memory.faults.append("It is \(size / 1024) KB, too large to show.")
        case let .unreadable(why): memory.faults.append(why)
        case .missing: memory.faults.append("It is gone.")
        }
        return memory
    }

    /// Why this can not be a memory, nil if it can.
    public static func problem(_ text: String) -> String? {
        let front = FrontMatter(text)
        guard front.isWhole else { return "It has no front matter between two lines of ---." }
        for key in ["name", "description"] where (front.values[key] ?? "").isEmpty { return "It has no \(key)." }
        return nil
    }

    static func links(_ body: String) -> [String] {
        var found: [String] = []
        // What stands in code is not a link.
        let prose = body.components(separatedBy: "`").enumerated().filter { $0.offset % 2 == 0 }.map(\.element).joined(separator: " ")
        for part in prose.components(separatedBy: "[[").dropFirst() {
            guard let end = part.range(of: "]]") else { continue }
            let name = String(part[..<end.lowerBound])
            if !name.isEmpty, name.count < 200, !name.contains("\n"), !found.contains(name) { found.append(name) }
        }
        return found
    }

    /// The files an index names.
    static func listed(_ index: String) -> [String] {
        index.components(separatedBy: "](").dropFirst().compactMap { part in
            guard let end = part.firstIndex(of: ")") else { return nil }
            let name = String(part[..<end]).removingPercentEncoding ?? String(part[..<end])
            return name.hasSuffix(".md") && !name.contains("/") && !name.contains("\n") ? name : nil
        }
    }

    /// The name of a file for a name.
    public static func slug(_ name: String) -> String {
        let plain = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let parts = plain.unicodeScalars.split { !(CharacterSet.alphanumerics.contains($0) && $0.isASCII) }
        return String(parts.map { String($0) }.joined(separator: "-").prefix(60))
    }

    public static let template = "---\nname: \ndescription: \nmetadata:\n  type: feedback\n---\n\n"

    /// What has to be written to make a memory from its text.
    public static func making(_ text: String, in folder: URL) throws -> [(url: URL, text: String?, base: String?)] {
        if let problem = problem(text) { throw SafeFileError.refused(problem) }
        let front = FrontMatter(text), name = front.values["name"] ?? ""
        let slug = slug(name)
        guard !slug.isEmpty else { throw SafeFileError.refused("The name has no letters or digits.") }
        let file = folder.appendingPathComponent(slug + ".md")
        guard file.lastPathComponent.lowercased() != indexName.lowercased() else { throw SafeFileError.refused("This is the name of the index.") }
        let index = folder.appendingPathComponent(indexName)
        let now = SafeFiles.read(index)
        guard now == .missing || now.text != nil else { throw SafeFileError.refused("The index can not be read.") }
        let before = now.text ?? ""
        let line = "- [\(name)](\(slug).md): \(front.values["description"] ?? "")\n"
        let after = before + (before.isEmpty || before.hasSuffix("\n") ? "" : "\n") + line
        return [(file, text, nil), (index, after, now.text)]
    }

    /// And to remove one, with its line in the index.
    public static func removing(_ url: URL, base: String) throws -> [(url: URL, text: String?, base: String?)] {
        let index = url.deletingLastPathComponent().appendingPathComponent(indexName)
        var parts: [(url: URL, text: String?, base: String?)] = [(url, nil, base)]
        if let before = SafeFiles.read(index).text {
            let lines = before.components(separatedBy: "\n").filter { !($0.hasPrefix("- ") && listed($0) == [url.lastPathComponent]) }
            let after = lines.joined(separator: "\n")
            if after != before { parts.append((index, after, before)) }
        }
        return parts
    }
}

extension ClaudeHome {
    /// The folder the orchestrator's memories are in. A setting may name one.
    public func memoryFolder(_ cwd: String) -> URL {
        if let named = readSettings()?["autoMemoryDirectory"] as? String {
            if named.hasPrefix("/") { return URL(fileURLWithPath: named) }
            if named.hasPrefix("~/") { return home.appendingPathComponent(String(named.dropFirst(2))) }
        }
        return project(cwd).appendingPathComponent("memory")
    }

    /// Other projects that have memories.
    public func memoryFolders() -> [URL] {
        Self.names(in: projects).map { projects.appendingPathComponent($0).appendingPathComponent("memory") }.filter { folder in
            Self.names(in: folder).contains { $0.hasSuffix(".md") }
        }
    }

    /// Where a project is, from what its sessions say, else its folder's name.
    public func projectPlace(_ memory: URL) -> String {
        let folder = memory.lastPathComponent == "memory" ? memory.deletingLastPathComponent() : memory
        for name in Self.names(in: folder) where name.hasSuffix(".jsonl") {
            if let cwd = Transcript.cwd(folder.appendingPathComponent(name)), Self.folderName(cwd) == folder.lastPathComponent {
                return short(URL(fileURLWithPath: cwd))
            }
        }
        let own = Self.folderName(home.path)
        let name = folder.lastPathComponent
        return name == own ? "~" : name.hasPrefix(own + "-") ? String(name.dropFirst(own.count + 1)) : name
    }
}

// MARK: Instructions

/// A file of instructions, in the order in which they are read.
public struct Instruction: Equatable, Sendable, Identifiable {
    public var url: URL
    public var note: String
    public var changed: Date?
    public var id: String { url.path }
}

extension ClaudeHome {
    /// What every session reads.
    public func sharedInstructions(system: URL = URL(fileURLWithPath: "/Library/Application Support/ClaudeCode")) -> [Instruction] {
        let managed = system.appendingPathComponent("CLAUDE.md")
        return found([(managed, "Managed")]) + found([(folder.appendingPathComponent("CLAUDE.md"), "")], keepMissing: true)
            + found(rules(folder))
    }

    /// What is read more in a folder, the one nearest to it last.
    public func instructions(_ cwd: String) -> [Instruction] {
        var folders: [URL] = []
        var at = URL(fileURLWithPath: cwd).standardizedFileURL
        while at.path != "/", folders.count < 40 {
            folders.insert(at, at: 0)
            at = at.deletingLastPathComponent()
        }
        var places: [(URL, String)] = []
        for place in folders {
            places.append((place.appendingPathComponent("CLAUDE.md"), ""))
            if place.standardizedFileURL != home.standardizedFileURL {
                places.append((place.appendingPathComponent(".claude/CLAUDE.md"), ""))
                places += rules(place.appendingPathComponent(".claude"))
            }
            places.append((place.appendingPathComponent("CLAUDE.local.md"), "Only on this Mac"))
        }
        let last = URL(fileURLWithPath: cwd).appendingPathComponent("AGENTS.md")
        places.append((last, "Read only where CLAUDE.md names it"))
        return found(places)
    }

    /// The rules the orchestrator and its agents are started with.
    public func orchestratorRules() -> [Instruction] {
        let folder = home.appendingPathComponent(".zshrc.d")
        // As scripts/rename-everything names them. The old names are links after it.
        return found(["orchestrator.md", "build-master.md", "orchestrator-agent.md", "build-agent.md"].compactMap { name in
            let file = folder.appendingPathComponent(name)
            if name.hasPrefix("build-"), (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) != nil { return nil }
            return (file, name.contains("agent") ? "Agents start with it" : "The orchestrator starts with it")
        })
    }

    private func rules(_ folder: URL) -> [(URL, String)] {
        let place = folder.appendingPathComponent("rules")
        let names = (try? FileManager.default.subpathsOfDirectory(atPath: place.path)) ?? []
        return names.filter { $0.hasSuffix(".md") }.sorted().prefix(200).map { (place.appendingPathComponent($0), "") }
    }

    private func found(_ places: [(URL, String)], keepMissing: Bool = false) -> [Instruction] {
        var seen = Set<String>()
        return places.compactMap { url, note in
            guard keepMissing || FileManager.default.fileExists(atPath: url.path), seen.insert(url.path).inserted else { return nil }
            return Instruction(url: url, note: note, changed: Self.changed(url))
        }
    }
}

// MARK: Skills, plugins, hooks

public struct SkillInfo: Equatable, Sendable, Identifiable {
    public var name: String
    public var summary: String
    public var url: URL
    public var isOn: Bool
    /// Not just on or off, so the switch does not know it.
    public var other: String?
    public var id: String { url.path }
}

public struct PluginInfo: Equatable, Sendable, Identifiable {
    public var id: String
    public var summary: String
    public var isOn: Bool
    public var skills: Int
    public var name: String { id.components(separatedBy: "@").first ?? id }
    public var source: String { id.components(separatedBy: "@").dropFirst().joined(separator: "@") }
}

public struct HookInfo: Equatable, Sendable, Identifiable {
    public var event: String
    public var matcher: String
    public var command: String
    public var id: String
}

public struct Extensions: Equatable, Sendable {
    public var skills: [SkillInfo] = []
    public var plugins: [PluginInfo] = []
    public var hooks: [HookInfo] = []
    public var hooksRun = true
    /// Why nothing can be switched.
    public var problem: String?

    public var allow: [String] = []
    public var ask: [String] = []
    public var deny: [String] = []

    public init() {}
}

extension ClaudeHome {
    private static func objects(_ list: Any?) -> [[String: Any]] { (list as? [Any] ?? []).compactMap { $0 as? [String: Any] } }

    public func readExtensions() -> Extensions {
        var found = Extensions()
        let content = SafeFiles.read(settings)
        var values: [String: Any] = [:]
        if let text = content.text {
            if let json = try? JSONText(text), let read = json.value as? [String: Any] { values = read } else {
                found.problem = "settings.json can not be read, so nothing can be switched."
            }
        } else if content != .missing {
            found.problem = "settings.json can not be read, so nothing can be switched."
        }
        let overrides = values["skillOverrides"] as? [String: Any] ?? [:]
        let place = folder.appendingPathComponent("skills")
        for name in Self.names(in: place) where !name.hasPrefix(".") {
            let file = place.appendingPathComponent(name).appendingPathComponent("SKILL.md")
            guard let text = SafeFiles.read(file).text else { continue }
            let front = FrontMatter(Masked.text(text))
            let state = overrides[name] as? String
            found.skills.append(SkillInfo(
                name: name, summary: front.values["description"] ?? "", url: file, isOn: state != "off",
                other: state == nil || state == "on" || state == "off" ? nil : state))
        }
        let enabled = values["enabledPlugins"] as? [String: Any] ?? [:]
        let installed = SafeFiles.read(folder.appendingPathComponent("plugins/installed_plugins.json")).text
            .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }?["plugins"] as? [String: Any] ?? [:]
        for id in Set(installed.keys).union(enabled.keys).sorted() {
            let path = (Self.objects(installed[id]).first?["installPath"] as? String).map { URL(fileURLWithPath: $0) }
            let about = path.flatMap { SafeFiles.read($0.appendingPathComponent(".claude-plugin/plugin.json")).text }
                .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            found.plugins.append(PluginInfo(
                id: id, summary: Masked.text(about?["description"] as? String ?? ""), isOn: enabled[id] as? Bool ?? false,
                skills: path.map { Self.names(in: $0.appendingPathComponent("skills")).filter { !$0.hasPrefix(".") }.count } ?? 0))
        }
        found.hooksRun = (values["disableAllHooks"] as? Bool) != true
        for (event, groups) in (values["hooks"] as? [String: Any] ?? [:]).sorted(by: { $0.key < $1.key }) {
            for (number, group) in Self.objects(groups).enumerated() {
                for (place, hook) in Self.objects(group["hooks"]).enumerated() {
                    let said = hook["command"] ?? hook["url"] ?? hook["prompt"] ?? hook["type"]
                    found.hooks.append(HookInfo(
                        event: event, matcher: group["matcher"] as? String ?? "", command: Masked.text(said as? String ?? ""),
                        id: "\(event) \(number) \(place)"))
                }
            }
        }
        let rules = values["permissions"] as? [String: Any] ?? [:]
        func list(_ key: String) -> [String] { (rules[key] as? [Any] ?? []).compactMap { $0 as? String }.map(Masked.text) }
        (found.allow, found.ask, found.deny) = (list("allow"), list("ask"), list("deny"))
        return found
    }

    /// The settings with one thing changed, for a write over what they are.
    public func changingSettings(_ path: [String], to value: Any?) throws -> (url: URL, text: String?, base: String?) {
        let content = SafeFiles.read(settings)
        guard content == .missing || content.text != nil else { throw SafeFileError.refused("settings.json can not be read.") }
        do {
            let json = try JSONText(content.text ?? "{}")
            return (settings, try value.map { try json.setting(path, to: $0) } ?? json.removing(path), content.text)
        } catch is JSONText.Problem {
            throw SafeFileError.refused("settings.json is not as expected, so it was not touched.")
        }
    }
}
