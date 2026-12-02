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

    // MARK: The terminal, rows 76 to 78 and 82 to 89

    /// Row 76. The person's lines by their ground and their mark alone.
    func testOnlyThePersonsLinesAreFound() {
        func find(_ rows: [(String, Bool)]) -> [SaidLines.Item] {
            SaidLines.find(rows: rows.count) { row, column in
                let text = Array(rows[row].0)
                return column < text.count ? (String(text[column]), rows[row].1) : nil
            }
        }
        XCTAssertEqual(find([("⏺ said", false), ("> Make it faster", true), ("⏺ next", false)]).map(\.text), ["Make it faster"])
        // One that wraps is one, and what follows it is not its.
        XCTAssertEqual(find([("> first line", true), ("  second line", true), ("⏺ next", false)]).map(\.text), ["first line\nsecond line"])
        // A mark without a ground is a program's own quote, a ground without a mark a diff or a menu.
        XCTAssertEqual(find([("> quoted", false), ("+ added", true), ("x > y", true)]), [])
        XCTAssertEqual(find([("❯ asked so", true)]).map(\.text), ["asked so"])
        XCTAssertEqual(find([("> one", true), ("⏺", false), ("> two", true)]).map(\.rows), [0...0, 2...2])
        XCTAssertEqual(find([]), [])
        XCTAssertEqual(find([(">", true)]), [])
    }

    /// Row 77. What is copied has the person's lines as they came, with nothing of
    /// the bubbles the app draws.
    func testASelectionHasThePersonsLinesAsTheyCame() throws {
        let (rig, host) = try terminal("⏺ over it\n\u{1b}[48;5;237m> Make the renderer faster and check everything \u{1b}[0m\n⏺ under it\n")
        defer { rig.close() }
        rig.turn(3)
        XCTAssertFalse(rig.said.isEmpty)
        host.screen.selectAll()
        let text = try XCTUnwrap(host.screen.getSelection())
        XCTAssertTrue(text.contains("Make the renderer faster and check everything"), text)
        XCTAssertTrue(text.contains("over it") && text.contains("under it"))
        XCTAssertTrue(text.components(separatedBy: "Make the renderer faster").count == 2, "the person's line is there twice")
    }

    /// Row 78. Gold only where a bullet starts a row.
    func testTheGoldBulletIsOnlyAtTheStartOfARow() throws {
        for dark in [true, false] {
            let (rig, host) = try terminal("⏺ starts a row\nabc ⏺ in the middle\n\u{1b}[31m⏺ with a color of its own\u{1b}[0m\n", dark: dark)
            defer { rig.close() }
            rig.turn(3)
            let warm = try [(0, 0), (1, 4), (2, 0)].map { try warmth(rig, host, $0.0, $0.1) }
            print("gold: \(dark ? "dark" : "light") \(warm)")
            XCTAssertGreaterThan(warm[0], 0.2, "the one that starts a row")
            XCTAssertLessThan(warm[1], 0.08, "one in the middle is not gold")
            XCTAssertGreaterThan(warm[2], 0.05, "a red one keeps its own")
        }
    }

    /// How much redder than blue the ink of a cell is.
    private func warmth(_ rig: BreakerRig, _ host: TerminalHost, _ row: Int, _ column: Int) throws -> Double {
        let pixels = try XCTUnwrap(rig.ink(host.screen, 2)), terminal = host.screen.getTerminal()
        let wide = host.screen.frame.width / CGFloat(terminal.cols), tall = host.screen.frame.height / CGFloat(terminal.rows)
        var red = 0.0, blue = 0.0, count = 0.0
        for y in Int((CGFloat(row) * tall) * 2)..<Int((CGFloat(row + 1) * tall) * 2) {
            for x in Int(CGFloat(column) * wide * 2)..<Int(CGFloat(column + 1) * wide * 2) {
                let c = pixels.at(x, y)
                if c.a > 0.7 { red += c.r; blue += c.b; count += 1 }
            }
        }
        return count == 0 ? 0 : (red - blue) / count
    }

    /// Rows 86 and 87. Colors as they were asked for, each cell at its place.
    func testColorsAndWideCharactersAreWhereTheyShouldBe() throws {
        let (rig, host) = try terminal("\u{1b}[38;2;200;40;10m█\u{1b}[0m\u{1b}[38;5;196m█\u{1b}[0m\u{1b}[48;2;10;200;90m \u{1b}[0m\u{1b}[7m \u{1b}[0m\n日本X\n👩‍👩‍👧‍👦Y\ne\u{301}Z\n")
        defer { rig.close() }
        rig.turn(3)
        let pixels = try XCTUnwrap(rig.ink(host.screen, 2)), terminal = host.screen.getTerminal()
        let wide = host.screen.frame.width / CGFloat(terminal.cols), tall = host.screen.frame.height / CGFloat(terminal.rows)
        func middle(_ row: Int, _ column: Int) -> (r: Double, g: Double, b: Double, a: Double) {
            pixels.at(Int((CGFloat(column) + 0.5) * wide * 2), Int((CGFloat(row) + 0.5) * tall * 2))
        }
        let one = middle(0, 0), two = middle(0, 1), three = middle(0, 2)
        XCTAssertEqual(one.r, 200 / 255, accuracy: 0.06); XCTAssertEqual(one.b, 10 / 255, accuracy: 0.06)
        XCTAssertGreaterThan(two.r - two.b, 0.4, "196 is red")
        XCTAssertGreaterThan(three.g - three.r, 0.4, "a ground of true color")
        XCTAssertGreaterThan(middle(0, 3).a, 0.5, "inverse")
        // After two wide ones, four cells, so X stands in the fifth.
        func inkIn(_ row: Int, _ column: Int) -> Bool {
            var count = 0
            for y in Int(CGFloat(row) * tall * 2)..<Int(CGFloat(row + 1) * tall * 2) { for x in Int(CGFloat(column) * wide * 2)..<Int(CGFloat(column + 1) * wide * 2) where pixels.at(x, y).a > 0.5 { count += 1 } }
            return count > 6
        }
        XCTAssertTrue(inkIn(1, 0) && inkIn(1, 2) && inkIn(1, 4), "the wide ones and what follows")
        XCTAssertFalse(inkIn(1, 5), "nothing after it")
        XCTAssertTrue(inkIn(2, 2), "what follows an emoji of several")
        XCTAssertTrue(inkIn(3, 1), "what follows a letter with its accent")
    }

    /// Row 137. Agents come and go while a page is open, while one types and while a
    /// question waits. What was typed stays.
    func testAgentsComeAndGoWhileSomethingIsOpen() throws {
        let opens: [(String, (BreakerRig) -> Void)] = [
            ("nothing", { _ in }), ("history", { $0.model.showsHistory = true }), ("palette", { $0.model.paletteShown = true }),
            ("search", { $0.model.openSearch("w1:p1") }), ("detail", { if let id = $0.model.store.rows.first?.id { $0.model.select(id) } }),
            ("draft", { $0.model.messageText?.put("half a thought", replacing: true) }),
        ]
        for (what, open) in opens {
            let rig = try BreakerRig(size: CGSize(width: 1440, height: 900), scale: 1, dark: true, moves: false)
            defer { rig.close() }
            var world = BreakerWorld()
            for (name, prompt) in BreakerSceneTests.day.prefix(4) { world.apply(.join(name, prompt)) }
            show(rig, &world)
            open(rig)
            rig.turn(4)
            let typed = rig.model.messageText?.string
            for step in 0..<10 {
                if step % 2 == 0 { world.apply(.join("new-\(step)", "Do it")) } else { world.apply(.leave(step % 3)) }
                if step == 5 { world.apply(.ask(0, ["May I go on?"], ["Yes", "No"])) }
                show(rig, &world)
                rig.turn(3)
                XCTAssertEqual(rig.model.messageText?.string, typed, "\(what), step \(step)")
                XCTAssertEqual((Oracles.places(rig).filter { $0.kind != "pane under 100 pt" } + Oracles.drawn(rig)).map(\.kind), [], "\(what), step \(step)")
            }
            if what == "draft" { XCTAssertEqual(typed, "half a thought") }
        }
    }

    private func terminal(_ screen: String, dark: Bool = true) throws -> (BreakerRig, TerminalHost) {
        let rig = try BreakerRig(size: CGSize(width: 1180, height: 800), scale: 1, dark: dark, moves: false, screen: screen)
        rig.turn(3)
        return (rig, try XCTUnwrap(rig.terminal))
    }

    /// A card that asks says the sentence that asks, not the first line of what it is
    /// about. Read from its pixels: the card's own idea of its question is not asked.
    func testACardSaysTheSentenceThatAsks() throws {
        let asked = "Shall I run it now and then open the report?"
        let question = Question(text: ["Bash command", "", "cargo build --release", "This builds everything again.", "", asked], options: ["Yes", "No"])
        XCTAssertEqual(question.gist, asked)
        let rig = try BreakerRig(size: CGSize(width: 1440, height: 900), scale: 1, dark: true, moves: false)
        defer { rig.close() }
        var world = BreakerWorld()
        world.apply(.join("builder", "Build it"))
        world.apply(.join("other", "Wait"))
        world.apply(.ask(0, ["Bash command", "", "cargo build --release", "This builds everything again.", "", asked], ["Yes", "No"]))
        show(rig, &world)
        rig.turn(5)
        let card = try XCTUnwrap(rig.cards.first { $0.card.row.state == .needsYou })
        let read = BreakerReader.lines(card, rig).joined(separator: " ")
        XCTAssertGreaterThan(BreakerReader.share(of: "Shall I run it now", in: read), 0.85, "the card reads '\(read)'")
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
