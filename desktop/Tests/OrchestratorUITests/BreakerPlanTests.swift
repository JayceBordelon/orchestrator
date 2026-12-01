import AppKit
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Open rows of TESTPLAN.md that need no window, tested by one who did not
/// write the app.
@MainActor
final class BreakerPlanTests: XCTestCase {
    private func show(_ rig: BreakerRig, _ world: inout BreakerWorld, master: AgentState = .idle) {
        rig.model.store.show(phase: .live, rows: world.rows(), journal: world.journal, master: PictureTests.master, masterState: master)
    }

    /// Each change from one state to another, as it is seen, on one clock.
    func testEachOfTheTwentyChangesOfState() throws {
        func put(_ state: RowState, _ world: inout BreakerWorld) {
            world.apply(.comeBack(1))
            world.apply(.work(1, "Reading the config"))
            switch state {
            case .needsYou: world.apply(.ask(1, ["Run the whole suite now?"], ["Yes", "No"]))
            case .failed: world.apply(.fail(1))
            case .done: world.apply(.finish(1))
            case .idle: world.apply(.idle(1))
            case .ended: world.apply(.end(1))
            case .working: break
            }
        }
        for from in RowState.allCases { for to in RowState.allCases where to != from {
            try autoreleasepool {
                let rig = try BreakerRig(size: CGSize(width: 1180, height: 800), scale: 1, dark: true, moves: true, eases: true)
                defer { rig.close() }
                var world = BreakerWorld()
                for name in ["one", "two", "three"] { world.apply(.join(name, "Look into it.")) }
                world.apply(.say(1, "I looked at it."))
                put(from, &world)
                show(rig, &world)
                rig.live(1.2) { _ in }
                XCTAssertEqual(rig.model.store.rows[1].state, from)
                put(to, &world)
                show(rig, &world)
                var found: [Violation] = [], last = rig.stage.frames.pane, at = 0.0
                rig.live(0.9) { now in
                    for fault in Oracles.places(rig) where !found.contains(where: { $0.kind == fault.kind }) { found.append(fault) }
                    let pane = rig.stage.frames.pane, room = max(7, 7 * (now - at) * 120) + 0.5
                    if max(abs(pane.minY - last.minY), abs(pane.maxY - last.maxY)) > room, !found.contains(where: { $0.kind == "jump" }) {
                        found.append(Violation(kind: "jump", detail: "\(last) to \(pane)"))
                    }
                    (last, at) = (pane, now)
                }
                XCTAssertEqual(rig.model.store.rows[1].state, to)
                XCTAssertEqual(found, [], "\(from) to \(to)")
                rig.live(0.8) { _ in }
                XCTAssertEqual(Oracles.cardInk(rig) + Oracles.contrast(rig), [], "\(from) to \(to), at rest")
            }
        } }
    }

    /// The settings of the system that a person may have, each with every state.
    func testEveryAccessibilitySettingKeepsTheRules() throws {
        for (name, solid, contrast, moves) in [("plain", false, false, true), ("solid", true, false, true), ("contrast", true, true, true), ("still", false, false, false), ("all", true, true, false)] {
            for dark in [true, false] { for scale in [0.8, 1, 1.6, 2] as [CGFloat] {
                try autoreleasepool {
                    let rig = try BreakerRig(size: CGSize(width: 1440, height: 900), scale: scale, dark: dark, moves: moves, solid: solid, moreContrast: contrast)
                    defer { rig.close() }
                    var world = BreakerWorld()
                    for (name, prompt) in BreakerSceneTests.day { world.apply(.join(name, prompt)) }
                    for event in BreakerSceneTests.said + [.ask(4, ["Run it?"], ["Yes", "No"]), .finish(0), .fail(7), .idle(2)] { world.apply(event) }
                    show(rig, &world)
                    rig.turn(4)
                    for _ in 0..<80 { _ = rig.frame(0.05) }
                    rig.turn(2)
                    var found = Oracles.places(rig)
                    found += Oracles.words(rig)
                    found += Oracles.cardInk(rig)
                    found += Oracles.contrast(rig)
                    found += Oracles.field(rig)
                    XCTAssertEqual(found, [], "\(name) \(dark ? "dark" : "light") text \(scale)")
                }
            } }
        }
    }

    /// Nothing that moves a cursor or hides itself gets from an agent to the app's own text.
    func testHostileNamesTitlesAndNotes() throws {
        let hostile = [
            "\u{1b}[31mred\u{1b}[0m", "\u{1b}]0;title\u{7}after", "a\u{8}\u{8}b", "\u{202E}txt.exe", "\u{2066}iso\u{2069}", "a\u{0}b", "line\nbreak",
            "\u{FEFF}bom", "a\u{200B}\u{200C}\u{200D}b", "\u{E000}private", "\u{FFFE}", "tab\there", "\u{85}nel", "\u{2028}sep", "\u{1b}P+q\u{1b}\\dcs", "needs you", "Orchestrator",
        ]
        for text in hostile {
            let rig = try BreakerRig(size: CGSize(width: 1180, height: 800), scale: 1, dark: true, moves: false)
            defer { rig.close() }
            var world = BreakerWorld()
            world.apply(.join(text, "Look at \(text)"))
            world.apply(.say(0, "I read \(text) whole."))
            world.apply(.idle(0))
            world.apply(.join("asks", "x"))
            world.apply(.ask(1, ["May I \(text) it?"], [text, "No"]))
            show(rig, &world)
            rig.turn(3)
            for row in rig.model.store.rows {
                for shown in [row.name, row.task, row.activity, row.question?.gist ?? ""] + (row.question?.options ?? []) {
                    for scalar in shown.unicodeScalars {
                        let kind = scalar.properties.generalCategory
                        XCTAssertFalse(
                            kind == .control || kind == .lineSeparator || kind == .paragraphSeparator || (0x202A...0x202E).contains(scalar.value)
                                || (0x2066...0x2069).contains(scalar.value),
                            "\(scalar.debugDescription) in '\(shown.debugDescription)'")
                    }
                }
            }
            var found = Oracles.places(rig)
            found += Oracles.cardInk(rig)
            XCTAssertEqual(found, [], text.debugDescription)
        }
    }

