import AppKit
import SwiftUI
import XCTest

@testable import BuildCore
@testable import BuildUI

/// Lays out every view in a matrix of sizes, text sizes and hostile content.
/// Fails on anything off its panel, overlapping, or shortened with no tooltip.
@MainActor
final class LayoutTests: XCTestCase {
    static let widths: [CGFloat] = [900, 1100, 1440, 1728, 2560]
    static let heights: [CGFloat] = [600, 900, 1440]
    static let scales: [CGFloat] = [0.85, 1, 1.3, 1.6]

    /// Names, sentences and places from nothing to 400 characters.
    static let samples: [(name: String, text: String, place: String)] = [
        ("a", "x", "r"),
        ("", "", ""),
        ("tests", "Run the full suite against the new renderer.", "vcer"),
        (String(repeating: "n", count: 32), String(repeating: "word ", count: 80),
            String(repeating: "deep/", count: 60)),
        (String(repeating: "W", count: 400), String(repeating: "W", count: 400),
            String(repeating: "W", count: 400)),
        ("日本語の名前", String(repeating: "長い文章です。", count: 50), "リポジトリ"),
        ("👩‍👩‍👧‍👦🚀", String(repeating: "👩‍👩‍👧‍👦 ", count: 60), "🏴‍☠️"),
        ("مراجع", String(repeating: "نص طويل جدا ", count: 30), "مستودع"),
        ("e\u{301}\u{302}\u{303}", "Zalgo e\u{301}\u{302}\u{303}\u{304}\u{306} text", "x"),
    ]

    static func rows(_ sample: (name: String, text: String, place: String)) -> [AgentRow] {
        RowState.allCases.enumerated().flatMap { index, state in
            [0, 1].map { copy in
                AgentRow(
                    id: "w1:p\(index * 2 + copy + 2)", number: index * 2 + copy + 1, name: sample.name,
                    task: sample.text, prompt: sample.text, state: state, activity: sample.text,
                    since: PictureTests.now.addingTimeInterval(-86_400 * 400), repo: sample.place,
                    branch: sample.place,
                    question: state == .needsYou
                        ? Question(text: [sample.text, sample.text], options: [sample.text, sample.name, "No"])
                        : nil)
            }
        }
    }

    func model(_ sample: (name: String, text: String, place: String)) -> AppModel {
        let location = RuntimeLocation(directory: URL(fileURLWithPath: "/nonexistent"))
        let pool = TerminalPool(location: location, metal: false)
        pool.fixtures = [:]
        let store = SessionStore(location: location, launcher: ServerLauncher(binary: nil))
        let model = AppModel(
            store: store, pool: pool, defaults: UserDefaults(suiteName: "layout-\(UUID().uuidString)")!)
        store.show(
            phase: .live, rows: Self.rows(sample), journal: Self.journal(sample),
            master: PictureTests.master, masterState: .working)
        return model
    }

    static func journal(_ sample: (name: String, text: String, place: String)) -> [JournalEntry] {
        [JournalEntry.Kind.spawned, .prompted, .asked, .finished, .closed].enumerated().map {
            JournalEntry(
                seq: UInt64($0 + 1), atMs: UInt64($0), kind: $1, paneID: "w1:p4", name: sample.name,
                text: sample.text)
        }
    }

    final class Box { var frames: [ProbeFrame] = [] }

    func frames(_ model: AppModel, width: CGFloat, height: CGFloat, scale: CGFloat) -> [ProbeFrame] {
        // Without a pool of its own every layout stays until the test ends.
        autoreleasepool { layOut(model, width: width, height: height, scale: scale) }
    }

    private func layOut(_ model: AppModel, width: CGFloat, height: CGFloat, scale: CGFloat) -> [ProbeFrame] {
        let box = Box()
        let view = NSHostingView(
            rootView: MainView(model: model, now: PictureTests.now, scale: scale)
                .onPreferenceChange(ProbeKey.self) { frames in
                    MainActor.assumeIsolated { box.frames = frames }
                })
        view.frame = NSRect(x: 0, y: 0, width: width, height: height)
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        view.layoutSubtreeIfNeeded()
        return box.frames
    }

