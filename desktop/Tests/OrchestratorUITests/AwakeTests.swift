import AppKit
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

@MainActor
final class AwakeTests: XCTestCase {
    /// As the build that ships has it: no closed lid, with the choice kept from before.
    static var shipped: Awake {
        var awake = full
        awake.lidAvailable = false
        return awake
    }

    /// A build that can and one that can not hold a closed lid: the switches and the
    /// lines that say what is held agree with it.
    func testTheLidIsOnlyWhereTheBuildCanHoldIt() {
        let can = AwakeTests.full, cannot = AwakeTests.shipped
        XCTAssertTrue(AwakeChoice.switches(can).contains { $0.title == "Lid closed too" })
        XCTAssertTrue(AwakeChoice.status(can).contains { $0.hasPrefix("Closed lid is") })
        XCTAssertFalse(AwakeChoice.switches(cannot).contains { $0.title.hasPrefix("Lid closed") })
        XCTAssertFalse(AwakeChoice.status(cannot).contains { $0.hasPrefix("Closed lid is") })
        XCTAssertTrue(AwakeChoice.status(cannot).contains(AwakeChoice.noLid))
        var never = AwakeTests.shipped
        never.lid = false
        XCTAssertFalse(AwakeChoice.status(never).contains(AwakeChoice.noLid), "said only where it was chosen")
    }

    /// Everything there is to show.
    static var full: Awake {
        var awake = Awake(mode: .until)
        awake.untilMs = UInt64(Date().timeIntervalSince1970 * 1000) + 3_600_000
        awake.display = true
        awake.lid = true
        awake.lidAvailable = true
        awake.awakeNow = true
        awake.lidWhy = "on_battery"
        awake.holders = ["builder", "tester (waits)"]
        return awake
    }

    private func decode(_ fields: String) throws -> Awake {
        try JSONDecoder().decode(Awake.self, from: Data("{\(fields)}".utf8))
    }

    private let rest = "\"display\":false,\"lid\":false,\"lid_on_battery\":false,\"awake_now\":true"

    func testWhatTheRuntimeSaysIsRead() throws {
        let awake = try decode("\"mode\":\"while_working\",\(rest)")
        XCTAssertEqual(awake.mode, .whileWorking)
        XCTAssertTrue(awake.awakeNow)
        XCTAssertFalse(awake.lidAvailable, "an older runtime does not say it")
    }

    func testHostileValuesAreShownAsNothing() throws {
        XCTAssertNil(try decode("\"mode\":\"\u{202e}always\",\(rest)").mode)
        for mode in ["\"hibernate\"", "\"\"", "\"ALWAYS\""] {
            let awake = try decode("\"mode\":\(mode),\(rest)")
            XCTAssertNil(awake.mode)
            XCTAssertFalse(AwakeChoice.modes(awake).contains(where: \.isOn))
        }
        for text in ["", "\"mode\":1,\(rest)", "\"mode\":\"off\"", "\"mode\":\"until\",\"until_ms\":-1,\(rest)"] {
            XCTAssertThrowsError(try decode(text), text)
        }
        let far = try decode("\"mode\":\"until\",\"until_ms\":18446744073709551615,\(rest)")
        XCTAssertNil(far.end)
        XCTAssertEqual(AwakeChoice.modes(far).count, 3)
    }

    func testOneChoiceIsOnAndEachChangesOneThing() {
        for mode in Awake.Mode.allCases {
            var awake = Awake(mode: mode)
            awake.untilMs = mode == .until ? Self.full.untilMs : nil
            XCTAssertEqual(AwakeChoice.modes(awake).filter(\.isOn).count, 1, "\(mode)")
            for choice in AwakeChoice.all(awake) {
                let params = choice.change.params(now: Date())
                if case .hours = choice.change { XCTAssertEqual(params.count, 2) } else { XCTAssertEqual(params.count, 1) }
            }
        }
    }

    /// Nothing is offered that the runtime can not do.
    func testTheLidIsOfferedOnlyWhereItWorks() {
        var awake = Awake(mode: .always)
        XCTAssertEqual(AwakeChoice.switches(awake).map(\.title), ["Display too"])
        awake.lidAvailable = true
        XCTAssertEqual(AwakeChoice.switches(awake).map(\.title), ["Display too", "Lid closed too"])
        awake.lid = true
        XCTAssertEqual(AwakeChoice.switches(awake).map(\.title), ["Display too", "Lid closed too", "Lid closed on battery too"])
    }

