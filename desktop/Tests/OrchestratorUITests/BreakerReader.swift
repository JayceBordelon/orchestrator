import AppKit
import Vision

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Reads what is drawn, with the system's text recognition on the pixels. It
/// knows nothing of the app, so it can not agree with a card that is wrong.
@MainActor
enum BreakerReader {
    static func lines(_ card: BreakerRig.Card, _ rig: BreakerRig, _ scale: CGFloat = 3, _ languages: [String] = ["en-US"]) -> [String] { lines(card.host, rig, scale, languages) }

    static func lines(_ view: NSView, _ rig: BreakerRig, _ scale: CGFloat = 3, _ languages: [String] = ["en-US"]) -> [String] {
        let box = view.bounds
        guard let ink = rig.ink(view, scale), let image = ink.bitmap.cgImage, box.width > 20,
            let context = CGContext(
                data: nil, width: Int(box.width * scale), height: Int(box.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return [] }
        // On an even ground, so only the letters count.
        context.setFillColor(rig.dark ? CGColor(red: 0.05, green: 0.15, blue: 0.16, alpha: 1) : CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        let all = CGRect(x: 0, y: 0, width: context.width, height: context.height)
        context.fill(all)
        context.draw(image, in: all)
        guard let flat = context.makeImage() else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = languages
        request.minimumTextHeight = 0.01
        try? VNImageRequestHandler(cgImage: flat).perform([request])
        return (request.results ?? []).sorted { $0.boundingBox.midY > $1.boundingBox.midY }.compactMap { $0.topCandidates(1).first?.string }
    }

    /// Letters and digits that are easy to tell apart, so a misread stroke is no fault.
    static func core(_ text: String) -> String {
        let folded = text.lowercased().map { character -> Character in
            switch character {
            case "l", "i", "|", "1", "!": "i"
            case "o", "0", "q": "o"
            case "s", "5": "s"
            case "b", "8", "6": "b"
            case "z", "2": "z"
            case "g", "9": "g"
            default: character
            }
        }
        return String(folded.filter { $0.isASCII && ($0.isLetter || $0.isNumber) })
    }

    /// How near the nearest unbroken stretch of `read` is to `text`: 1 is the same,
    /// each letter that is missing, wrong or too many takes its share away.
    static func share(of text: String, in read: String) -> Double {
        let a = Array(core(text)), b = Array(core(read))
        guard !a.isEmpty else { return 1 }
        // A stretch may begin and end anywhere.
        var row = [Int](repeating: 0, count: b.count + 1)
        for (i, x) in a.enumerated() {
            var corner = row[0]
            row[0] = i + 1
            for (j, y) in b.enumerated() {
                let next = min(corner + (x == y ? 0 : 1), row[j] + 1, row[j + 1] + 1)
                corner = row[j + 1]
                row[j + 1] = next
            }
        }
        return 1 - Double(row.min() ?? a.count) / Double(a.count)
    }

    /// The parts of a text up to each place where a sentence or a clause ends: a
    /// mark with a space or nothing after it, so no dot in a file's name, or one
    /// of Japanese.
    static func clauses(_ text: String) -> [String] {
        var ends: [String] = [], part = ""
        let all = Array(text)
        for (index, character) in all.enumerated() {
            part.append(character)
            let next = index + 1 < all.count ? all[index + 1] : " "
            if ".!?,;:".contains(character), next == " " { ends.append(part) }
            if "。、！？".contains(character) { ends.append(part) }
        }
        return ends
    }

    // MARK: The rules, measured by their own means

    private static let separators = Set("/\\._-:?&=,;@+#")

    /// The parts that must stay whole: words, cut after their separators.
    static func parts(_ text: String) -> [String] {
        var out: [String] = [], now = ""
        for character in text {
            if character.isWhitespace { if !now.isEmpty { out.append(now) }; now = ""; continue }
            now.append(character)
            if separators.contains(character) { out.append(now); now = "" }
        }
        return now.isEmpty ? out : out + [now]
    }

    static func width(_ text: String, _ size: CGFloat, bold: Bool) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)]).width
    }

    /// Lines a name takes, as far on each as its parts go.
    static func linesNeeded(_ text: String, _ size: CGFloat, _ room: CGFloat, bold: Bool) -> Int {
        var lines = 1, used: CGFloat = 0
        for part in parts(text) {
            let wide = width(part, size, bold: bold)
            if used > 0, used + wide > room { lines += 1; used = 0 }
            // One that is wider than a line takes as many as it needs.
            // Broken at characters a line is never quite full.
            lines += Int(max(0, (wide / max(room - 0.8 * size, 1)).rounded(.up) - 1))
            used = wide > room ? wide.truncatingRemainder(dividingBy: room) : used + wide
        }
        return lines
    }

    /// What the rules want a card to say of progress, from what was told.
    static func stateWords(_ row: AgentRow) -> String {
        guard let told = row.progress, told.total > 0, [.working, .needsYou, .idle].contains(row.state) else { return row.state.word }
        return "\(row.state.word) \(told.done)/\(told.total)"
    }

    static func working(_ row: AgentRow) -> String {
        guard let told = row.progress else { return row.activity }
        let stands = told.still > 0 ? "Not moved for \(told.still) min." : ""
        if told.now.isEmpty { return stands.isEmpty ? row.activity : stands }
        return stands.isEmpty ? told.now : "\(told.now). \(stands)"
    }

    /// Japanese counts as read, its full stops and the rest do not.
    static func isWide(_ text: String) -> Bool { text.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) } }

    static func key(_ text: String) -> String {
        text.reduce(into: "") { $0 += isWide(String($1)) ? String($1) : core(String($1)) }
    }

    /// The starts of `text` that a card may be showing when its last read line is
    /// `last`, longest first. Empty when the line is not found in it: then nothing
    /// is known.
    static func drawnStarts(of text: String, last: String) -> [String] {
        let wanted = key(last)
        guard wanted.count >= 3 else { return [] }
        var kept = "", ends: [String.Index] = []
        for index in text.indices {
            let part = key(String(text[index]))
            if !part.isEmpty { kept += part; ends.append(contentsOf: Array(repeating: text.index(after: index), count: part.count)) }
        }
        var found: [String] = [], from = kept.startIndex
        while let range = kept.range(of: wanted, range: from..<kept.endIndex) {
            var end = ends[kept.distance(from: kept.startIndex, to: range.upperBound) - 1]
            // Punctuation after it is drawn with it.
            while end < text.endIndex, ")].!?,;:\"'`。、".contains(text[end]) { end = text.index(after: end) }
            found.append(String(text[..<end]))
            from = kept.index(after: range.lowerBound)
        }
        return found.reversed()
    }

    /// How many lines of neutral letters stand above the first coloured line, which
    /// is the state. Nil where no coloured line is found. By pixels alone.
    static func linesOfTheName(_ pixels: Pixels, _ size: CGSize) -> Int? {
        var lines = 0, isIn = false, ink = 0, coloured = 0
        for y in Int(8 * pixels.scale)..<max(Int((size.height - 12) * pixels.scale), Int(8 * pixels.scale) + 1) where y < pixels.height {
            var row = 0, tinted = 0
            for x in Int(10 * pixels.scale)..<max(min(Int((size.width - 10) * pixels.scale), pixels.width), Int(10 * pixels.scale) + 1) {
                let c = pixels.at(x, y)
                guard c.a > 0.5 else { continue }
                row += 1
                let top = max(c.r, c.g, c.b), low = min(c.r, c.g, c.b)
                if top - low > 0.25 { tinted += 1 }
            }
            if row > 0 { isIn = true; ink += row; coloured += tinted } else if isIn {
                if coloured * 2 > ink { return lines }
                lines += 1; isIn = false; ink = 0; coloured = 0
            }
        }
        return nil
    }

    /// Whether there is no room for two more lines under what is drawn, by pixels.
    static func isFull(_ card: BreakerRig.Card, _ rig: BreakerRig) -> Bool {
        guard let pixels = rig.ink(card.host, 1) else { return false }
        let height = card.host.bounds.height
        var lowest: CGFloat = 0
        // The line of its progress stands in the last points and is no text.
        var y = Int(height) - 12
        while y > 0 {
            if pixels.hasInk(CGRect(x: 8, y: CGFloat(y), width: card.host.bounds.width - 16, height: 1)) { lowest = CGFloat(y); break }
            y -= 1
        }
        return height - 13 - lowest < 2.2 * 21 * card.card.scale
    }

    /// Two texts on one place are read as a line that is neither. So each line that is
    /// read on a card is a stretch of what it says, by two of three scales.
    static func mixed(_ rig: BreakerRig) -> [Violation] {
        var out: [Violation] = []
        for card in rig.cards where card.frame.minX >= rig.stage.frames.row.minX - 1 && card.frame.maxX <= rig.stage.frames.row.maxX + 1 {
            guard (card.host.superview?.alphaValue ?? 0) > 0.9, card.host.superview?.isHidden == false else { continue }
            let said = Oracles.texts(card.card).map(\.0).joined(separator: " ")
            // Other letters are not read. Other punctuation is no letter.
            guard said.unicodeScalars.allSatisfy({ $0.isASCII || !$0.properties.isAlphabetic }) else { continue }
            // Emoji are no letters to read.
            guard !said.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation || $0.value == 0xFE0F || $0.value == 0x200D }) else { continue }
            guard !said.split(separator: " ").contains(where: { $0.count > 20 && !$0.contains("-") && !$0.contains("/") }) else { continue }
            func strange(_ scale: CGFloat) -> [String] {
                lines(card, rig, scale).filter { line in
                    // A name cut in its middle is two stretches of it.
                    ellipses(line, said).split(separator: "…").contains { part in
                        let plain = part.folding(options: .diacriticInsensitive, locale: nil)
                        // A run of two or three letters is the bars of a progress line.
                        return plain.filter(\.isLetter).count >= 6 && Set(plain.lowercased().filter(\.isLetter)).count > 3 && share(of: plain, in: said.folding(options: .diacriticInsensitive, locale: nil)) < 0.82
                    }
                }
            }
            // A line that starts with the hyphen of a word, as it is read.
            let dash = lines(card, rig, 3).first { ($0.hasPrefix("-") || $0.hasPrefix("\u{2011}")) && $0.dropFirst().first?.isLetter == true }
            if let dash, said.contains(String(dash.dropFirst().prefix { $0.isLetter }.prefix(4))), !said.split(separator: " ").contains(where: { $0.hasPrefix("-") }), lines(card, rig, 4).contains(where: { $0.hasPrefix("-") || $0.hasPrefix("\u{2011}") }) {
                out.append(Violation(kind: "read: a line starts with a hyphen", detail: "'\(dash)' on '\(said.prefix(60))'"))
            }
            let first = strange(3)
            if ProcessInfo.processInfo.environment["BREAKER_READ"] == "1" { print("mixed: \(card.id) reads \(lines(card, rig, 3)) of '\(said)'") }
            guard !first.isEmpty else { continue }
            if !strange(4).isEmpty || !strange(2).isEmpty { out.append(Violation(kind: "read: text over text", detail: "'\(first[0])' of '\(said.prefix(120))'")) }
        }
        return out
    }

    /// An ellipsis may be read as two dots, or as one between letters that are not
    /// side by side with a dot in what was said.
    static func ellipses(_ line: String, _ said: String) -> String {
        let letters = Array(line.replacingOccurrences(of: "\\.{2,}", with: "…", options: .regularExpression))
        return String(letters.indices.map { at in
            let isCut = letters[at] == "." && at > 0 && at + 1 < letters.count && letters[at - 1].isLetter && letters[at + 1].isLetter
                && !said.contains(String(letters[(at - 1)...(at + 1)]))
            return isCut ? "…" : letters[at]
        })
    }

    static func check(_ rig: BreakerRig) -> [Violation] {
        var out: [Violation] = []
        for card in rig.cards where card.frame.minX >= rig.stage.frames.row.minX - 1 && card.frame.maxX <= rig.stage.frames.row.maxX + 1 {
            let row = card.card.row
            guard row.name.unicodeScalars.allSatisfy({ $0.isASCII }), (card.host.superview?.alphaValue ?? 0) > 0.9, card.host.superview?.isHidden == false else { continue }
            // Not where the row fades out beside a count.
            let row0 = rig.stage.frames.row, counts = rig.stage.counts
            if counts.left > 0, card.frame.minX < row0.minX + 120 { continue }
            if counts.right > 0, card.frame.maxX > row0.maxX - 120 { continue }
            let note = row.state == .needsYou ? row.question?.gist ?? "" : row.state == .working ? working(row) : row.activity
            let inset = AgentCard.inset(card.card.width, card.card.scale), room = card.card.width - inset.leading - inset.trailing
            // A fault is one that it reads at every size, a letter misread once is none.
            var faults: [Violation]?
            for scale in [3, 4, 2] as [CGFloat] {
                let found = judge(
                    name: row.name, state: stateWords(row), note: note, isChip: card.card.form == .chips, hasNote: card.card.form == .cards,
                    read: lines(card, rig, scale), room: room, scale: card.card.scale, isFull: isFull(card, rig),
                    made: card.card.form == .cards ? AgentCardText.made(row) : "")
                faults = faults.map { old in old.filter { fault in found.contains { $0.kind == fault.kind } } } ?? found
                if faults?.isEmpty == true { break }
            }
            out += faults ?? []
        }
        return out + mixed(rig)
    }

    /// The rules for what a card says, against what was read on it.
    static func judge(
        name: String, state: String, note: String, isChip: Bool, hasNote: Bool, read: [String], room: CGFloat, scale: CGFloat, isFull: Bool = false, made: String = ""
    ) -> [Violation] {
        var out: [Violation] = []
        let all = read.joined(separator: " ")
        // Endless words are not read well enough to be judged.
        guard !(note + " " + name).split(separator: " ").contains(where: { $0.count > 20 && !$0.contains("-") && !$0.contains("/") }) else { return out }
        // A note that only repeats itself has no place to tell where it stops.
        let words = note.split(separator: " ")
        guard words.count < 8 || Set(words).count * 2 > words.count else { return out }
        // Where it takes Latin letters for others, it has not read the card.
        let wrong = all.unicodeScalars.filter { $0.properties.isAlphabetic && !$0.isASCII }.count
        guard wrong * 10 < all.count else { return out }
        // A name is whole, but in a chip, or past three lines at 11 pt.
        let mayShorten = isChip || linesNeeded(name, 11, room, bold: true) > 3
        if !mayShorten, core(name).count > 2, Set(core(name)).count > 1, share(of: name, in: all) < 0.88 {
            out.append(Violation(kind: "read: a name is not whole", detail: "'\(name)' reads '\(all)'"))
        }
        if !isChip, share(of: state, in: all) < 0.75 { out.append(Violation(kind: "read: no state", detail: "'\(state)' in '\(all)'")) }
        if !mayShorten, !note.contains("…"), !note.contains(".."), all.contains("…") || all.contains("..") {
            out.append(Violation(kind: "read: an ellipsis", detail: "'\(all)' of '\(note)'"))
        }
        // A part that fits at 11 pt stands whole on one line.
        func broken(_ text: String, bold: Bool) -> String? {
            parts(text).first { part in
                core(part).count > 4 && part.unicodeScalars.allSatisfy(\.isASCII) && width(part, 11, bold: bold) <= room
                    && !read.contains { share(of: part, in: $0) >= 0.8 } && share(of: part, in: all) >= 0.8
            }
        }
        if !mayShorten, let part = broken(name, bold: true) { out.append(Violation(kind: "read: a name breaks inside a word", detail: "'\(part)' in \(read)")) }
        guard hasNote, note.unicodeScalars.allSatisfy({ $0.isASCII }), !note.contains(".."), core(note).count > 6 else { return out }
        // Where it may stop: after a sentence or clause, or without any after a word.
        var ends: [String] = [note] + clauses(note), cuts: Set<String> = []
        let inner = note.trimmingCharacters(in: CharacterSet(charactersIn: ".!?,;: "))
        let hasNoClause = clauses(inner).isEmpty
        if hasNoClause || isFull {
            // On a card that is full a note whose first clause does not fit ends at
            // its last whole word. Not later than that clause.
            let first = clauses(inner).first ?? inner
            let words = first.split(separator: " ")
            ends += (1..<max(words.count, 2)).map { words.prefix($0).joined(separator: " ") }
            // A word wider than the card may be cut at the end of its last line (B44),
            // once that line is full (B57): at any letter, so the cut is judged by room.
            var said = ""
            for word in note.split(separator: " ", omittingEmptySubsequences: false) {
                if isFull, width(String(word), 11, bold: false) > room {
                    var part = ""
                    for character in word {
                        part.append(character)
                        ends.append(said + part); cuts.insert(said + part)
                    }
                }
                said += word + " "
            }
        }
        let choices = ends.filter { core($0).count > 2 }
        // The longest of those that are there.
        let there = choices.filter { share(of: $0, in: all) >= 0.88 }.max { core($0).count < core($1).count }
        guard let there else {
            // The name comes first, up to three lines, then the note gives way.
            // On a full card it gives way to whose agent it is as well.
            if linesNeeded(name, 15 * scale, room, bold: true) < 3, made.isEmpty || !isFull {
                out.append(Violation(kind: "read: a note is neither whole nor whole clauses", detail: "'\(all)' of '\(note)'"))
            }
            return out
        }
        // Cut after a separator, the last line has no room for the next letter.
        let lastCut = read.last.flatMap { last in cuts.filter { core(last).hasSuffix(String(core($0).suffix(6))) }.max { $0.count < $1.count } }
        // Only a cut of three letters or more, where all that was read ends, can be told
        // from a line that merely ends alike (seeds 118, 2191 and 768).
        let shownCut = read.last.flatMap { last in
            cuts.filter { core($0).count > 2 && core(last).hasSuffix(String(core($0).suffix(6))) && core(all).hasSuffix(String(core($0).suffix(16))) && share(of: $0, in: all) >= 0.88 }.max { $0.count < $1.count }
        }
        if let shownCut, let last = read.last, let next = note.dropFirst(shownCut.count).first,
            width(last + String(next), 14 * scale, bold: false) <= room
        {
            out.append(Violation(kind: "read: a long word is cut with room left on its line", detail: "'\(last)' then '\(next)' of '\(note)'"))
            return out
        }
        // Cut where its last line is full, as it may be.
        if lastCut != nil, there != note { return out }
        if there != note {
            let after = core(String(note.dropFirst(there.count)))
            if after.count > 5, core(all).contains(core(there).suffix(8) + after.prefix(4)) {
                out.append(Violation(kind: "read: a note goes on and stops inside a clause", detail: "'\(all)' of '\(note)'"))
            }
        }
        if let part = broken(there, bold: false) { out.append(Violation(kind: "read: a note breaks inside a word", detail: "'\(part)' in \(read)")) }
        return out
    }
}