    func check(
        _ frames: [ProbeFrame], width: CGFloat, height: CGFloat, _ context: String, line: UInt = #line
    ) {
        XCTAssertFalse(frames.isEmpty, "no probes in \(context)", line: line)
        let panels = frames.filter { $0.name == "panel" }
        for panel in panels {
            XCTAssertGreaterThanOrEqual(panel.frame.minX, 0, context, line: line)
            XCTAssertLessThanOrEqual(panel.frame.maxX, width + 0.5, context, line: line)
            XCTAssertLessThanOrEqual(panel.frame.maxY, height + 0.5, context, line: line)
            XCTAssertGreaterThan(panel.frame.width, 200, "\(context) panel \(panel.group)", line: line)
            XCTAssertGreaterThan(panel.frame.height, 100, "\(context) panel \(panel.group)", line: line)
        }
        for (index, one) in panels.enumerated() {
            for other in panels.dropFirst(index + 1) {
                XCTAssertFalse(
                    one.frame.insetBy(dx: 1, dy: 1).intersects(other.frame.insetBy(dx: 1, dy: 1)),
                    "panels \(one.group) and \(other.group) overlap in \(context)", line: line)
            }
        }
        for item in frames where item.name != "panel" {
            // Sideways nothing may leave its panel. Down it may, in a scroll view.
            let inside = panels.contains {
                item.frame.minX >= $0.frame.minX - 0.5 && item.frame.maxX <= $0.frame.maxX + 0.5
            }
            let inChrome = item.frame.maxY <= MainView.chrome + 1
            XCTAssertTrue(
                inside || inChrome, "\(item.name) at \(item.frame) is off its panel in \(context)",
                line: line)
            XCTAssertGreaterThan(item.frame.width, 0, "\(item.name) has no room in \(context)", line: line)
        }
        // Rows of one column never overlap.
        let rows = frames.filter { $0.name == "row" }.sorted { $0.frame.minY < $1.frame.minY }
        for (upper, lower) in zip(rows, rows.dropFirst()) {
            XCTAssertLessThanOrEqual(
                upper.frame.maxY, lower.frame.minY + 0.5, "rows overlap in \(context)", line: line)
        }
        // A state word or a time is never covered by text beside it.
        let texts = frames.filter { $0.name == "text" }
        for fixed in frames where fixed.name == "state" || fixed.name == "time" {
            for text in texts {
                XCTAssertFalse(
                    fixed.frame.insetBy(dx: 1, dy: 1).intersects(text.frame.insetBy(dx: 1, dy: 1)),
                    "\(fixed.name) at \(fixed.frame) under a text at \(text.frame) in \(context)", line: line)
            }
        }
    }

    override func setUp() { Probes.on = true }
    override func tearDown() { Probes.on = false }

    func testEveryViewFits() {
        for (index, sample) in Self.samples.enumerated() {
            for width in Self.widths {
                for scale in Self.scales {
                    // Height only moves what scrolls, so one per width is enough
                    // for most, and all of them for the plain sample.
                    for height in index == 1 ? Self.heights : [Self.heights[0]] {
                        let model = model(sample)
                        model.doneExpanded = true
                        let context = "sample \(index), \(Int(width)) by \(Int(height)), text \(scale)"
                        check(
                            frames(model, width: width, height: height, scale: scale), width: width,
                            height: height, "overview, " + context)
                        model.show(open: ["w1:p6"])
                        check(
                            frames(model, width: width, height: height, scale: scale), width: width,
                            height: height, "detail, " + context)
                        model.showsHistory = true
                        check(
                            frames(model, width: width, height: height, scale: scale), width: width,
                            height: height, "history, " + context)
                    }
                }
            }
        }
    }

    func testPalettePhasesAndBanner() {
        for width in Self.widths {
            for scale in Self.scales {
                for phase: Phase in [
                    .starting, .offline(String(repeating: "why ", count: 60)), .versionMismatch(server: 23),
                    .reconnecting(since: PictureTests.now),
                ] {
                    let model = model(Self.samples[3])
                    model.store.show(
                        phase: phase, rows: [], journal: [], master: PictureTests.master,
                        masterState: .unknown, problem: String(repeating: "problem ", count: 40))
                    check(
                        frames(model, width: width, height: 600, scale: scale), width: width, height: 600,
                        "\(phase) \(width) \(scale)")
                }
            }
        }
    }

