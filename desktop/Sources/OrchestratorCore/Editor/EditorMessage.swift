import Foundation

/// The words between the app and the editor page (`desktop/web/editor.js`). Every
/// message is one JSON object with a version. Nothing else crosses.
public enum EditorProtocol {
    public static let version = 1
}

/// Lines of the text before a change that go, and the lines that come in their place.
/// A text's lines are what stands between its line ends, so one that ends in a line
/// end has an empty last line.
public struct LineEdit: Equatable, Sendable {
    public var start: Int
    public var remove: Int
    public var lines: [String]

    public init(start: Int, remove: Int, lines: [String]) {
        self.start = start
        self.remove = remove
        self.lines = lines
    }
}

/// The look the page takes: Monaco's colors and rules, the marks of the app's own, the
/// motion scale and the type. Made from the tokens, see `EditorLook`.
public struct EditorTheme: Equatable, Sendable {
    public var dark: Bool
    public var colors: [String: String]
    public var rules: [[String: String]]
    public var marks: [String: String]
    public var motion: [String: Double]
    public var ease: [Double]
    public var reduced: Bool
    public var fontFamily: String
    public var fontSize: Double
    public var lineHeight: Double

    public init(
        dark: Bool, colors: [String: String], rules: [[String: String]], marks: [String: String], motion: [String: Double],
        ease: [Double], reduced: Bool, fontFamily: String, fontSize: Double, lineHeight: Double
    ) {
        self.dark = dark
        self.colors = colors
        self.rules = rules
        self.marks = marks
        self.motion = motion
        self.ease = ease
        self.reduced = reduced
        self.fontFamily = fontFamily
        self.fontSize = fontSize
        self.lineHeight = lineHeight
    }
}

/// What the app tells the page.
public enum EditorCommand: Equatable, Sendable {
    case theme(EditorTheme)
    case open(id: String, path: String, text: String, show: Bool = true, line: Int? = nil, focus: Bool = false, readOnly: Bool = false)
    case show(id: String, line: Int? = nil, focus: Bool = false)
    case close(id: String)
    /// An agent's change. Refused with `dirty` over his unsaved text, and with `stale`
    /// where the hunks do not fit what the page holds.
    case apply(id: String, edits: [LineEdit], base: Int, agent: String? = nil, follow: Bool = false, animate: Bool = true, force: Bool = false)
    case replace(id: String, text: String, force: Bool = false)
    case saved(id: String, version: Int)
    case seen(id: String)
    case follow(Bool)
    case reveal(id: String, line: Int, select: Bool = false)
    /// Two texts beside each other, the file's own on the right. `left` and `right`
    /// say in words whose each is. `theirs` when the left is an agent's change that
    /// waits beside his text: then neither side reads as removed.
    case compare(id: String, original: String, left: String = "", right: String = "", theirs: Bool = false)
    case endCompare
    case clearFlag
    /// Who wrote last, at the line it wrote, where that is known after the change.
    case flag(id: String, line: Int, name: String, follow: Bool = false)
    case focus
    case blur
    case find
    case save(id: String?)
    /// Saves what he stopped typing in a while ago. The page does that by its own clock
    /// too, which the system may hold back in a window nobody looks at.
    case idle
    case undo
    case redo
    case state(id: String? = nil)
    case text(id: String)
    case colors
    /// Counts frames. With `scroll` the view moves that many points every frame.
    case startMeasure(scroll: Double = 0)
    case endMeasure
    case type(String)
    case select(startLine: Int, startColumn: Int, endLine: Int, endColumn: Int)
    case scroll(top: Double)

    public var name: String {
        switch self {
        case .theme: "theme"
        case .open: "open"
        case .show: "show"
        case .close: "close"
        case .apply: "apply"
        case .replace: "replace"
        case .saved: "saved"
        case .seen: "seen"
        case .follow: "follow"
        case .reveal: "reveal"
        case .compare: "compare"
        case .endCompare: "endCompare"
        case .clearFlag: "clearFlag"
        case .flag: "flag"
        case .focus: "focus"
        case .blur: "blur"
        case .find: "find"
        case .save: "save"
        case .idle: "idle"
        case .undo: "undo"
        case .redo: "redo"
        case .state: "state"
        case .text: "text"
        case .colors: "colors"
        case .startMeasure: "startMeasure"
        case .endMeasure: "endMeasure"
        case .type: "type"
        case .select: "select"
        case .scroll: "scroll"
        }
    }

