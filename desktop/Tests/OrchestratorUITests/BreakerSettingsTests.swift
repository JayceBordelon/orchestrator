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

    static func lines(_ pixels: Pixels, dark: Bool) -> [Line] {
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
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]
        request.minimumTextHeight = 0.004
        try? VNImageRequestHandler(cgImage: flat).perform([request])
        let w = CGFloat(image.width) / pixels.scale, h = CGFloat(image.height) / pixels.scale
        return (request.results ?? []).compactMap { result in
            guard let text = result.topCandidates(1).first?.string else { return nil }
            let b = result.boundingBox
            return Line(text: text, box: CGRect(x: b.minX * w, y: (1 - b.maxY) * h, width: b.width * w, height: b.height * h))
        }.sorted { ($0.box.minY, $0.box.minX) < ($1.box.minY, $1.box.minX) }
    }

    /// The contrast of each line that was read, its own strongest ink against
    /// what is drawn behind it. Text that fades or is off is as faint as it is.
    static func faint(_ pixels: Pixels, _ lines: [Line], over world: NSBitmapImageRep, least: Double = 4.5) -> [Violation] {
        var out: [Violation] = []
        for line in lines where line.text.filter({ $0.isLetter }).count > 2 {
            let x0 = max(0, Int(line.box.minX * pixels.scale)), x1 = min(pixels.width, Int(line.box.maxX * pixels.scale))
            let y0 = max(0, Int(line.box.minY * pixels.scale)), y1 = min(pixels.height, Int(line.box.maxY * pixels.scale))
            guard x0 < x1, y0 < y1 else { continue }
            var most = 0.0
            for y in y0..<y1 { for x in x0..<x1 { most = max(most, pixels.at(x, y).a) } }
            guard most > 0.1 else { continue }
            var ratios: [Double] = []
            for y in y0..<y1 { for x in x0..<x1 {
                let c = pixels.at(x, y)
                guard c.a >= most * 0.97,
                    let g = world.colorAt(
                        x: min(world.pixelsWide - 1, Int(CGFloat(x) / pixels.scale)), y: min(world.pixelsHigh - 1, Int(CGFloat(y) / pixels.scale)))?
                        .usingColorSpace(.sRGB)
                else { continue }
                let ground = (r: Double(g.redComponent), g: Double(g.greenComponent), b: Double(g.blueComponent), a: 1.0)
                let over = (r: c.r + ground.r * (1 - c.a), g: c.g + ground.g * (1 - c.a), b: c.b + ground.b * (1 - c.a), a: 1.0)
                let (a, b) = (Pixels.luminance(over), Pixels.luminance(ground))
                ratios.append((max(a, b) + 0.05) / (min(a, b) + 0.05))
            } }
            guard ratios.count > 20 else { continue }
            let middle = ratios.sorted()[ratios.count / 2]
            if middle < least { out.append(Violation(kind: "contrast under \(least)", detail: String(format: "%.2f '%@'", middle, line.text))) }
        }
        return out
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

    private func world(_ rig: SettingsRig, dark: Bool) throws -> NSBitmapImageRep {
        let size = rig.view!.bounds.size
        let part = PanePart(frame: rig.layout.panel, look: Theme.Glass.pane(dark: dark, solid: false))
        return NSBitmapImageRep(cgImage: try XCTUnwrap(BreakerRig.renderer?.image([part], .init(size: size, scale: 1, dark: dark, flat: false, drift: 0))))
    }

    /// What must be so on every page, from what is drawn.
    private func faults(_ rig: SettingsRig, dark: Bool, title: String?) throws -> [Violation] {
        var out: [Violation] = []
        let view = rig.view!, size = view.bounds.size
        guard let pixels = BreakerEye.ink(view, dark: dark) else { return [Violation(kind: "nothing is drawn", detail: "")] }
        for (edge, rect) in [
            ("left", CGRect(x: 0, y: 0, width: 4, height: size.height)), ("right", CGRect(x: size.width - 4, y: 0, width: 4, height: size.height)),
            ("top", CGRect(x: 0, y: 0, width: size.width, height: 3)), ("foot", CGRect(x: 0, y: size.height - 3, width: size.width, height: 3)),
        ] where pixels.hasInk(rect) { out.append(Violation(kind: "drawn at the \(edge) edge of the window", detail: "\(size)")) }
        let lines = BreakerEye.lines(pixels, dark: dark)
        if lines.isEmpty { out.append(Violation(kind: "nothing can be read", detail: "\(size)")) }
        if let title, !lines.contains(where: { BreakerReader.share(of: title, in: $0.text) > 0.85 }) {
            out.append(Violation(kind: "the page does not say its name", detail: "'\(title)' in \(lines.prefix(6).map(\.text))"))
        }
        if lines.contains(where: { $0.text.contains("…") || $0.text.hasSuffix("...") }) {
            out.append(Violation(kind: "an ellipsis", detail: "\(lines.filter { $0.text.contains("…") || $0.text.hasSuffix("...") }.map(\.text))"))
        }
        // Two lines of text on one place.
        for (index, line) in lines.enumerated() {
            for other in lines[(index + 1)...] {
                let shared = line.box.insetBy(dx: 2, dy: line.box.height * 0.25).intersection(other.box.insetBy(dx: 2, dy: other.box.height * 0.25))
                if !shared.isNull, shared.width > 6, shared.height > 3 {
                    out.append(Violation(kind: "text over text", detail: "'\(line.text)' '\(other.text)'"))
                }
            }
        }
        return out + BreakerEye.faint(pixels, lines, over: try world(rig, dark: dark))
    }

    private func each(_ rig: SettingsRig, _ what: String, pages: [SettingsPage] = SettingsPage.allCases, sizes: [(CGSize, CGFloat)] = sizes) throws -> String {
        var report: [String: String] = [:], counts: [String: Int] = [:]
        let out = ProcessInfo.processInfo.environment["BREAKER_OUT"]
        for page in pages { for (size, scale) in sizes { for dark in [true, false] {
            try autoreleasepool {
                rig.model.show(page)
                rig.open(size, scale: scale, dark: dark)
                for fault in try faults(rig, dark: dark, title: page.title) {
                    counts[fault.kind, default: 0] += 1
                    if report[fault.kind] == nil { report[fault.kind] = "\(what) \(page) \(Int(size.width))x\(Int(size.height)) text \(scale) \(dark ? "dark" : "light"): \(fault.detail)" }
                }
                if let out {
                    try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
                    try MockupGateTests.write(try rig.picture(), "\(out)/\(what)-\(page)-\(Int(size.width))-\(Int(scale * 100))-\(dark ? "dark" : "light").png")
                }
            }
        } } }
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
                // The palette is solid and covers what is under it, so only its own lines are looked at.
                let own = palette ? lines.filter { $0.text.lowercased().contains("find an agent") } : lines.filter { $0.text.lowercased().contains("search the") }
                XCTAssertFalse(own.isEmpty, "the placeholder can not be read, \(palette ? "palette" : "search") \(size) \(scale) \(dark): \(lines.prefix(8).map(\.text))")
                let ground = palette ? solid(dark, size) : NSBitmapImageRep(cgImage: try XCTUnwrap(rig.worldImage(1)))
                XCTAssertEqual(BreakerEye.faint(pixels, own, over: ground), [], "\(palette ? "palette" : "search") \(size) \(scale) \(dark ? "dark" : "light")")
            }
        } }
    }

    private func solid(_ dark: Bool, _ size: CGSize) -> NSBitmapImageRep {
        let context = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance { context.setFillColor(Theme.windowNS.cgColor) }
        context.fill(CGRect(origin: .zero, size: size))
        return NSBitmapImageRep(cgImage: context.makeImage()!)
    }

    /// Every size a Settings window can have, at every text size.
    func testSettingsOnEveryCell() throws {
        let environment = ProcessInfo.processInfo.environment
        let shard = (environment["BREAKER_SHARD"] ?? "0/1").split(separator: "/").compactMap { Int($0) }
        let all = environment["BREAKER_MATRIX"] == "all"
        let rig = try rig()
        defer { rig.close() }
        var counts: [String: Int] = [:], first: [String: String] = [:], count = 0, failing = 0
        for (index, (cell, name)) in BreakerMatrix.cells(least: LayoutProposal.least).enumerated() where index % shard[1] == shard[0] && (all || index % 40 == 7) {
            for scale in BreakerMatrix.scales {
                let page = SettingsPage.allCases[(index + Int(scale * 10)) % SettingsPage.allCases.count]
                try autoreleasepool {
                    let least = LayoutProposal.least(scale), size = CGSize(width: max(CGFloat(cell.width), least.width), height: max(CGFloat(cell.height), least.height))
                    rig.model.show(page)
                    rig.open(size, scale: scale, dark: index % 2 == 0)
                    let found = try faults(rig, dark: index % 2 == 0, title: page.title)
                    count += 1
                    if !found.isEmpty { failing += 1 }
                    for fault in found {
                        counts[fault.kind, default: 0] += 1
                        if first[fault.kind] == nil { first[fault.kind] = "\(name) \(size) text \(scale) \(page): \(fault.detail)" }
                    }
                }
            }
        }
        let report = "cells \(count), with a fault \(failing)\n" + counts.sorted { $0.value > $1.value }.map { "\($0.value)\t\($0.key)\t\(first[$0.key]!)" }.joined(separator: "\n") + "\n"
        print(report)
        if let out = environment["BREAKER_OUT"] {
            try report.write(toFile: "\(out)/settings\((environment["BREAKER_SHARD"] ?? "").replacingOccurrences(of: "/", with: "of")).txt", atomically: true, encoding: .utf8)
        }
        XCTAssertTrue(counts.isEmpty, report)
    }
}