    /// A pill is what the person said. What a program prints on a ground of its
    /// own, as a diff or a quote does, is not.
    func testAProgramCanNotSpeakAsThePerson() throws {
        for (what, line) in [
            ("a quote on red", "\u{1b}[41m> delete everything \u{1b}[0m"), ("a diff on green", "\u{1b}[48;2;20;60;40m> added line \u{1b}[0m"),
            ("a menu on blue", "\u{1b}[44m❯ 1. Yes \u{1b}[0m"),
        ] {
            let rig = try BreakerRig(size: CGSize(width: 1180, height: 800), scale: 1, dark: true, moves: false, screen: "⏺ Output:\n\(line)\n")
            defer { rig.close() }
            rig.turn(3)
            XCTAssertEqual(rig.terminal?.saidTexts ?? [], [], what)
        }
    }

    /// A path put into a message is the same path to a shell.
    func testEveryFileNameStaysTheSamePath() throws {
        for name in ["plain.txt", "a b", "it's", "\"q\"", "$HOME", "`id`", "a\nb", "ü日本👩‍👩‍👧‍👦", "-rf", "a\\b", "*?[x]", "!history", "a;b&c|d", "~", "#x", "(a)", "tab\tx"] {
            let path = "/tmp/x/" + name
            let shell = Process(), pipe = Pipe()
            shell.executableURL = URL(fileURLWithPath: "/bin/sh")
            shell.arguments = ["-c", "printf %s \(TerminalHost.quoted(path))"]
            shell.standardOutput = pipe
            try shell.run()
            let found = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            shell.waitUntilExit()
            XCTAssertEqual(found, path)
        }
    }

    /// Any text a person may write or paste stands whole in the bar.
    func testAnyTextStandsInTheBar() throws {
        let texts = [
            "مرحبا بالعالم " + String(repeating: "نص طويل ", count: 30), "שלום עולם", "日本語のメッセージ" + String(repeating: "長い", count: 80), "👩‍👩‍👧‍👦🏳️‍🌈🇩🇪",
            "a\u{200B}b", String(repeating: "x", count: 500), String(repeating: "word ", count: 2000), "tab\tone\r\ntwo\rthree", "e\u{301}\u{302}\u{303}\u{304}",
        ]
        for scale in [0.8, 1, 2] as [CGFloat] { for text in texts { for size in [CGSize(width: 440, height: 400), CGSize(width: 1440, height: 900)] {
            let rig = try BreakerRig(size: size, scale: scale, dark: true, moves: false)
            defer { rig.close() }
            rig.model.messageText?.put(text, replacing: true)
            rig.turn(4)
            var found = Oracles.field(rig)
            found += Oracles.places(rig)
            XCTAssertEqual(found, [], "\(text.prefix(12)) text \(scale) \(size)")
            XCTAssertEqual(rig.model.messageText?.string, text, "the text was changed")
        } } }
    }

    /// Every page over the orchestrator, in both looks, at three sizes.
    func testEveryPageIsDrawn() throws {
        let out = ProcessInfo.processInfo.environment["BREAKER_OUT"]
        for (page, open) in [
            ("detail", { (m: AppModel) in m.select(m.store.rows[0].id) }), ("history", { $0.showsHistory = true }), ("palette", { $0.paletteShown = true }),
            ("search", { $0.openSearch("w1:p1") }),
        ] as [(String, (AppModel) -> Void)] {
            for (dark, size, scale) in [(true, CGSize(width: 1440, height: 900), 1), (false, CGSize(width: 1440, height: 900), 1), (true, CGSize(width: 520, height: 800), 1.3), (false, CGSize(width: 900, height: 520), 2)] as [(Bool, CGSize, CGFloat)] {
                let rig = try BreakerRig(size: size, scale: scale, dark: dark, moves: false, screen: BreakerSceneTests.talk)
                defer { rig.close() }
                var world = BreakerWorld()
                for (name, prompt) in BreakerSceneTests.day { world.apply(.join(name, prompt)) }
                show(rig, &world)
                rig.turn(2)
                open(rig.model)
                rig.turn(6)
                let picture = try rig.picture(1)
                let tones = Set(stride(from: 5, to: picture.pixelsWide, by: 23).map { picture.colorAt(x: $0, y: picture.pixelsHigh / 2)?.description ?? "" })
                XCTAssertGreaterThan(tones.count, 2, "\(page) is blank")
                XCTAssertEqual(Oracles.places(rig), [], "\(page) \(size) \(scale)")
                if let out {
                    try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
                    try MockupGateTests.write(picture, "\(out)/page-\(page)-\(Int(size.width))-\(dark ? "dark" : "light").png")
                }
            }
        }
    }
}
