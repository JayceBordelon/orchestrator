import Foundation

/// The orchestrator's conversation, read from its transcript. Only what a person
/// says and what the orchestrator answers is a message. Tools, thinking and the
/// program's own lines fold into one quiet step of work, and nothing of the
/// program's look is kept.
public struct Conversation: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// What the person said.
        case you
        /// What the orchestrator answered.
        case reply
        /// What an agent told the orchestrator, by its pane.
        case reported(from: String)
        /// A skill or slash command the person ran: the text is the line as typed
        /// ("/name args"), the output what a command of Claude Code's own printed.
        case command
    }

    public struct Message: Equatable, Sendable, Identifiable {
        public var id: String
        public var kind: Kind
        public var text: String
        public var date: Date?
        /// The pictures that came with it, oldest first: each the file it was read
        /// from, or empty while the program has not said which file.
        public var pictures: [String]
        /// What a command printed, for `.command`. Nil while it has printed nothing.
        public var output: String?

        public init(id: String, kind: Kind, text: String, date: Date? = nil, pictures: [String] = [], output: String? = nil) {
            self.id = id
            self.kind = kind
            self.text = text
            self.date = date
            self.pictures = pictures
            self.output = output
        }

        /// The name and the arguments of a `.command`.
        public var command: (name: String, args: String)? {
            kind == .command ? SlashCommands.invocation(text) : nil
        }
    }

    /// What the orchestrator did between two things it said.
    public struct Work: Equatable, Sendable {
        /// Each tool run in plain words, oldest first.
        public var steps: [String] = []
        public var began: Date?
        public var last: Date?
        /// A tool it called whose answer has not come.
        public var waits = false

        public init(steps: [String] = [], began: Date? = nil, last: Date? = nil, waits: Bool = false) {
            self.steps = steps
            self.began = began
            self.last = last
            self.waits = waits
        }
    }

    /// A question the orchestrator asks with its own tool, and its options.
    /// One ask can hold several questions, which Claude Code shows one after another.
    /// `question` and `options` are the first, `parts` holds them all.
    public struct Asked: Equatable, Sendable {
        public struct Part: Equatable, Sendable {
            public var question: String
            public var options: [String]
            public init(question: String, options: [String]) {
                self.question = question
                self.options = options
            }
        }

        public var id: String
        public var question: String
        public var options: [String]
        public var parts: [Part]

        public init(id: String, question: String, options: [String], parts: [Part]? = nil) {
            self.id = id
            self.question = question
            self.options = options
            self.parts = parts ?? [Part(question: question, options: options)]
        }

        /// The part that stands on the screen now, by its question's words, with an id of its
        /// own. Nil when several parts exist and none is on the screen (the review at the end).
        public func current(screen: [String]?) -> (id: String, part: Part)? {
            guard parts.count > 1 else { return (id, parts[0]) }
            guard let screen else { return ("\(id)#0", parts[0]) }
            let seen = Self.squeeze(screen.joined(separator: " "))
            for (index, part) in parts.enumerated() {
                let words = Self.squeeze(part.question)
                if !words.isEmpty, seen.contains(words) { return ("\(id)#\(index)", part) }
            }
            return nil
        }

        /// Letters and digits only, so wrapping and the dialog's spacing do not matter.
        static func squeeze(_ text: String) -> String {
            String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
        }
    }

    public private(set) var messages: [Message] = []
    /// The work after the last thing said. Nil when nothing was done since.
    public private(set) var work: Work?
    /// Its own question that has no answer yet.
    public private(set) var asked: Asked?

    public init(messages: [Message] = [], work: Work? = nil, asked: Asked? = nil) {
        self.messages = messages
        self.work = work
        self.asked = asked
    }

    public var isEmpty: Bool { messages.isEmpty && work == nil && asked == nil }

    /// At most this many are kept, the oldest go.
    public static let most = 400

    /// Who sent a text to the orchestrator, from the runtime's journal: a prompt
    /// with a sending pane came from that agent, one without from the person.
    public struct Senders: Sendable {
        var byText: [String: String] = [:]

        public init(journal: [JournalEntry], master: String?) {
            for entry in journal where entry.kind == .prompted && entry.paneID == master {
                guard let from = entry.fromPaneID, from != master, let text = entry.text else { continue }
                byText[Self.key(text)] = from
            }
        }

        public init() {}

        static func key(_ text: String) -> String {
            String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(400))
        }

        public func sender(of text: String) -> String? { byText[Self.key(text)] }
    }

    /// Takes one line of the transcript. A line that is not understood is skipped.
    public mutating func take(_ line: [String: Any], senders: Senders = Senders()) {
        // The summary Claude Code writes when it compacts is its own, never the person's.
        // A message the person sent while Claude worked, taken in within the turn.
        if line["type"] as? String == "attachment", line["isSidechain"] as? Bool != true,
            let attachment = line["attachment"] as? [String: Any], attachment["type"] as? String == "queued_command",
            (attachment["commandMode"] as? String ?? "prompt") == "prompt"
        {
            let prompt = attachment["prompt"]
            let content: Any = (prompt as? String) ?? (prompt as? [[String: Any]]) ?? ""
            let id = line["uuid"] as? String ?? UUID().uuidString
            let date = (line["timestamp"] as? String).flatMap(Self.date)
            takeUser(["content": content], id: id, date: date, senders: senders, withinTurn: true)
            if messages.count > Self.most { messages.removeFirst(messages.count - Self.most) }
            return
        }
        // What a command of Claude Code's own printed (/context, /model ...).
        if line["type"] as? String == "system", line["subtype"] as? String == "local_command", line["isSidechain"] as? Bool != true {
            if let content = line["content"] as? String { takeCommandOutput(content) }
            return
        }
        guard line["isSidechain"] as? Bool != true,
            line["isCompactSummary"] as? Bool != true, line["isVisibleInTranscriptOnly"] as? Bool != true,
            let type = line["type"] as? String, type == "user" || type == "assistant",
            let message = line["message"] as? [String: Any]
        else { return }
        // The program's own lines are never shown. One of them says which file a
        // picture of the last message came from.
        if line["isMeta"] as? Bool == true {
            if type == "user" { takePictureSources(message) }
            return
        }
        let id = line["uuid"] as? String ?? UUID().uuidString
        let date = (line["timestamp"] as? String).flatMap(Self.date)
        if type == "user" { takeUser(message, id: id, date: date, senders: senders) } else { takeAssistant(message, id: id, date: date) }
        if messages.count > Self.most { messages.removeFirst(messages.count - Self.most) }
    }

    private mutating func takeUser(_ message: [String: Any], id: String, date: Date?, senders: Senders, withinTurn: Bool = false) {
        var text = ""
        var results = 0
        var images = 0
        if let whole = message["content"] as? String {
            text = whole
        } else {
            for part in message["content"] as? [[String: Any]] ?? [] {
                switch part["type"] as? String {
                case "text": text += (text.isEmpty ? "" : "\n") + (part["text"] as? String ?? "")
                case "image": images += 1
                case "tool_result":
                    results += 1
                    if let answered = part["tool_use_id"] as? String, answered == asked?.id { asked = nil }
                default: break
                }
            }
        }
        if results > 0 {
            if var now = work {
                now.waits = false
                now.last = date ?? now.last
                work = now
            }
        }
        if images == 0, let ran = Self.commandRun(text) {
            messages.append(Message(id: id, kind: .command, text: ran, date: date))
            if !withinTurn {
                work = Work(began: date, last: date)
                asked = nil
            }
            return
        }
        if images == 0, takeCommandOutput(text) { return }
        // The orchestrator's stream host names each picture's file in a line of the
        // message itself, as "[Image: source: /path]".
        var sources: [String] = []
        if images > 0 {
            let lines = text.components(separatedBy: "\n")
            sources = lines.flatMap { Self.pictureSources($0) }
            text = lines.filter { Self.pictureSources($0).isEmpty }.joined(separator: "\n")
        }
        let said = Self.withoutPictureMarks(Self.spoken(text))
        guard !said.isEmpty || images > 0 else { return }
        let kind: Kind = senders.sender(of: text).map { .reported(from: $0) } ?? .you
        let pictures = (0..<images).map { $0 < sources.count ? sources[$0] : "" }
        messages.append(Message(id: id, kind: kind, text: said, date: date, pictures: pictures))
        // Taken in within a turn, the work goes on.
        if withinTurn { return }
        // What was said starts the next work.
        work = Work(began: date, last: date)
        asked = nil
    }

    /// The line a command was run with, from the tags Claude Code writes for it:
    /// `<command-name>/greet</command-name>` and `<command-args>Ada</command-args>`.
    static func commandRun(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("<command-"), let name = tag("command-name", in: trimmed) else { return nil }
        let bare = name.hasPrefix("/") ? String(name.dropFirst()) : name
        guard SlashCommands.valid(bare) else { return nil }
        let args = cleanLines(tag("command-args", in: trimmed) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return args.isEmpty ? "/\(bare)" : "/\(bare) \(args)"
    }

    /// The text between `<name>` and `</name>`.
    static func tag(_ name: String, in text: String) -> String? {
        guard let open = text.range(of: "<\(name)>"), let close = text.range(of: "</\(name)>", range: open.upperBound..<text.endIndex) else { return nil }
        return String(text[open.upperBound..<close.lowerBound])
    }

    /// `<local-command-stdout>` (or stderr) goes to the last command that has no output.
    /// True when the text was one.
    @discardableResult
    private mutating func takeCommandOutput(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("<local-command-std") else { return false }
        let printed = Self.tag("local-command-stdout", in: trimmed) ?? Self.tag("local-command-stderr", in: trimmed) ?? ""
        let output = Self.cleanLines(printed).trimmingCharacters(in: .whitespacesAndNewlines)
        if let last = messages.indices.last, messages[last].kind == .command, messages[last].output == nil {
            messages[last].output = output
            // A command of Claude Code's own is done when it printed.
            work = nil
        }
        return true
    }

    /// "[Image: source: /path]", which fills in the first picture of the last message
    /// that has no file yet.
    private mutating func takePictureSources(_ message: [String: Any]) {
        let parts = message["content"] as? [[String: Any]] ?? []
        let text = (message["content"] as? String) ?? parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
        let sources = Self.pictureSources(text)
        guard !sources.isEmpty, let last = messages.indices.last, messages[last].kind == .you else { return }
        for source in sources {
            guard let free = messages[last].pictures.firstIndex(of: "") else { break }
            messages[last].pictures[free] = source
        }
    }

    private mutating func takeAssistant(_ message: [String: Any], id: String, date: Date?) {
        let parts = message["content"] as? [[String: Any]] ?? []
        for (index, part) in parts.enumerated() {
            switch part["type"] as? String {
            case "text":
                let said = Conversation.cleanLines(part["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !said.isEmpty, !Self.isNoise(said) else { continue }
                // One answer can come in several lines of the file.
                let key = (message["id"] as? String).map { "\($0) \(index)" } ?? "\(id) \(index)"
                if let last = messages.last, last.id == key { continue }
                messages.append(Message(id: key, kind: .reply, text: said, date: date))
                work = nil
            case "tool_use":
                let name = part["name"] as? String ?? ""
                let input = part["input"] as? [String: Any] ?? [:]
                if name == "AskUserQuestion", let found = Self.asked(input, id: part["id"] as? String ?? id) {
                    asked = found
                }
                var now = work ?? Work(began: date)
                now.steps.append(Self.step(name, input))
                // A long turn of its own makes thousands of steps, the last are what is shown.
                if now.steps.count > 60 { now.steps.removeFirst(now.steps.count - 60) }
                now.last = date ?? now.last
                now.waits = true
                work = now
            case "thinking", "redacted_thinking":
                var now = work ?? Work(began: date)
                now.last = date ?? now.last
                work = now
            default: break
            }
        }
    }

    /// The person's words, without what the program or the runtime put around them.
    static func spoken(_ raw: String) -> String {
        var text = withoutPasteMarks(withoutReminders(cleanLines(raw))).trimmingCharacters(in: .whitespacesAndNewlines)
        // Hooks, commands, reminders and the compaction summary of the program.
        guard !text.hasPrefix("<"), !text.hasPrefix("Caveat:"), !text.hasPrefix("[Request interrupted"),
            !text.hasPrefix("This session is being continued from a previous conversation")
        else { return "" }
        if text.hasPrefix("[Orchestrator]"), let end = text.range(of: "\n\n") {
            text = String(text[end.upperBound...])
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The files of "[Image: source: /path]" lines, when that is all the text holds.
    static func pictureSources(_ text: String) -> [String] {
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let prefix = "[Image: source: "
        guard !lines.isEmpty, lines.allSatisfy({ $0.hasPrefix(prefix) && $0.hasSuffix("]") }) else { return [] }
        return lines.map { String($0.dropFirst(prefix.count).dropLast()) }
    }

    /// Without the "[Image #1]" that stands for a picture: the picture is shown itself.
    static func withoutPictureMarks(_ text: String) -> String {
        text.replacingOccurrences(of: #"\[Image #\d+\] ?"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What the person pasted, without the marks the program puts around a paste. With
    /// them the message began with "<" and was taken for the program's own (Dec 2).
    static func withoutPasteMarks(_ text: String) -> String {
        text.replacingOccurrences(of: #"</?pasted_content[^>]*>"#, with: "", options: .regularExpression)
    }

    /// The program's reminders, which it may put after what the person typed.
    static func withoutReminders(_ text: String) -> String {
        var rest = text
        while let open = rest.range(of: "<system-reminder>") {
            guard let close = rest.range(of: "</system-reminder>", range: open.upperBound..<rest.endIndex) else {
                rest.removeSubrange(open.lowerBound...)
                break
            }
            rest.removeSubrange(open.lowerBound..<close.upperBound)
        }
        return rest
    }

    /// Untrusted text made safe line by line, so its lines stay.
    static func cleanLines(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n").map(Text.clean).joined(separator: "\n")
    }

    /// Lines the program writes as if the model said them.
    static func isNoise(_ text: String) -> Bool {
        ["No response requested.", "(no content)", "API Error"].contains { text.hasPrefix($0) }
    }

    static func asked(_ input: [String: Any], id: String) -> Asked? {
        let parts: [Asked.Part] = (input["questions"] as? [[String: Any]] ?? []).compactMap { one in
            guard let question = one["question"] as? String else { return nil }
            let options = (one["options"] as? [[String: Any]] ?? []).compactMap { $0["label"] as? String }.map(Text.clean)
            return Asked.Part(question: Text.clean(question), options: options)
        }
        guard let first = parts.first else { return nil }
        return Asked(id: id, question: first.question, options: first.options, parts: parts)
    }

    /// A tool run in words. A command line or a whole path is never shown.
    static func step(_ name: String, _ input: [String: Any]) -> String {
        func file(_ key: String) -> String {
            let path = input[key] as? String ?? ""
            let last = path.split(separator: "/").last.map(String.init) ?? ""
            return last.isEmpty ? "a file" : Text.clean(last)
        }
        switch name {
        case "Bash", "Shell": return (input["description"] as? String).map { Gist.clean($0) }.flatMap { $0.isEmpty ? nil : $0 } ?? "Ran a command"
        case "Read", "View", "NotebookRead": return "Read \(file("file_path"))"
        case "Edit", "MultiEdit", "Update", "NotebookEdit": return "Edited \(file("file_path"))"
        case "Write": return "Wrote \(file("file_path"))"
        case "Grep", "Glob", "Search": return "Searched the code"
        case "WebFetch", "WebSearch": return "Read the web"
        case "Task", "Agent": return "Asked a helper"
        case "AskUserQuestion": return "Asked you"
        case "Skill":
            let skill = (input["skill"] as? String).map(Text.clean) ?? ""
            return skill.isEmpty ? "Used a skill" : "Used the \(skill) skill"
        case "TodoWrite": return "Updated its list"
        default: return name.hasPrefix("mcp__") ? "Used a connector" : "Used \(Text.clean(name))"
        }
    }

    /// Made once: a formatter per line cost more than the line (the tail reads on one queue).
    private nonisolated(unsafe) static let fractional: ISO8601DateFormatter = {
        let form = ISO8601DateFormatter()
        form.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return form
    }()
    private nonisolated(unsafe) static let whole = ISO8601DateFormatter()
    private static let formLock = NSLock()

    static func date(_ text: String) -> Date? {
        formLock.withLock { fractional.date(from: text) ?? whole.date(from: text) }
    }
}

/// Follows a transcript as it grows and reads each byte once. A line that is not
/// finished waits for its end.
public final class ConversationTail: @unchecked Sendable {
    public let url: URL
    public private(set) var conversation = Conversation()
    private var offset: UInt64 = 0
    private var identity: (device: UInt64, inode: UInt64)?
    /// A line that is longer than this is skipped, whatever it is.
    static let longest = 8 << 20

    public init(url: URL) { self.url = url }

    /// Reads what was added. True when the conversation changed.
    @discardableResult
    public func read(senders: Conversation.Senders = .init()) -> Bool {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return false }
        let now = (UInt64(info.st_dev), UInt64(info.st_ino))
        let size = UInt64(info.st_size)
        // Another file, or the same one shorter: from the start again.
        if identity.map({ $0 != now }) ?? false || size < offset {
            offset = 0
            conversation = Conversation()
        }
        identity = now
        guard size > offset, let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let before = conversation
        if offset == 0, size > Self.firstWindow {
            // A master's transcript only grows (178 MB was seen, 2.8 s to parse whole on
            // each start). Only the last messages are kept, so only the end is read: a
            // window that widens until it holds enough of them, or the whole file.
            var window = Self.firstWindow
            while true {
                conversation = Conversation()
                let from = size > window ? size - window : 0
                readLines(handle, from: from, to: size, partialFirst: from > 0, senders: senders)
                if from == 0 || conversation.messages.count >= Self.enough { break }
                window *= 4
            }
            // The offset is where the last whole line ended, an unfinished one is read again.
            return conversation != before
        }
        readLines(handle, from: offset, to: nil, partialFirst: false, senders: senders)
        return conversation != before
    }

    /// The end of a large file that is read first.
    static let firstWindow: UInt64 = 6 << 20
    /// Messages that are enough to open with.
    static let enough = 120

    /// Reads whole lines from an offset. A first line that starts before it is skipped.
    private func readLines(_ handle: FileHandle, from: UInt64, to end: UInt64?, partialFirst: Bool, senders: Conversation.Senders) {
        try? handle.seek(toOffset: from)
        offset = from
        // An unfinished line is read again from its start.
        pending = Data()
        var skipping = partialFirst
        while true {
            if let end, offset + UInt64(pending.count) >= end { break }
            let chunk = (try? handle.read(upToCount: 1 << 20)) ?? Data()
            guard !chunk.isEmpty else { break }
            pending.append(chunk)
            if skipping {
                guard let newline = pending.firstIndex(of: 10) else {
                    offset += UInt64(pending.count)
                    pending = Data()
                    continue
                }
                offset += UInt64(pending.distance(from: pending.startIndex, to: newline) + 1)
                pending = Data(pending[pending.index(after: newline)...])
                skipping = false
            }
            consume(senders)
        }
    }

    private var pending = Data()

    private func consume(_ senders: Conversation.Senders) {
        var start = pending.startIndex
        while let end = pending[start...].firstIndex(of: 10) {
            let line = pending[start..<end]
            offset += UInt64(line.count + 1)
            if line.count < Self.longest, let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                conversation.take(object, senders: senders)
            }
            start = pending.index(after: end)
        }
        pending = Data(pending[start...])
        // One line that does not end is not held in memory for ever.
        if pending.count > Self.longest {
            offset += UInt64(pending.count)
            pending = Data()
        }
    }
}
