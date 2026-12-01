import AppKit
import Vision
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Text as it is read from pixels, with its place, and what is behind it.
@MainActor
enum BreakerEye {
    struct Line { var text: String; var box: CGRect }

    static func ink(_ view: NSView, dark: Bool, scale: CGFloat = 2) -> Pixels? {
        let size = view.bounds.size
        guard size.width >= 1, size.height >= 1,
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        bitmap.size = size
        memset(bitmap.bitmapData!, 0, bitmap.bytesPerRow * bitmap.pixelsHigh)
        let worlds = MockupGateTests.findAll(WorldView.self, in: view) as [NSView]
        worlds.forEach { $0.isHidden = true }
        NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: bitmap) }
        worlds.forEach { $0.isHidden = false }
        return Pixels(bitmap, scale)
    }

    static func lines(_ pixels: Pixels, dark: Bool, keepsCut: Bool = false, only: CGRect? = nil) -> [Line] {
        guard let image = pixels.bitmap.cgImage,
            let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return [] }
        let all = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(dark ? CGColor(red: 0.05, green: 0.15, blue: 0.16, alpha: 1) : CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(all)
        context.draw(image, in: all)
        guard let flat = context.makeImage() else { return [] }
        if let only {
            let place = CGRect(x: only.minX * pixels.scale, y: only.minY * pixels.scale, width: only.width * pixels.scale, height: only.height * pixels.scale)
            return flat.cropping(to: place).map { read($0, pixels.scale) } ?? []
        }
        // Large pictures are read in tiles that overlap, whole ones lose lines.
        // Wide ones overlap by more than any line of a page is long.
        let tile = Int(1000 * pixels.scale), step = Int(800 * pixels.scale), wide = Int(1400 * pixels.scale), aside = Int(600 * pixels.scale)
        if image.width > tile * 3 / 2 || image.height > tile * 3 / 2 {
            var found: [Line] = []
            for y in stride(from: 0, to: max(image.height - tile / 5, 1), by: step) {
                for x in stride(from: 0, to: max(image.width - (wide - aside), 1), by: aside) {
                    let place = CGRect(x: x, y: y, width: min(wide, image.width - x), height: min(tile, image.height - y))
                    guard let part = flat.cropping(to: place) else { continue }
                    for line in read(part, pixels.scale) {
                        let box = line.box.offsetBy(dx: CGFloat(x) / pixels.scale, dy: CGFloat(y) / pixels.scale)
                        // Cut by its tile, the next one has it whole.
                        if x > 0, line.box.minX < 4, !keepsCut { continue }
                        if let known = found.firstIndex(where: { $0.box.intersection(box).width > min($0.box.width, box.width) * 0.6 && abs($0.box.midY - box.midY) < 6 }) {
                            // The one before was cut by its tile, this one is whole.
                            if box.width > found[known].box.width + 4 { found[known] = Line(text: line.text, box: box) }
                            continue
                        }
                        found.append(Line(text: line.text, box: box))
                    }
                }
            }
            return found.sorted { ($0.box.minY, $0.box.minX) < ($1.box.minY, $1.box.minX) }
        }
        return read(flat, pixels.scale)
    }

    private static func read(_ image: CGImage, _ scale: CGFloat) -> [Line] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]
        request.minimumTextHeight = 0.004
        try? VNImageRequestHandler(cgImage: image).perform([request])
        let w = CGFloat(image.width) / scale, h = CGFloat(image.height) / scale
        return (request.results ?? []).compactMap { result in
            guard let text = result.topCandidates(1).first?.string else { return nil }
            let b = result.boundingBox
            return Line(text: text, box: CGRect(x: b.minX * w, y: (1 - b.maxY) * h, width: b.width * w, height: b.height * h))
        }.sorted { ($0.box.minY, $0.box.minX) < ($1.box.minY, $1.box.minX) }
    }

    /// The contrast of each line that was read, from the finished picture: its
    /// most extreme pixels against the line's own ground, which is what most of
    /// its box is. It knows nothing of layers, so a panel is no text.
    /// The measure is good to 8 percent, so a fault is what is under 4.5 for sure.
    static func faint(_ picture: NSBitmapImageRep, _ scale: CGFloat, _ lines: [Line], least: Double = 4.14) -> [Violation] {
        var out: [Violation] = []
        for line in lines where line.text.filter({ $0.isLetter }).count > 2 {
            // Boxes are a few points off in large pictures, and a dense run of one
            // letter leaves no ground to measure against.
            guard Set(line.text.lowercased().filter(\.isLetter)).count > 2, let ratio = ratio(picture, scale, line.box.insetBy(dx: -2, dy: -3)) else { continue }
            if ratio < least { out.append(Violation(kind: "contrast under \(least)", detail: String(format: "%.2f '%@'", ratio, line.text))) }
        }
        return out
    }

    static func ratio(_ picture: NSBitmapImageRep, _ scale: CGFloat, _ box: CGRect) -> Double? {
        let x0 = max(0, Int(box.minX * scale)), x1 = min(picture.pixelsWide, Int(box.maxX * scale))
        let y0 = max(0, Int(box.minY * scale)), y1 = min(picture.pixelsHigh, Int(box.maxY * scale))
        guard x1 - x0 > 8, y1 - y0 > 6 else { return nil }
        var tones: [Double] = []
        for y in y0..<y1 { for x in x0..<x1 {
            guard let c = picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            tones.append(Pixels.luminance((Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent), 1)))
        } }
        guard tones.count > 200 else { return nil }
        tones.sort()
        // Text covers the lesser part, so the middle is the ground.
        let ground = tones[tones.count / 2]
        let low = tones[tones.count / 200], high = tones[tones.count - 1 - tones.count / 200]
        let ink = abs(high - ground) > abs(ground - low) ? high : low
        return (max(ink, ground) + 0.05) / (min(ink, ground) + 0.05)
    }
}

