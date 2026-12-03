import Darwin
import Foundation

/// One session as Claude Code keeps it. The format is its own, so a line that
/// is not understood is skipped.
public struct SessionInfo: Equatable, Sendable, Identifiable {
    public var id: String
    public var url: URL
    public var title: String
    public var changed: Date
    public var bytes: Int
    public var cwd: String
}

public struct SessionUsage: Equatable, Sendable {
    public var model = ""
    public var effort = ""
    /// What the model had before it at its last answer.
    public var context = 0
    /// What it wrote in all.
    public var written = 0
}

public struct SessionMatch: Equatable, Sendable, Identifiable {
    public var id: String
    public var session: String
    public var byPerson: Bool
    public var date: Date?
    public var text: String
}

public enum Transcript {
    /// A line of a file, ended by a zero, for as long as it is looked at.
    struct Line {
        let start: UnsafePointer<CChar>
        let count: Int

        func has(_ text: StaticString) -> Bool { strstr(start, UnsafeRawPointer(text.utf8Start).assumingMemoryBound(to: CChar.self)) != nil }
        func hasIgnoringCase(_ text: [CChar]) -> Bool { strcasestr(start, text) != nil }
        var data: Data { Data(bytes: start, count: count) }
    }

    /// Every line, without the whole file in memory. Return false to stop.
    static func lines(_ url: URL, from offset: UInt64 = 0, _ body: (Line) -> Bool) {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        defer { Darwin.close(descriptor) }
        if offset > 0 { lseek(descriptor, off_t(offset), SEEK_SET) }
        var size = 1 << 20
        var buffer = UnsafeMutablePointer<CChar>.allocate(capacity: size + 1)
        defer { buffer.deallocate() }
        // Until the first line ends, when it is begun in its middle.
        var skipping = offset > 0
        var held = 0
        while !Task.isCancelled {
            let count = Darwin.read(descriptor, buffer + held, size - held)
            if count < 0, errno == EINTR { continue }
            let end = held + max(count, 0)
            var start = 0
            while let found = memchr(buffer + start, 10, end - start) {
                let at = buffer.distance(to: found.assumingMemoryBound(to: CChar.self))
                buffer[at] = 0
                let line = Line(start: buffer + start, count: at - start)
                if !skipping, !autoreleasepool(invoking: { body(line) }) { return }
                skipping = false
                start = at + 1
            }
            held = end - start
            if count <= 0 {
                buffer[end] = 0
                if !skipping, held > 0 { _ = body(Line(start: buffer + start, count: held)) }
                return
            }
            if start > 0 {
                memmove(buffer, buffer + start, held)
            } else if held == size {
                // One line that does not end is not read into memory.
                guard size < 32 << 20 else {
                    skipping = true
                    held = 0
                    continue
                }
                let larger = UnsafeMutablePointer<CChar>.allocate(capacity: size * 2 + 1)
                memcpy(larger, buffer, held)
                buffer.deallocate()
                buffer = larger
                size *= 2
            }
        }
    }

    private static func object(_ line: Line) -> [String: Any]? { try? JSONSerialization.jsonObject(with: line.data) as? [String: Any] }

    static func cwd(_ url: URL) -> String? {
        var found: String?
        var seen = 0
        lines(url) { line in
            seen += 1
            if line.has("\"cwd\":") { found = object(line)?["cwd"] as? String }
            return found == nil && seen < 50
        }
        return found
    }

    // MARK: Sessions

    /// The sessions of a project, the newest first.
    public static func sessions(_ folder: URL, most: Int = 300) -> [SessionInfo] {
        let files = ClaudeHome.names(in: folder, most: 20_000).filter { $0.hasSuffix(".jsonl") }.compactMap { name -> (URL, Date, Int)? in
            let url = folder.appendingPathComponent(name)
            guard let info = try? FileManager.default.attributesOfItem(atPath: url.path), info[.type] as? FileAttributeType == .typeRegular,
                let date = info[.modificationDate] as? Date
            else { return nil }
            return (url, date, info[.size] as? Int ?? 0)
        }
        return files.sorted { $0.1 > $1.1 }.prefix(most).compactMap { url, date, size in
            // Nothing was said in one without a title.
            guard !Task.isCancelled, let (title, cwd) = head(url, size) else { return nil }
            return SessionInfo(
                id: url.deletingPathExtension().lastPathComponent, url: url, title: Masked.text(title), changed: date, bytes: size, cwd: cwd)
        }
    }

    /// Its title and folder. The latest title is near the end, the first words
    /// of the person near the start.
    private static func head(_ url: URL, _ size: Int) -> (String, String)? {
        var title = "", first = "", cwd = ""
        func look(_ line: Line) {
            guard let found = object(line) else { return }
            switch found["type"] as? String {
            case "ai-title": title = found["aiTitle"] as? String ?? title
            case "custom-title": title = found["customTitle"] as? String ?? title
            case "summary": if title.isEmpty { title = found["summary"] as? String ?? "" }
            case "user": if first.isEmpty, let said = words(found), said.byPerson { first = said.text }
            default: break
            }
            if cwd.isEmpty { cwd = found["cwd"] as? String ?? "" }
        }
        var count = 0
        lines(url) { line in
            count += 1
            look(line)
            return count < 60 && (first.isEmpty || title.isEmpty || cwd.isEmpty)
        }
        let tail = UInt64(128 << 10)
        if UInt64(size) > tail {
            lines(url, from: UInt64(size) - tail) { line in
                if line.has("-title\"") { look(line) }
                return true
            }
        }
        // A title of nothing that can be seen is none.
        func seen(_ text: String) -> Bool { Text.clean(text).unicodeScalars.contains { !$0.properties.isWhitespace && $0.properties.generalCategory != .format } }
        let shown = seen(title) ? title : Text.opening(Masked.text(first))
        return seen(shown) ? (shown, cwd) : nil
    }