    /// A window that is gone leaves nothing behind.
    func testAClosedViewTreeIsReleased() {
        weak var kept: NSView?
        weak var keptModel: AppModel?
        autoreleasepool {
            let model = model(Self.samples[1])
            let view = NSHostingView(rootView: MainView(model: model, now: PictureTests.now))
            view.frame = NSRect(x: 0, y: 0, width: 1200, height: 800)
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            model.pool.closeAll()
            kept = view
            keptModel = model
        }
        // Held heights wait a few seconds before they shrink.
        let end = Date().addingTimeInterval(8)
        while (kept != nil || keptModel != nil), Date() < end {
            autoreleasepool { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        }
        XCTAssertNil(kept)
        XCTAssertNil(keptModel)
    }

    /// No view of ours may cut text. A growing input is the one use of a
    /// line count, and it scrolls.
    func testNothingCutsText() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/BuildUI")
        for file in try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil)
        where file.pathExtension == "swift" {
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
                guard !line.contains(".lineLimit(1...6)") else { continue }
                for cut in [".lineLimit(", ".truncationMode(", ".minimumScaleFactor(", "lineBreakMode"] {
                    XCTAssertFalse(line.contains(cut), "\(file.lastPathComponent): \(line)")
                }
            }
        }
    }

    /// Text gets the height it needs at the width it has.
    func testWrappedTextHasItsFullHeight() {
        for sample in Self.samples where !sample.text.isEmpty {
            for width in [120, 240, 400] as [CGFloat] {
                let view = NSHostingView(rootView: Fit(sample.text).frame(width: width))
                let drawn = view.fittingSize
                let storage = NSTextStorage(
                    string: Fit.breakable(sample.text),
                    attributes: [.font: NSFont.systemFont(ofSize: 12.5)])
                let manager = NSLayoutManager()
                let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
                container.lineFragmentPadding = 0
                manager.addTextContainer(container)
                storage.addLayoutManager(manager)
                manager.ensureLayout(for: container)
                let needed = manager.usedRect(for: container).height
                XCTAssertGreaterThan(drawn.height, needed * 0.85, "\(sample.name.prefix(8)) at \(width)")
            }
        }
    }

    // MARK: Contrast

    private func luminance(_ c: (Double, Double, Double)) -> Double {
        func part(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * part(c.0) + 0.7152 * part(c.1) + 0.0722 * part(c.2)
    }

    private func rgb(_ color: NSColor, _ appearance: NSAppearance) -> (Double, Double, Double) {
        var found = (0.0, 0.0, 0.0)
        appearance.performAsCurrentDrawingAppearance {
            let c = color.usingColorSpace(.sRGB)!
            found = (Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent))
        }
        return found
    }

    /// The worst a wallpaper can do: white under the dark look, black under
    /// the light one, through the material as measured, the dim and the tint.
    func testTextKeepsItsContrastOverAnyWallpaper() {
        for (name, dark) in [(NSAppearance.Name.aqua, false), (.darkAqua, true)] {
            let appearance = NSAppearance(named: name)!
            // Each end of the living color over the dimmed backdrop, then the
            // lightest surface: a selected card under the pointer.
            let base = dark
                ? Theme.materialOverWhite * (1 - Theme.dimDark)
                : Theme.materialOverBlack * (1 - Theme.liftLight) + Theme.liftLight
            let tint = 0.035 + 0.025 + 0.015
            var grounds: [(Double, Double, Double)] = []
            for (hex, alpha) in dark ? Theme.livingDark : Theme.livingLight {
                func over(_ shift: UInt32) -> Double {
                    let mixed = base * (1 - alpha) + Double(hex >> shift & 255) / 255 * alpha
                    return dark ? mixed * (1 - tint) + tint : mixed
                }
                grounds.append((over(16), over(8), over(0)))
            }
            // The side that is closer to the text is the one to hold.
            let back = dark ? grounds.map(luminance).max()! : grounds.map(luminance).min()!
            let texts = [("text", Theme.textNS), ("muted", Theme.mutedNS)]
                + RowState.allCases.map { ($0.word, Theme.nsColor($0)) }
            for (label, color) in texts {
                let front = luminance(rgb(color, appearance))
                let ratio = (max(front, back) + 0.05) / (min(front, back) + 0.05)
                XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(label) in \(name.rawValue): \(ratio)")
            }
            let pane = dark ? back * (1 - Theme.terminalDim) : back
            let front = luminance(rgb(Theme.terminalTextNS, appearance))
            XCTAssertGreaterThanOrEqual((max(front, pane) + 0.05) / (min(front, pane) + 0.05), 4.5)
        }
    }
}