/// Settings, judged from its pixels. The rig that opens it is desktop's.
@MainActor
final class BreakerSettingsTests: XCTestCase {
    static let sizes: [(CGSize, CGFloat)] = [
        (CGSize(width: 900, height: 640), 1), (CGSize(width: 1440, height: 900), 1), (CGSize(width: 440, height: 330), 1), (CGSize(width: 520, height: 800), 1.3),
        (CGSize(width: 760, height: 520), 1.6), (CGSize(width: 900, height: 640), 2), (CGSize(width: 1180, height: 700), 0.8), (CGSize(width: 2560, height: 1440), 1),
    ]

    private func rig(_ fill: (SettingsRig) throws -> Void = { _ in }) throws -> SettingsRig {
        let rig = try SettingsRig()
        try rig.memories()
        try rig.rest()
        try fill(rig)
        return rig
    }

    /// What must be so on every page, from what is drawn.
    /// Two texts on one place are read as one line that is neither. So a line that is
    /// no stretch of what the page says with ample room is one, or a misreading,
    /// which is why three scales must agree.
    static func strange(_ text: String, _ known: String) -> Bool {
        let plain = text.folding(options: .diacriticInsensitive, locale: nil)
        guard plain.filter(\.isLetter).count >= 8 else { return false }
        return BreakerReader.share(of: plain, in: known) < likeness
    }

    /// A line over two rows that were also read, each as itself, is none.
    static func isGhost(_ line: BreakerEye.Line, _ lines: [BreakerEye.Line], _ known: String) -> Bool {
        lines.filter { $0.box != line.box && line.box.insetBy(dx: -8, dy: -4).contains($0.box) && $0.box.height < line.box.height * 0.6 && $0.text.filter(\.isLetter).count >= 4 && !strange($0.text, known) }.count >= 2
    }

    static let likeness = 0.82