    /// Every name the page knows, for the test that both ends know the same.
    public static let names = [
        "theme", "open", "show", "close", "apply", "replace", "saved", "seen", "follow", "reveal", "compare", "endCompare",
        "clearFlag", "flag", "focus", "blur", "find", "save", "idle", "undo", "redo", "state", "text", "colors", "startMeasure", "endMeasure",
        "type", "select", "scroll",
    ]

    public var object: [String: Any] {
        var out: [String: Any] = ["v": EditorProtocol.version, "type": name]
        switch self {
        case let .theme(theme):
            out["dark"] = theme.dark
            out["colors"] = theme.colors
            out["rules"] = theme.rules
            out["marks"] = theme.marks
            var motion: [String: Any] = theme.motion
            motion["ease"] = theme.ease
            motion["reduced"] = theme.reduced
            out["motion"] = motion
            out["font"] = ["family": theme.fontFamily, "size": theme.fontSize, "line": theme.lineHeight] as [String: Any]
        case let .open(id, path, text, show, line, focus, readOnly):
            out["id"] = id
            out["path"] = path
            out["text"] = text
            out["show"] = show
            out["focus"] = focus
            out["readOnly"] = readOnly
            if let line { out["line"] = line }
        case let .show(id, line, focus):
            out["id"] = id
            out["focus"] = focus
            if let line { out["line"] = line }
        case let .close(id), let .seen(id), let .text(id):
            out["id"] = id
        case let .apply(id, edits, base, agent, follow, animate, force):
            out["id"] = id
            out["edits"] = edits.map { ["start": $0.start, "remove": $0.remove, "lines": $0.lines] as [String: Any] }
            out["base"] = base
            out["follow"] = follow
            out["animate"] = animate
            out["force"] = force
            if let agent { out["agent"] = agent }
        case let .replace(id, text, force):
            out["id"] = id
            out["text"] = text
            out["force"] = force
        case let .saved(id, version):
            out["id"] = id
            out["version"] = version
        case let .follow(on):
            out["on"] = on
        case let .reveal(id, line, select):
            out["id"] = id
            out["line"] = line
            out["select"] = select
        case let .compare(id, original, left, right, theirs):
            out["id"] = id
            out["original"] = original
            out["left"] = left
            out["right"] = right
            out["theirs"] = theirs
        case let .save(id), let .state(id):
            if let id { out["id"] = id }
        case let .type(text):
            out["text"] = text
        case let .select(startLine, startColumn, endLine, endColumn):
            out["range"] = [startLine, startColumn, endLine, endColumn]
        case let .scroll(top):
            out["top"] = top
        case let .flag(id, line, name, follow):
            out["id"] = id
            out["line"] = line
            out["name"] = name
            out["follow"] = follow
        case let .startMeasure(scroll):
            out["scroll"] = scroll
        case .endCompare, .clearFlag, .focus, .blur, .find, .idle, .undo, .redo, .colors, .endMeasure:
            break
        }
        return out
    }

    public var json: String {
        guard let data = try? JSONSerialization.data(withJSONObject: object), let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }
}

/// A key the page gives back to the app, because it is the app's to act on.
public enum EditorKey: String, Sendable, CaseIterable {
    case reference, quickOpen, closeTab, compare, openFolder, palette, tree, follow, previousTab, nextTab, escape
}

/// Lines he selected, to ask the orchestrator about.
public struct EditorReference: Equatable, Sendable {
    public var id: String
    public var from: Int
    public var to: Int
    public var text: String

    public init(id: String, from: Int, to: Int, text: String) {
        self.id = id
        self.from = from
        self.to = to
        self.text = text
    }
}

