import AppKit
import Vision

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Reads what is drawn, with the system's text recognition on the pixels. It
/// knows nothing of the app, so it can not agree with a card that is wrong.
@MainActor
enum BreakerReader {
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
}