    /// The texts of a page where each has its room, to compare what is read elsewhere.
    private func reference(_ rig: SettingsRig, _ page: SettingsPage, dark: Bool = true) -> String {
        rig.model.show(page)
        rig.open(CGSize(width: 1400, height: 3000), scale: 1, dark: dark)
        guard let pixels = BreakerEye.ink(rig.view!, dark: dark) else { return "" }
        // Rows first, then left to right, so what stands in one row is one stretch.
        var rows: [[BreakerEye.Line]] = []
        for line in BreakerEye.lines(pixels, dark: dark) {
            if let last = rows.last?.first, abs(last.box.midY - line.box.midY) < 9 { rows[rows.count - 1].append(line) } else { rows.append([line]) }
        }
        return rows.map { $0.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: " ") }.joined(separator: " ")
    }

    private func faults(_ rig: SettingsRig, dark: Bool, title: String?, known: String? = nil) throws -> [Violation] {
        var out: [Violation] = []
        let view = rig.view!, size = view.bounds.size
        guard let pixels = BreakerEye.ink(view, dark: dark) else { return [Violation(kind: "nothing is drawn", detail: "")] }
        for (edge, rect) in [
            ("left", CGRect(x: 0, y: 0, width: 4, height: size.height)), ("right", CGRect(x: size.width - 4, y: 0, width: 4, height: size.height)),
            ("top", CGRect(x: 0, y: 0, width: size.width, height: 3)), ("foot", CGRect(x: 0, y: size.height - 3, width: size.width, height: 3)),
        ] where pixels.hasInk(rect) { out.append(Violation(kind: "drawn at the \(edge) edge of the window", detail: "\(size)")) }
        let lines = BreakerEye.lines(pixels, dark: dark)
        if lines.isEmpty { out.append(Violation(kind: "nothing can be read", detail: "\(size)")) }
        // A page read in another alphabet was not read.
        let letters = lines.flatMap { $0.text.unicodeScalars }.filter { $0.properties.isAlphabetic }
        let isRead = letters.filter { !$0.isASCII }.count * 4 < letters.count
        if isRead, let title, !lines.contains(where: { BreakerReader.share(of: title, in: $0.text) > 0.85 }),
            // Not at another size either.
            ![3, 1.5, 4].contains(where: { scale in
                BreakerEye.ink(view, dark: dark, scale: scale).map { other in
                    // The list at the side, or the head of the page, by itself too: a few
                    // small words in a large empty picture are lost.
                    (BreakerEye.lines(other, dark: dark) + BreakerEye.lines(other, dark: dark, only: CGRect(x: 0, y: 0, width: min(size.width, 420), height: min(size.height, 420))))
                        .contains { BreakerReader.share(of: title, in: $0.text) > 0.85 }
                } ?? false
            })
        {
            out.append(Violation(kind: "the page does not say its name", detail: "'\(title)' in \(lines.prefix(6).map(\.text))"))
        }
        // What one reading finds and another does not is a letter misread: it counts
        // when three scales find it in the same place.
        let foot = rig.layout.panel.maxY - 44
        func others() -> [[BreakerEye.Line]] { [3, 4].map { scale in BreakerEye.ink(view, dark: dark, scale: scale).map { BreakerEye.lines($0, dark: dark) } ?? [] } }
        func near(_ a: CGRect, _ b: CGRect) -> Bool { abs(a.midY - b.midY) < 8 && a.insetBy(dx: -6, dy: 0).intersects(b) }
        func isCut(_ line: BreakerEye.Line) -> Bool { line.text.contains("…") || line.text.hasSuffix("...") }
        let cut = lines.filter { isCut($0) && $0.box.maxY < foot }, strange = known.map { known in lines.filter { $0.box.maxY < foot && Self.strange($0.text, known) && !Self.isGhost($0, lines, known) } } ?? []
        if !cut.isEmpty || !strange.isEmpty {
            let again = cut.isEmpty ? [] : others()
            let sure = cut.filter { line in again.allSatisfy { $0.contains { isCut($0) && near($0.box, line.box) } } }
            if !sure.isEmpty { out.append(Violation(kind: "an ellipsis", detail: "\(sure.map(\.text))")) }
            // Read again by itself, enlarged, with nothing else in the picture: what is
            // misread among much else is read there. A garble stays one.
            for line in strange where [3, 4].allSatisfy({ scale in
                guard let other = BreakerEye.ink(view, dark: dark, scale: scale) else { return true }
                let place = line.box.insetBy(dx: -24, dy: -8).intersection(CGRect(origin: .zero, size: size))
                let alone = BreakerEye.lines(other, dark: dark, only: place).filter { $0.text.filter(\.isLetter).count >= 4 }
                // The whole of it is strange, or is lost: nothing in the place reads well.
                return !alone.contains { !Self.strange($0.text, known!) && $0.text.filter(\.isLetter).count >= 6 }
            }) {
                print("strange: \(line.text), likeness \(BreakerReader.share(of: line.text.folding(options: .diacriticInsensitive, locale: nil), in: known!))"); out.append(Violation(kind: "text over text", detail: "'\(line.text)' is no text of the page"))
            }
        }
        // What goes out softly at the panel's foot is faint on purpose.
        return out + BreakerEye.faint(try rig.picture(), 2, lines.filter { $0.box.maxY < rig.layout.panel.maxY - 44 })
    }

    private func each(_ rig: SettingsRig, _ what: String, pages: [SettingsPage] = SettingsPage.allCases, sizes: [(CGSize, CGFloat)] = sizes) throws -> String {
        var report: [String: String] = [:], counts: [String: Int] = [:], faint: [String: [String]] = [:]
        let out = ProcessInfo.processInfo.environment["BREAKER_OUT"]
        for page in pages { let known = what == "plain" ? reference(rig, page) : nil
            for (size, scale) in sizes { for dark in [true, false] {
            try autoreleasepool {
                rig.model.show(page)
                rig.open(size, scale: scale, dark: dark)
                for fault in try faults(rig, dark: dark, title: page.title, known: known) {
                    if fault.kind.hasPrefix("contrast") {
                        faint[BreakerReader.core(String(fault.detail.drop { $0 != "'" })), default: []].append("\(page) \(Int(size.width)) text \(scale) \(dark ? "dark" : "light") \(fault.detail)")
                        continue
                    }
                    if fault.kind.hasPrefix("contrast") { print("faint: \(what) \(page) \(dark ? "dark" : "light") \(scale) \(fault.detail)") }
                    counts[fault.kind, default: 0] += 1
                    if report[fault.kind] == nil { report[fault.kind] = "\(what) \(page) \(Int(size.width))x\(Int(size.height)) text \(scale) \(dark ? "dark" : "light"): \(fault.detail)" }
                }
                if let out {
                    try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
                    try MockupGateTests.write(try rig.picture(), "\(out)/\(what)-\(page)-\(Int(size.width))-\(Int(scale * 100))-\(dark ? "dark" : "light").png")
                }
            }
        } } }
        // Faint once is a letter misread. Faint in two sizes or looks is faint.
        for (text, places) in faint where places.count > 1 { counts["faint \(text)"] = places.count; report["faint \(text)"] = places[0] }
        return report.sorted { $0.key < $1.key }.map { "\(counts[$0.key]!) times \($0.key), first \($0.value)" }.joined(separator: "\n")
    }

    func testEveryPageAtEverySize() throws {
        let rig = try rig()
        defer { rig.close() }
        XCTAssertEqual(try each(rig, "plain"), "")
    }

    func testEmptyPages() throws {
        let rig = try SettingsRig()
        defer { rig.close() }
        XCTAssertEqual(try each(rig, "empty", sizes: [(CGSize(width: 900, height: 640), 1), (CGSize(width: 440, height: 330), 1), (CGSize(width: 900, height: 640), 2)]), "")
    }

    /// Memories, files, skills and sessions as hostile as they can be.
    func testHostileContent() throws {
        let rig = try rig { rig in
            for (index, name) in Sample.names.enumerated() {
                let safe = "m\(index)"
                let about = Sample.sentences[index % Sample.sentences.count]
                try rig.put("\(rig.project)/memory/\(safe).md", SettingsRig.memory(name.isEmpty ? "x" : name, about, "feedback", String(repeating: about + " ", count: 8)))
                try rig.put(".claude/skills/\(safe)/SKILL.md", "---\nname: \(name)\ndescription: \(about) \(String(repeating: "W", count: 60))\n---\n")
                try rig.put("\(rig.project)/s\(index).jsonl", "{\"type\":\"user\",\"cwd\":\"/x\",\"message\":{\"content\":\"\(about.replacingOccurrences(of: "\"", with: "'").replacingOccurrences(of: "\\", with: "/"))\"}}\n{\"type\":\"ai-title\",\"aiTitle\":\"\(name.replacingOccurrences(of: "\t", with: " ").filter { $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" })\"}\n")
            }
            try rig.put("\(rig.project)/memory/long.md", SettingsRig.memory(String(repeating: "n", count: 300), String(repeating: "x", count: 900), "project", "b"))
            try rig.put("CLAUDE.md", String(repeating: "# A long file\n\n" + String(repeating: "word ", count: 200) + "\n", count: 40))
        }
        defer { rig.close() }
        XCTAssertEqual(try each(rig, "hostile", sizes: [(CGSize(width: 900, height: 640), 1), (CGSize(width: 440, height: 330), 1), (CGSize(width: 760, height: 520), 1.6)]), "")
    }

    /// B41. A page that has more than it shows fades out at the panel's foot, it
    /// slices no line. And it does have more, or nothing is tested.
    func testB41PagesFadeOutAtTheFoot() throws {
        let rig = try rig { rig in
            for index in 0..<30 { try rig.put("\(rig.project)/memory/m\(index).md", SettingsRig.memory("memory-\(index)", "About something that takes a line or two of text to say \(index)", "feedback", "b")) }
        }
        defer { rig.close() }
        var scrolled = 0
        for page in [SettingsPage.orchestrator, .memories, .skills, .sessions] {
            for height in stride(from: CGFloat(330), through: 520, by: 19) {
                for dark in [true, false] {
                    try autoreleasepool {
                        rig.model.show(page)
                        rig.open(CGSize(width: 760, height: height), scale: 1, dark: dark)
                        let pixels = try XCTUnwrap(BreakerEye.ink(rig.view!, dark: dark)), panel = rig.layout.panel
                        func most(_ rect: CGRect) -> Double {
                            var most = 0.0
                            for y in max(0, Int(rect.minY * 2))..<min(pixels.height, Int(rect.maxY * 2)) {
                                for x in max(0, Int(rect.minX * 2))..<min(pixels.width, Int(rect.maxX * 2)) { most = max(most, pixels.at(x, y).a) }
                            }
                            return most
                        }
                        if most(CGRect(x: panel.minX + 20, y: panel.maxY - 40, width: panel.width - 40, height: 40)) > 0.5 { scrolled += 1 }
                        let foot = most(CGRect(x: panel.minX + 20, y: panel.maxY - 2, width: panel.width - 40, height: 1.5))
                        XCTAssertLessThan(foot, 0.3, "\(page) \(Int(height)) high, \(dark ? "dark" : "light"): ink \(foot) at the panel's foot")
                    }
                }
            }
        }
        XCTAssertGreaterThan(scrolled, 10, "no page reaches its foot")
    }

    /// The cells of a list, `BREAKER_LIST=file` with lines of WxH, scale, page, look.
    func testSettingsOnNamedCells() throws {
        guard let list = ProcessInfo.processInfo.environment["BREAKER_LIST"] else { throw XCTSkip("not asked to") }
        let rig = try rig()
        defer { rig.close() }
        let known = Dictionary(uniqueKeysWithValues: SettingsPage.allCases.map { ($0, reference(rig, $0)) })
        var failing = 0, count = 0
        for line in try String(contentsOfFile: list, encoding: .utf8).split(separator: "\n") {
            let part = line.split(separator: " ").map(String.init), numbers = part[0].split(separator: "x").compactMap { Double($0) }
            guard let page = SettingsPage.allCases.first(where: { "\($0)" == part[2] }) else { continue }
            let dark = part[3] == "dark"
            try autoreleasepool {
                rig.model.show(page)
                rig.open(CGSize(width: numbers[0], height: numbers[1]), scale: CGFloat(Double(part[1])!), dark: dark)
                let found = try faults(rig, dark: dark, title: page.title, known: known[page])
                count += 1
                if !found.isEmpty { failing += 1; print("named: \(line): \(found.map(\.detail))") }
            }
        }
        print("named: \(count - failing) pass of \(count)")
        XCTAssertEqual(failing, 0)
    }

    /// One page at one size, a picture of it and what is read. BREAKER_SIZE=WxH,
    /// BREAKER_SCALE, BREAKER_PAGE.
    func testAPageAtASize() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let numbers = environment["BREAKER_SIZE"]?.split(separator: "x").compactMap({ Double($0) }), numbers.count == 2,
            let out = environment["BREAKER_OUT"], let page = SettingsPage.allCases.first(where: { "\($0)" == environment["BREAKER_PAGE"] })
        else { throw XCTSkip("not asked to") }
        let scale = CGFloat(Double(environment["BREAKER_SCALE"] ?? "1") ?? 1)
        let rig = try rig()
        defer { rig.close() }
        for dark in [true, false] {
            rig.model.show(page)
            rig.open(CGSize(width: numbers[0], height: numbers[1]), scale: scale, dark: dark)
            try MockupGateTests.write(try rig.picture(), "\(out)/page-\(dark ? "dark" : "light").png")
            for line in BreakerEye.lines(try XCTUnwrap(BreakerEye.ink(rig.view!, dark: dark)), dark: dark) { print("page: \(dark ? "dark" : "light") \(Int(line.box.minX)) \(Int(line.box.minY)) \(Int(line.box.width)) \(Int(line.box.height)) '\(line.text)'") }
        }
    }

    /// B47. The warm line of a memory has 4.5 on its ground, by the colours of its
    /// pixels: the one of its letters and the middle one of what is around them.
    func testContrastOfTheIndexLine() throws {
        var report = "", judged = 0
        let rig = try rig()
        defer { rig.close() }
        for (size, scale) in [(CGSize(width: 480, height: 2459), 0.8), (CGSize(width: 454, height: 2535), 1.3), (CGSize(width: 667, height: 1705), 0.8), (CGSize(width: 1402, height: 1595), 1.3), (CGSize(width: 900, height: 640), 1)] as [(CGSize, CGFloat)] {
            for dark in [true, false] {
                rig.model.show(.memories)
                rig.open(size, scale: scale, dark: dark)
                let pixels = try XCTUnwrap(BreakerEye.ink(rig.view!, dark: dark)), picture = try rig.picture()
                for line in BreakerEye.lines(pixels, dark: dark) where line.text.contains("index does not") {
                    let box = line.box.insetBy(dx: -2, dy: -3)
                    var tones: [(Double, NSColor)] = []
                    for y in Int(box.minY * 2)..<Int(box.maxY * 2) { for x in Int(box.minX * 2)..<Int(box.maxX * 2) {
                        if let c = picture.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) { tones.append((Pixels.luminance((Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent), 1)), c)) }
                    } }
                    tones.sort { $0.0 < $1.0 }
                    func hex(_ c: NSColor) -> String { String(format: "%02x%02x%02x", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255)) }
                    // The letters' own colour is the one farthest from the ground.
                    let ground = tones[tones.count / 2].0, ink = dark ? tones[tones.count - 1].0 : tones[0].0
                    let exact = (max(ink, ground) + 0.05) / (min(ink, ground) + 0.05)
                    judged += 1
                    if exact < 4.5 { report += "\(size) text \(scale) \(dark ? "dark" : "light"): \(String(format: "%.2f", exact)) on \(hex(tones[tones.count / 2].1))\n" }
                    print("index: exact \(String(format: "%.2f", exact)) \(size) \(scale) \(dark ? "dark" : "light") eye \(BreakerEye.ratio(picture, 2, box) ?? 0) ground \(hex(tones[tones.count / 2].1)) darkest \(hex(tones[0].1)) lightest \(hex(tones[tones.count - 1].1)) pixels \(tones.count)")
                }
            }
        }
        XCTAssertEqual(report, "")
        XCTAssertEqual(judged, 10, "not every size and look was judged")
    }

    /// The placeholders and the lists of the palette and the search.
    func testPaletteAndSearchCanBeRead() throws {
        for dark in [true, false] { for (size, scale) in [(CGSize(width: 1440, height: 900), 1), (CGSize(width: 900, height: 520), 2), (CGSize(width: 520, height: 800), 1.3)] as [(CGSize, CGFloat)] {
            for palette in [true, false] {
                let rig = try BreakerRig(size: size, scale: scale, dark: dark, moves: false)
                defer { rig.close() }
                var world = BreakerWorld()
                for (name, prompt) in BreakerSceneTests.day { world.apply(.join(name, prompt)) }
                rig.model.store.show(phase: .live, rows: world.rows(), journal: world.journal, master: PictureTests.master, masterState: .idle)
                rig.turn(3)
                if palette { rig.model.paletteShown = true } else { rig.model.openSearch("w1:p1") }
                rig.turn(8)
                guard let pixels = BreakerEye.ink(rig.root, dark: dark) else { return XCTFail("nothing is drawn") }
                let lines = BreakerEye.lines(pixels, dark: dark)
                let own = lines.filter { $0.text.lowercased().contains(palette ? "find an agent" : "search the") }
                XCTAssertFalse(own.isEmpty, "the placeholder can not be read, \(palette ? "palette" : "search") \(size) \(scale) \(dark): \(lines.prefix(8).map(\.text))")
                XCTAssertEqual(BreakerEye.faint(try rig.picture(2), 2, own), [], "\(palette ? "palette" : "search") \(size) \(scale) \(dark ? "dark" : "light")")
            }
        } }
    }

    /// A wide page is read in tiles and no line of it is lost at an edge.
    func testAWidePageIsReadWhole() throws {
        let rig = try rig()
        defer { rig.close() }
        for width in [1700, 2000, 2293, 2560, 3440] as [CGFloat] {
            rig.model.show(.memories)
            rig.open(CGSize(width: width, height: 1339), scale: 1.6, dark: true)
            let all = BreakerEye.lines(try XCTUnwrap(BreakerEye.ink(rig.view!, dark: true)), dark: true).map(\.text)
            for want in ["Find a memory", "Memories", "The fork is at", "Nothing is named lost-link", "reference"] {
                XCTAssertTrue(all.contains { BreakerReader.share(of: want, in: $0) > 0.8 }, "\(Int(width)): '\(want)' is not read, \(all.prefix(20))")
            }
        }
    }

    /// What the oracle is there for, planted: two texts on one place, a title that is
    /// not there, an ellipsis. It finds each, and nothing where nothing was planted.
    func testTheOracleFindsWhatIsPlanted() throws {
        let rig = try rig()
        defer { rig.close() }
        var report = "", least = 1.0
        let known = reference(rig, .usage) + " Usage Plainly written words Other things beneath Something that was cut"
        for (size, scale) in [(CGSize(width: 900, height: 640), 1), (CGSize(width: 2560, height: 1440), 1), (CGSize(width: 440, height: 700), 1.3), (CGSize(width: 2293, height: 1339), 1.6), (CGSize(width: 1400, height: 800), 0.8)] as [(CGSize, CGFloat)] { for dark in [true, false] {
            // A page with room, so what is planted is over nothing else.
            rig.model.show(.usage)
            rig.open(size, scale: scale, dark: dark)
            let name = "\(Int(size.width))x\(Int(size.height)) \(dark ? "dark" : "light")"
            func label(_ text: String, _ x: CGFloat, _ y: CGFloat) -> NSTextField {
                let field = NSTextField(labelWithString: text)
                field.font = .systemFont(ofSize: 15 * scale, weight: .semibold)
                field.textColor = dark ? .white : .black
                field.sizeToFit()
                field.frame.origin = CGPoint(x: x, y: rig.view!.isFlipped ? y : rig.view!.bounds.height - y - field.frame.height)
                rig.view!.addSubview(field)
                return field
            }
            func kinds(_ title: String? = "Usage") throws -> Set<String> { Set(try faults(rig, dark: dark, title: title, known: known).map(\.kind)) }
            if try !kinds().isDisjoint(with: ["text over text", "an ellipsis", "the page does not say its name"]) { report += "\(name): finds something in a clean page\n" }
            if try !kinds("Zebra crossing").contains("the page does not say its name") { report += "\(name): a missing title is not found\n" }
            for line in BreakerEye.lines(BreakerEye.ink(rig.view!, dark: dark)!, dark: dark) where line.text.filter(\.isLetter).count >= 8 { least = min(least, BreakerReader.share(of: line.text, in: known)) }
            let mid = rig.layout.panel.midY + 60
            for (right, down) in [(6, 0), (6, 3), (6, 5), (6, 8), (90, 0), (90, 5)] as [(CGFloat, CGFloat)] {
                let one = label("Plainly written words", rig.layout.panel.minX + 40, mid), two = label("Other things beneath", rig.layout.panel.minX + 40 + right * scale, mid + down * scale)
                if try !kinds().contains("text over text") { report += "\(name): two texts \(Int(right)) and \(Int(down)) apart are not found, read as \(BreakerEye.lines(BreakerEye.ink(rig.view!, dark: dark)!, dark: dark).filter { $0.box.midY > mid - 5 && $0.box.midY < mid + 40 }.map(\.text))\n" }
                one.removeFromSuperview(); two.removeFromSuperview()
            }
            let three = label("Something that was cut…", rig.layout.panel.minX + 40, mid)
            if try !kinds().contains("an ellipsis") { report += "\(name): an ellipsis is not found\n" }
            three.removeFromSuperview()
            for (edge, x, y) in [("left", -3, 200), ("right", size.width - 20, 200), ("top", 300, -8), ("foot", 300, size.height - 10)] as [(String, CGFloat, CGFloat)] {
                let field = label("Words", x, y)
                if try !kinds().contains("drawn at the \(edge) edge of the window") { report += "\(name): the \(edge) edge is not judged\n" }
                field.removeFromSuperview()
            }
            let parts = rig.view!.subviews.filter { !$0.isHidden }
            parts.forEach { $0.isHidden = true }
            let found = try kinds()
            if !found.contains("nothing can be read"), !found.contains("nothing is drawn") { report += "\(name): an empty window is not found, \(found)\n" }
            parts.forEach { $0.isHidden = false }
        } }
        print("plant: the least likeness of a clean line is \(least)")
        XCTAssertEqual(report, "")
    }

    /// The measure itself, on lines whose contrast is known.
    func testTheEyeMeasuresWhatIsKnown() throws {
        for (dark, inks) in [(true, [0.30, 0.38, 0.45, 0.60, 1.0]), (false, [0.62, 0.5, 0.45, 0.3, 0.0])] as [(Bool, [CGFloat])] {
            for ink in inks { for size in [13, 15, 24] as [CGFloat] {
                let ground: CGFloat = dark ? 0.1 : 0.95
                let picture = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: 600, pixelsHigh: 100, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: picture)
                NSColor(srgbRed: ground, green: ground, blue: ground, alpha: 1).setFill()
                NSRect(x: 0, y: 0, width: 600, height: 100).fill()
                let text = NSAttributedString(string: "Find a memory", attributes: [.font: NSFont.systemFont(ofSize: size * 2), .foregroundColor: NSColor(srgbRed: ink, green: ink, blue: ink, alpha: 1)])
                text.draw(at: NSPoint(x: 10, y: 20))
                NSGraphicsContext.restoreGraphicsState()
                func l(_ v: CGFloat) -> Double { Pixels.luminance((Double(v), Double(v), Double(v), 1)) }
                let known = (max(l(ink), l(ground)) + 0.05) / (min(l(ink), l(ground)) + 0.05)
                let box = CGRect(x: 5, y: (100 - 20 - text.size().height) / 2, width: text.size().width / 2, height: text.size().height / 2)
                let seen = try XCTUnwrap(BreakerEye.ratio(picture, 2, box))
                XCTAssertEqual(seen, known, accuracy: known * 0.08, "ink \(ink) on \(ground) at \(size)")
            } }
        }
    }

    /// Every size a Settings window can have, at every text size.
    func testSettingsOnEveryCell() throws {
        let environment = ProcessInfo.processInfo.environment
        let shard = (environment["BREAKER_SHARD"] ?? "0/1").split(separator: "/").compactMap { Int($0) }
        let all = environment["BREAKER_MATRIX"] == "all"
        let rig = try rig()
        defer { rig.close() }
        var counts: [String: Int] = [:], first: [String: String] = [:], count = 0, failing = 0, every = ""
        let known = Dictionary(uniqueKeysWithValues: SettingsPage.allCases.map { ($0, reference(rig, $0)) })
        for (index, (cell, name)) in BreakerMatrix.cells(least: LayoutProposal.least).enumerated() where index % shard[1] == shard[0] && (all || index % 40 == 7) {
            for scale in BreakerMatrix.scales {
                let page = SettingsPage.allCases[(index + Int(scale * 10)) % SettingsPage.allCases.count]
                try autoreleasepool {
                    let least = LayoutProposal.least(scale), size = CGSize(width: max(CGFloat(cell.width), least.width), height: max(CGFloat(cell.height), least.height))
                    rig.model.show(page)
                    rig.open(size, scale: scale, dark: index % 2 == 0)
                    let found = try faults(rig, dark: index % 2 == 0, title: page.title, known: known[page])
                    count += 1
                    if !found.isEmpty { failing += 1 }
                    for fault in found {
                        counts[fault.kind, default: 0] += 1
                        // Every one by name, not only the first of its kind.
                        every += "cell\t\(fault.kind)\t\(Int(size.width))x\(Int(size.height))\t\(scale)\t\(page)\t\(index % 2 == 0 ? "dark" : "light")\t\(fault.detail)\n"
                        if first[fault.kind] == nil { first[fault.kind] = "\(name) \(size) text \(scale) \(page): \(fault.detail)" }
                    }
                }
            }
        }
        let report = "cells \(count), with a fault \(failing)\n" + counts.sorted { $0.value > $1.value }.map { "\($0.value)\t\($0.key)\t\(first[$0.key]!)" }.joined(separator: "\n") + "\n" + every
        print(report)
        if let out = environment["BREAKER_OUT"] {
            try report.write(toFile: "\(out)/settings\((environment["BREAKER_SHARD"] ?? "").replacingOccurrences(of: "/", with: "of")).txt", atomically: true, encoding: .utf8)
        }
        XCTAssertTrue(counts.isEmpty, report)
    }
}