    /// What a person or the model said in a line, not what tools did.
    static func words(_ line: [String: Any]) -> (byPerson: Bool, text: String)? {
        guard let type = line["type"] as? String, type == "user" || type == "assistant", line["isMeta"] as? Bool != true,
            line["isSidechain"] as? Bool != true, let message = line["message"] as? [String: Any]
        else { return nil }
        var text = ""
        if let whole = message["content"] as? String { text = whole } else {
            let parts = message["content"] as? [[String: Any]] ?? []
            text = parts.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !(type == "user" && text.hasPrefix("<")) else { return nil }
        return (type == "user", text)
    }

    /// Where this was said, the newest session first.
    public static func search(_ sessions: [SessionInfo], _ query: String, most: Int = 100) -> [SessionMatch] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard needle.count > 1 else { return [] }
        // What has no sign that JSON writes otherwise is in the line as it is.
        let plain = needle.utf8.allSatisfy { $0 >= 32 && $0 < 127 && $0 != 34 && $0 != 92 && $0 != 47 }
        let quick = plain ? needle.utf8CString.map { $0 } : nil
        var found: [SessionMatch] = []
        for session in sessions {
            var number = 0
            var own: [SessionMatch] = []
            lines(session.url) { line in
                number += 1
                guard !Task.isCancelled else { return false }
                if let quick, !line.hasIgnoringCase(quick) { return true }
                guard line.has("\"text\"") || line.has("\"content\":\""),
                    line.has("\"user\"") || line.has("\"assistant\""),
                    let read = object(line), let said = words(read)
                else { return true }
                guard said.text.range(of: needle, options: .caseInsensitive) != nil else { return true }
                // A secret can not be found out by searching.
                let text = Masked.text(said.text)
                guard let place = text.range(of: needle, options: .caseInsensitive) else { return true }
                own.append(SessionMatch(
                    id: "\(session.id) \(number)", session: session.id, byPerson: said.byPerson,
                    date: (read["timestamp"] as? String).flatMap(date), text: around(text, place)))
                return own.count < most
            }
            found += own.reversed()
            if found.count >= most || Task.isCancelled { break }
        }
        return Array(found.prefix(most))
    }

    private static func around(_ text: String, _ place: Range<String.Index>) -> String {
        let start = text.index(place.lowerBound, offsetBy: -120, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(place.upperBound, offsetBy: 200, limitedBy: text.endIndex) ?? text.endIndex
        // From word to word.
        let from = start == text.startIndex ? start : text[start..<place.lowerBound].firstIndex(where: \.isWhitespace) ?? start
        let to = end == text.endIndex ? end : text[place.upperBound..<end].lastIndex(where: \.isWhitespace) ?? end
        return text[from..<to].split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func date(_ text: String) -> Date? {
        let form = ISO8601DateFormatter()
        form.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return form.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    // MARK: Usage

    /// The model of the last answer, read from the end of the file only.
    public static func lastModel(_ url: URL, size: Int) -> String? {
        var found: String?
        let tail = UInt64(256 << 10)
        lines(url, from: UInt64(size) > tail ? UInt64(size) - tail : 0) { line in
            guard line.has("\"model\":"), line.has("\"assistant\""), let read = object(line),
                read["type"] as? String == "assistant", read["isSidechain"] as? Bool != true,
                let model = (read["message"] as? [String: Any])?["model"] as? String, model != "<synthetic>"
            else { return true }
            found = model
            return true
        }
        return found
    }

    /// Only what the file says. An answer of several lines counts once.
    public static func usage(_ url: URL) -> SessionUsage? {
        var found: SessionUsage?
        var written: [String: Int] = [:]
        lines(url) { line in
            guard line.has("\"usage\":{"), line.has("\"assistant\""), let read = object(line),
                read["type"] as? String == "assistant", read["isSidechain"] as? Bool != true,
                let message = read["message"] as? [String: Any], let usage = message["usage"] as? [String: Any],
                let model = message["model"] as? String, model != "<synthetic>"
            else { return true }
            func count(_ key: String) -> Int { max(0, (usage[key] as? NSNumber)?.intValue ?? 0) }
            let out = count("output_tokens")
            let id = message["id"] as? String ?? read["uuid"] as? String ?? UUID().uuidString
            written[id] = max(written[id] ?? 0, out)
            found = SessionUsage(
                model: model, effort: read["effort"] as? String ?? "",
                context: count("input_tokens") + count("cache_creation_input_tokens") + count("cache_read_input_tokens") + out)
            return true
        }
        found?.written = written.values.reduce(0) { $0.addingReportingOverflow($1).partialValue }
        return found
    }

    /// The file of a session, whatever project it is in.
    public static func file(_ session: String, in home: ClaudeHome, cwd: String?) -> URL? {
        guard UUID(uuidString: session) != nil else { return nil }
        let name = session + ".jsonl"
        if let cwd {
            let near = home.project(cwd).appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: near.path) { return near }
        }
        return ClaudeHome.names(in: home.projects).lazy.map { home.projects.appendingPathComponent($0).appendingPathComponent(name) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }
}