/// What the page tells the app.
public enum EditorEvent: Equatable, Sendable {
    case ready(monaco: String)
    case failed(String)
    case log(String)
    case dirty(id: String, dirty: Bool)
    /// His text, to be written. `why` is `key` for Cmd S and `idle` for a pause in typing.
    case save(id: String, text: String, version: Int, why: String)
    case key(EditorKey, reference: EditorReference?)
    /// His wheel, click or key in the editor: `scroll`, `click` or `key`.
    case hand(why: String)
    case focus(Bool)
    case cursor(id: String, line: Int, column: Int, selected: Bool)

    /// Why a message of the page does nothing.
    public enum Refusal: Error, Equatable, Sendable {
        case notJSON
        case version(Int?)
        case unknown(String)
        case malformed(String)

        public var reason: String {
            switch self {
            case .notJSON: "a message of the editor page is no JSON object, so it does nothing"
            case let .version(found): "a message of the editor page has version \(found.map(String.init) ?? "none"), the app speaks \(EditorProtocol.version), so it does nothing"
            case let .unknown(type): "the editor page sent \"\(type)\", which is not on the list, so it does nothing"
            case let .malformed(type): "the editor page sent \"\(type)\" without what it needs, so it does nothing"
            }
        }
    }

    public static let names = ["ready", "failed", "log", "dirty", "save", "key", "hand", "focus", "cursor"]

    public static func decode(_ raw: String) -> Result<EditorEvent, Refusal> {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] else { return .failure(.notJSON) }
        return decode(object)
    }

    /// Fields that are not known are passed over, so a newer page can say more.
    public static func decode(_ object: [String: Any]) -> Result<EditorEvent, Refusal> {
        guard let version = object["v"] as? Int, version == EditorProtocol.version else { return .failure(.version(object["v"] as? Int)) }
        guard let type = object["type"] as? String else { return .failure(.unknown("")) }
        func string(_ key: String) -> String? { object[key] as? String }
        func int(_ key: String) -> Int? { (object[key] as? NSNumber)?.intValue }
        func bool(_ key: String) -> Bool? { object[key] as? Bool }
        switch type {
        case "ready":
            return .success(.ready(monaco: string("monaco") ?? ""))
        case "failed":
            return .success(.failed(string("text") ?? ""))
        case "log":
            return .success(.log(string("text") ?? ""))
        case "dirty":
            guard let id = string("id"), let dirty = bool("dirty") else { return .failure(.malformed(type)) }
            return .success(.dirty(id: id, dirty: dirty))
        case "save":
            guard let id = string("id"), let text = string("text"), let version = int("version") else { return .failure(.malformed(type)) }
            return .success(.save(id: id, text: text, version: version, why: string("why") ?? "key"))
        case "key":
            guard let name = string("key"), let key = EditorKey(rawValue: name) else { return .failure(.malformed(type)) }
            var reference: EditorReference?
            if let id = string("id"), let from = int("from"), let to = int("to") {
                reference = EditorReference(id: id, from: from, to: to, text: string("text") ?? "")
            }
            return .success(.key(key, reference: reference))
        case "hand":
            return .success(.hand(why: string("why") ?? ""))
        case "focus":
            guard let on = bool("on") else { return .failure(.malformed(type)) }
            return .success(.focus(on))
        case "cursor":
            guard let id = string("id"), let line = int("line"), let column = int("column") else { return .failure(.malformed(type)) }
            return .success(.cursor(id: id, line: line, column: column, selected: bool("selected") ?? false))
        default:
            return .failure(.unknown(type))
        }
    }
}

/// What the page answers to a command.
public struct EditorReply: @unchecked Sendable {
    public let values: [String: Any]

    public init(_ values: [String: Any]) { self.values = values }

    public var ok: Bool { values["ok"] as? Bool ?? false }
    public var reason: String? { values["reason"] as? String }
    public func int(_ key: String) -> Int? { (values[key] as? NSNumber)?.intValue }
    public func double(_ key: String) -> Double? { (values[key] as? NSNumber)?.doubleValue }
    public func string(_ key: String) -> String? { values[key] as? String }
    public func bool(_ key: String) -> Bool? { values[key] as? Bool }
}