    func testTheMenu() {
        let item = AwakeChoice.menuItem(Self.full, target: nil, action: #selector(NSObject.description))
        XCTAssertEqual(item.title, "Awake")
        let titles = item.submenu!.items.map { $0.isSeparatorItem ? "-" : $0.title }
        XCTAssertEqual(
            titles.filter { !$0.hasPrefix("Until ") },
            ["As chosen", "Closed lid is not held: on battery", "-", "While agents work", "Always", "Off", "-", "For 1 hour", "For 2 hours", "For 8 hours", "-",
             "Display too", "Lid closed too", "Lid closed on battery too"])
        XCTAssertEqual(titles.filter { $0.hasPrefix("Until ") }.count, 1)
        var asleep = Self.full
        asleep.awakeNow = false
        XCTAssertEqual(AwakeChoice.menuItem(asleep, target: nil, action: #selector(NSObject.description)).title, "May sleep")
    }

    /// Finding 73. What is held, and why not what is chosen.
    func testWhatIsHeldIsSaid() throws {
        var awake = Awake(mode: .whileWorking)
        awake.awakeWhy = "no_work"
        XCTAssertEqual(AwakeChoice.status(awake), ["May sleep: nobody works"])
        awake.awakeWhy = "low_battery"
        XCTAssertEqual(AwakeChoice.status(awake), ["May sleep: battery is low"])
        awake = Awake(mode: .whileWorking)
        awake.awakeNow = true
        awake.holders = ["a", "b (waits)", "c", "d"]
        XCTAssertEqual(AwakeChoice.status(awake), ["Awake: a, b (waits), c and 1 more"])
        awake.holders = ["x\u{202e}\u{7}y" + String(repeating: "z", count: 500)]
        XCTAssertEqual(AwakeChoice.status(awake), ["Awake: xy" + String(repeating: "z", count: 30)])
        awake = Self.full
        for (why, words) in [("hot", ": the Mac is hot"), ("not_yet", ": not yet"), ("\u{202e}", "")] {
            awake.lidWhy = why
            XCTAssertEqual(AwakeChoice.status(awake).last, "Closed lid is not held" + words)
        }
        awake.lidNow = true
        XCTAssertEqual(AwakeChoice.status(awake).last, "Closed lid is held")
        awake.lidNotReleased = true
        XCTAssertEqual(AwakeChoice.status(awake).first, "Closed lid NOT released")
        XCTAssertEqual(AwakeChoice.menuItem(awake, target: nil, action: #selector(NSObject.description)).title, "Closed lid NOT released")
        let read = try decode("\"mode\":\"always\",\(rest),\"lid_now\":true,\"lid_not_released\":true,\"lid_why\":\"hot\",\"awake_why\":\"x\",\"holders\":[\"a\"]")
        XCTAssertTrue(read.lidNow && read.lidNotReleased && read.lidWhy == "hot" && read.holders == ["a"])
    }

    /// Finding 100. Said once, and to be read in both looks.
    func testTheMenuSaysEachThingOnceAndReadably() throws {
        var all = [Self.full, Awake(mode: .off), Awake(mode: .whileWorking)]
        all[2].awakeNow = true
        all[2].holders = ["builder"]
        var bad = Self.full
        bad.lidNotReleased = true
        all.append(bad)
        bad.awakeNow = false
        bad.awakeWhy = "low_battery"
        all.append(bad)
        for awake in all {
            let item = AwakeChoice.menuItem(awake, target: nil, action: #selector(NSObject.description))
            let words = ([item.title] + AwakeChoice.details(awake)).joined(separator: "\n")
            for once in ["NOT released", "Awake", "May sleep"] {
                XCTAssertLessThanOrEqual(words.components(separatedBy: once).count, 2, words)
            }
        }
        XCTAssertEqual(AwakeChoice.details(all[1]), [])
        XCTAssertEqual(AwakeChoice.details(all[2]), ["builder"])
        XCTAssertEqual(AwakeChoice.details(all[3]), ["Awake, as chosen"])
        XCTAssertEqual(AwakeChoice.details(all[4]), ["May sleep: battery is low"])
        for look in [NSAppearance.Name.darkAqua, .aqua] {
            try XCTUnwrap(NSAppearance(named: look)).performAsCurrentDrawingAppearance {
                let field = AwakeChoice.label("x").subviews.first as? NSTextField
                let ground = NSColor.windowBackgroundColor
                XCTAssertGreaterThanOrEqual(Self.contrast(field?.textColor ?? ground, on: ground), 4.5, "\(look)")
            }
        }
    }

    private static func contrast(_ text: NSColor, on ground: NSColor) -> Double {
        func parts(_ color: NSColor) -> [Double] {
            let c = color.usingColorSpace(.sRGB)!
            return [c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent].map(Double.init)
        }
        let under = parts(ground), over = parts(text)
        let mixed = (0..<3).map { over[$0] * over[3] + under[$0] * (1 - over[3]) }
        func light(_ c: [Double]) -> Double {
            let l = c.prefix(3).map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * l[0] + 0.7152 * l[1] + 0.0722 * l[2]
        }
        let (a, b) = (light(mixed), light(under))
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// Finding 81. Answers come in another order than they were asked for.
    func testAnOlderAnswerDoesNotReplaceANewerOne() throws {
        let app = try SettingsRig().app
        let first = app.nextAwakeAsk(), second = app.nextAwakeAsk()
        app.takeAwake(Awake(mode: .always), asked: second)
        app.takeAwake(Awake(mode: .off), asked: first)
        XCTAssertEqual(app.awake?.mode, .always)
        app.takeAwake(nil, asked: first)
        XCTAssertNotNil(app.awake)
        app.takeAwake(Awake(mode: .off), asked: app.nextAwakeAsk())
        XCTAssertEqual(app.awake?.mode, .off)
    }

    /// Not AppKit's own menu, which is drawn on a screen only. The real items, drawn here.
    func testMenuPicture() throws {
        var notReleased = Self.full
        notReleased.lidNotReleased = true
        for (name, awake) in [("chosen", Self.full), ("not-released", notReleased)] {
            for dark in [true, false] {
                let item = AwakeChoice.menuItem(awake, target: nil, action: #selector(NSObject.description))
                let view = MenuDrawing(item, dark: dark)
                let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: image)
                if let directory = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_UI_SHOTS"] {
                    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                    try Shots.write(image, "\(directory)/awake-menu-\(name)-\(dark ? "dark" : "light").png")
                }
            }
        }
    }
}

private final class MenuDrawing: NSView {
    private let lines: [NSMenuItem]
    private let dark: Bool
    private let row: CGFloat = 24

    init(_ item: NSMenuItem, dark: Bool) {
        lines = [NSMenuItem(title: item.title, action: #selector(NSObject.description), keyEquivalent: ""), .separator()] + (item.submenu?.items ?? [])
        self.dark = dark
        let font = NSFont.menuFont(ofSize: 0)
        let width = lines.map { ($0.title as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        super.init(frame: CGRect(x: 0, y: 0, width: ceil(width) + 56, height: CGFloat(lines.count) * row + 12))
        appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    override func draw(_ rect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        var y: CGFloat = 6
        for line in lines {
            if line.isSeparatorItem {
                NSColor.separatorColor.setFill()
                CGRect(x: 12, y: y + row / 2, width: bounds.width - 24, height: 1).fill()
            } else {
                let color = (line.view?.subviews.first as? NSTextField)?.textColor ?? (line.action == nil ? .disabledControlTextColor : .labelColor)
                let words: [NSAttributedString.Key: Any] = [.font: NSFont.menuFont(ofSize: 0), .foregroundColor: color]
                if line.state == .on { ("\u{2713}" as NSString).draw(at: CGPoint(x: 12, y: y + 3), withAttributes: words) }
                (line.title as NSString).draw(at: CGPoint(x: 32, y: y + 3), withAttributes: words)
            }
            y += row
        }
    }

    /// One switch (Dec 3): on is anything but off, on holds always and the closed lid on
    /// the charger only, off lets everything go. A build without the lid never asks for it.
    func testKeepAliveIsOneSwitch() {
        func sent(_ awake: Awake) -> [String: String] {
            AwakeChoice.keepAlive(awake).change.params(now: Date()).mapValues { "\($0)" }
        }
        var off = Awake(mode: .off)
        off.lidAvailable = true
        XCTAssertFalse(AwakeChoice.keepAlive(off).isOn)
        XCTAssertEqual(sent(off), ["mode": "always", "display": "false", "lid": "true", "lid_on_battery": "false"])
        var on = Awake(mode: .always)
        on.lidAvailable = true
        XCTAssertTrue(AwakeChoice.keepAlive(on).isOn)
        XCTAssertEqual(sent(on), ["mode": "off", "display": "false", "lid": "false", "lid_on_battery": "false"])
        XCTAssertTrue(AwakeChoice.keepAlive(Awake(mode: .whileWorking)).isOn, "held while agents work says on")
        var cannot = Awake(mode: .off)
        cannot.lidAvailable = false
        XCTAssertEqual(sent(cannot), ["mode": "always", "display": "false"])
        XCTAssertEqual(AwakeChoice.keepAlive(off).title, "Keep Alive")
    }
}
