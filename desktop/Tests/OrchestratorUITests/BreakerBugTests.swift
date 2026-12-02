import AppKit
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// One small failing test for each bug in BUGS.md, by its number.
@MainActor
final class BreakerBugTests: XCTestCase {
    private func rig(
        _ events: [BreakerWorld.Event], size: CGSize = CGSize(width: 1440, height: 900), dark: Bool = true, screen: String = ""
    ) throws -> (BreakerRig, BreakerWorld) {
        let rig = try BreakerRig(size: size, scale: 1, dark: dark, moves: false, screen: screen)
        var world = BreakerWorld()
        for event in events { world.apply(event) }
        rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .idle)
        rig.turn(4)
        for _ in 0..<60 { _ = rig.frame(0.05) }
        rig.turn(2)
        return (rig, world)
    }

    /// B1. Claude wraps its prose. A note is the sentence and not its first row.
    func testB1ANoteIsTheWholeSentence() throws {
        let said = "Both red tests are about glyphs wider than one cell, so I sent it the three files that decide the width."
        let (rig, _) = try rig([.join("tests", "Run"), .say(0, said), .idle(0)])
        defer { rig.close() }
        XCTAssertEqual(rig.model.store.rows.first?.activity, said)
    }

    /// B3. The text of a card is not sliced at its foot.
    func testB3NoTextIsSlicedAtTheFootOfACard() throws {
        let (rig, _) = try rig(BreakerSceneTests.day.map { .join($0.0, $0.1) } + [BreakerSceneTests.asks(7)], size: CGSize(width: 900, height: 600))
        defer { rig.close() }
        XCTAssertEqual(Oracles.cardInk(rig), [])
    }

    /// B5. The bar and the card show the line that asks, as it was asked.
    func testB5TheLineThatAsksIsShown() throws {
        let (rig, _) = try rig([.join("tests", "Run"), BreakerSceneTests.asks(0)])
        defer { rig.close() }
        let gist = try XCTUnwrap(rig.model.store.rows.first?.question?.gist)
        XCTAssertFalse(gist.hasSuffix(".?"), gist)
        XCTAssertEqual(gist, "Which of the three shall I build?")
    }

    /// B6. Wide characters take two cells, the second is no space.
    func testB6WideTextInAPillHasNoSpacesOfItsOwn() throws {
        let (rig, _) = try rig([], screen: "\u{1b}[48;5;237m> 日本語と絵文字 \u{1b}[0m\n")
        defer { rig.close() }
        XCTAssertEqual(rig.terminal?.saidTexts, ["日本語と絵文字"])
    }

    /// B7. An emoji the person sent is in what they said.
    func testB7EmojiInAPillStay() throws {
        let (rig, _) = try rig([], screen: "\u{1b}[48;5;237m> ship it 🚀 now \u{1b}[0m\n\n\u{1b}[48;5;237m> e\u{301}te 👩‍👩‍👧‍👦 \u{1b}[0m\n")
        defer { rig.close() }
        XCTAssertEqual(rig.terminal?.saidTexts.first.map { $0.contains("🚀") }, true, "\(rig.terminal?.saidTexts ?? [])")
        XCTAssertEqual(rig.terminal?.saidTexts.last.map { $0.contains("👩‍👩‍👧‍👦") }, true, "\(rig.terminal?.saidTexts ?? [])")
    }

    /// B9. Every text on a narrow card keeps 4.5 on what is drawn behind it.
    func testB9ContrastOnNarrowCards() throws {
        for dark in [true, false] {
            let (rig, _) = try rig(
                BreakerSceneTests.day.map { .join($0.0, $0.1) } + [.ask(7, ["Run it?"], ["Yes", "No"]), .finish(1), .fail(6), .fail(3)], dark: dark)
            defer { rig.close() }
            XCTAssertEqual(Oracles.contrast(rig), [])
        }
    }

    /// B4. When some leave, the cards that stay keep inside the window.
    func testB4CardsStayInTheWindowWhileOthersLeave() throws {
        var motion = RowMotion()
        let ids = (0..<10).map { "a\($0)" }, inner: CGFloat = 1402
        motion.follow(ids, inner: inner, height: 122, animated: true)
        motion.follow(Array(ids.suffix(4)), inner: inner, height: 122, animated: true)
        var worst: CGFloat = 0
        for _ in 0..<600 {
            _ = motion.advance(1.0 / 120)
            for place in motion.places(inner: inner, full: 122) { worst = max(worst, place.frame.maxX - inner, -place.frame.minX) }
        }
        XCTAssertLessThan(worst, 0.5, "a card is \(worst) pt outside the row")
    }

    /// B8. What an agent said last before its program ended is its note.
    func testB8AGoneAgentKeepsItsLastWords() throws {
        let runtime = ScriptedRuntime()
        defer { runtime.end() }
        runtime.change { $0.join("tests", "Run") }
        runtime.start()
        let store = SessionStore(location: runtime.location, launcher: ServerLauncher(binary: nil))
        store.start()
        defer { store.stop() }
        let end = Date().addingTimeInterval(2)
        while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        runtime.change { world in
            world.apply(.say(0, "error: could not parse session.json"))
            world.apply(.fail(0))
        }
        let later = Date().addingTimeInterval(3)
        while Date() < later { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertEqual(store.rows.first?.state, .failed)
        XCTAssertEqual(store.rows.first?.activity, "error: could not parse session.json")
    }

    /// B11. A name breaks at its separators, not inside a number or before a hyphen.
    func testB11NamesBreakAtTheirSeparators() throws {
        let (many, _) = try rig((0..<40).map { .join("agent-\($0)", "Work") })
        defer { many.close() }
        XCTAssertEqual(Oracles.words(many).filter { $0.kind.contains("name") }.first, nil)
        let (long, _) = try rig([.join(BreakerSceneTests.longName, "Work")] + BreakerSceneTests.day.dropFirst().map { .join($0.0, $0.1) })
        defer { long.close() }
        XCTAssertEqual(Oracles.words(long).filter { $0.kind.contains("name") }.first, nil)
    }

    private func light(_ rig: BreakerRig, _ rect: CGRect) throws -> Double {
        let size = rig.size
        let image = try XCTUnwrap(BreakerRig.lights?.image(rig.model.strands, .init(size: size, scale: 1, now: rig.time, dark: true, still: false)))
        let bitmap = NSBitmapImageRep(cgImage: image)
        var most = 0.0
        for x in Int(max(rect.minX, 0))..<Int(min(rect.maxX, size.width)) { for y in Int(rect.minY)..<Int(rect.maxY) {
            if let c = bitmap.colorAt(x: x, y: y) { most = max(most, Double(c.redComponent + c.greenComponent + c.blueComponent) * Double(c.alphaComponent)) }
        } }
        return most
    }

    /// B12. The strands of those out of sight do not add up to a glare.
    func testB12StrandsOfHiddenAgentsDoNotGlare() throws {
        let (rig, _) = try rig((0..<40).map { .join("agent-\($0)", "Work") } + (0..<40).map { .idle($0) })
        defer { rig.close() }
        let row = rig.stage.frames.row
        let card = try XCTUnwrap(rig.cards.first).frame
        let one = try light(rig, CGRect(x: card.midX - 6, y: card.maxY - 6, width: 12, height: 12))
        let edge = try light(rig, CGRect(x: row.maxX - 12, y: row.maxY - 6, width: 24, height: 12))
        XCTAssertLessThan(edge, one * 2, "a strand at rest is \(one), those at the edge are \(edge)")
    }

    /// B13. No light circles a card that is faded out, over the count.
    func testB13NoLightCirclesAFadedCard() throws {
        let (rig, _) = try rig((0..<40).map { .join("agent-\($0)", "Work") })
        defer { rig.close() }
        let row = rig.stage.frames.row
        XCTAssertLessThan(try light(rig, CGRect(x: row.maxX - 64, y: row.minY + 6, width: 64, height: row.height - 30)), 0.15)
    }

    /// B14. What waits to be sent leaves the orchestrator its room.
    func testB14ALongQueueLeavesThePaneItsRoom() throws {
        let (rig, _) = try rig([.join("tests", "Run")], size: CGSize(width: 900, height: 600))
        defer { rig.close() }
        rig.model.outbox = [String(repeating: "And then look at every file that was changed today. ", count: 60)]
        rig.turn(6)
        XCTAssertEqual(Oracles.places(rig), [])
    }

    /// B15. A frame of motion fits in a frame of the display, 8.3 ms at 120 Hz.
    /// By the time of this thread, so other work on the Mac does not count.
    func testB15AFrameOfMotionFitsInAFrame() throws {
        for (count, size) in [(10, CGSize(width: 1440, height: 900)), (24, CGSize(width: 1440, height: 900)), (40, CGSize(width: 2560, height: 1440))] {
            let rig = try BreakerRig(size: size, scale: 1, dark: true, moves: true)
            defer { rig.close() }
            var world = BreakerWorld()
            world.apply(.join("first", "Work"))
            rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .idle)
            rig.turn(2)
            for _ in 0..<40 { _ = rig.frame(0.05) }
            for index in 1..<count { world.apply(.join("agent-\(index)", "Fix it")) }
            rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .idle)
            rig.turn(1)
            var times: [Double] = []
            for _ in 0..<90 {
                let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                _ = rig.frame()
                times.append(Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6)
            }
            times.sort()
            print(String(format: "frame: %d agents, middle %.1f ms, worst of 90 %.1f ms", count, times[45], times[89]))
            XCTAssertLessThan(times[45], 8.3, "\(count) agents")
        }
    }

    /// B16. An agent that left is gone, also when nothing may move.
    func testB16AnAgentThatLeftLeavesNoGhost() throws {
        for moves in [false, true] {
            let rig = try BreakerRig(size: CGSize(width: 1440, height: 900), scale: 1, dark: true, moves: moves)
            defer { rig.close() }
            var world = BreakerWorld()
            for name in ["one", "two", "three"] { world.apply(.join(name, "Work")) }
            func show() {
                rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .idle)
                rig.turn(3)
                for _ in 0..<80 { _ = rig.frame(0.05) }
            }
            show()
            world.apply(.leave(1))
            show()
            XCTAssertEqual(rig.cards.map(\.card.row.name).sorted(), ["one", "three"], moves ? "with motion" : "with motion reduced, or no one looking")
        }
    }

    /// B3 again. A line that is there can be read: the last one is neither sliced
    /// nor faded, and the card that asks shows its whole question.
    func testB3EveryLineThatShowsCanBeRead() throws {
        let (rig, _) = try rig(BreakerSceneTests.day.map { .join($0.0, $0.1) } + BreakerSceneTests.said + [BreakerSceneTests.asks(7)], size: CGSize(width: 900, height: 600))
        defer { rig.close() }
        for card in rig.cards where rig.stage.counts.right == 0 || card.frame.maxX < rig.stage.frames.row.maxX - 100 {
            let pixels = try XCTUnwrap(rig.ink(card.host)), box = card.host.bounds
            func most(_ rect: CGRect) -> Double {
                var most = 0.0
                for y in Int(rect.minY * 2)..<min(Int(rect.maxY * 2), pixels.height) { for x in 0..<pixels.width { most = max(most, pixels.at(x, y).a) } }
                return most
            }
            let full = most(box), foot = most(CGRect(x: 0, y: box.height - 16, width: box.width, height: 16))
            XCTAssertTrue(foot < 0.02 || foot > full * 0.9, "\(card.card.row.name): the last line has \(foot) of \(full) of its ink")
            // The small form has no note, there the bar has the question.
            if card.card.row.state == .needsYou, card.card.form == .cards {
                let inset = AgentCard.inset(card.card.width, 1)
                let room = card.card.width - inset.leading - inset.trailing
                let lines = Oracles.texts(card.card).filter { !$0.0.isEmpty }.map { text, style in
                    CGFloat(Lines.broken(text, font: style.nsFont(1), room: room).count) * (style == .small ? 21 : 22.5)
                }.reduce(0, +)
                XCTAssertLessThanOrEqual(inset.top + lines + 2, box.height, "the question does not fit its card")
            }
        }
    }

    /// B17. A word of a note is not broken inside on the narrowest card.
    func testB17NotesKeepTheirWordsWhole() throws {
        let (rig, _) = try rig(BreakerSceneTests.day.map { .join($0.0, $0.1) } + [.say(6, "I could reproduce two of three."), .idle(6)], size: CGSize(width: 900, height: 600))
        defer { rig.close() }
        XCTAssertEqual(Oracles.words(rig).filter { $0.kind.contains("note") }, [])
    }

    /// B18. An option that is wider than its card breaks at one of its hyphens.
    func testB18AnOptionBreaksAtAHyphen() {
        let lines = Lines.broken("--dangerously-skip-permissions", font: TextStyle.small.nsFont(1.3), room: 141)
        for line in lines.dropLast() { XCTAssertTrue(["-", "\u{2011}"].contains(line.replacingOccurrences(of: "\u{200B}", with: "").last), "\(lines)") }
    }

    /// B19. A row that becomes taller keeps its gaps, so the pane under it moves softly.
    func testB19ThePaneMovesSoftlyWhenTheRowGetsTaller() throws {
        let rig = try BreakerRig(size: CGSize(width: 1440, height: 900), scale: 1, dark: true, moves: true)
        defer { rig.close() }
        var world = BreakerWorld()
        for (name, prompt) in BreakerSceneTests.day { world.apply(.join(name, prompt)) }
        func show() {
            rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .idle)
            rig.turn(1)
        }
        show()
        for _ in 0..<80 { _ = rig.frame(0.05) }
        world.apply(.say(0, "Both red tests are about glyphs wider than one cell, so I sent it the three files that decide the width and asked it to stop guessing."))
        world.apply(.idle(0))
        var last = rig.stage.frames.pane.minY, worst: CGFloat = 0
        show()
        for _ in 0..<240 {
            worst = max(worst, abs(rig.stage.frames.pane.minY - last))
            last = rig.stage.frames.pane.minY
            _ = rig.frame()
        }
        XCTAssertGreaterThan(rig.stage.frames.row.height, 130, "the row did not get taller, so nothing is tested")
        XCTAssertLessThan(worst, 7)
    }

    /// B20. Plain cards too: the words for working and idle keep 4.5 in the brightest part of the world.
    func testB20ContrastOnPlainCards() throws {
        for size in [CGSize(width: 1440, height: 900), CGSize(width: 3840, height: 2160)] {
            let (rig, _) = try rig(BreakerSceneTests.day.map { .join($0.0, $0.1) } + (0..<10).filter { $0 % 2 == 0 }.map { .idle($0) }, size: size)
            defer { rig.close() }
            XCTAssertEqual(Oracles.contrast(rig), [], "\(size)")
        }
    }

    /// B21. Ten stand in one row, whole, whatever their names are.
    func testB21TenStandInOneRow() throws {
        let (rig, _) = try rig([.join(BreakerSceneTests.longName, "Look")] + BreakerSceneTests.day.dropFirst().map { .join($0.0, $0.1) })
        defer { rig.close() }
        XCTAssertEqual(Oracles.inSight(rig), [])
    }

    /// B22. The one that asks is in sight, and the count says who is not.
    func testB22TheOneThatAsksIsInSight() throws {
        let (rig, _) = try rig(BreakerSceneTests.day.map { .join($0.0, $0.1) } + BreakerSceneTests.said + [BreakerSceneTests.asks(7)], size: CGSize(width: 900, height: 600))
        defer { rig.close() }
        XCTAssertEqual(Oracles.inSight(rig), [])
    }

    /// B23. No ellipsis of the app's own: whole sentences, or whole clauses.
    func testB23NothingEndsInTheAppsOwnEllipsis() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/OrchestratorUI")
        // Only what shortens names may name one, the oracle sees to when it may.
        var marks = 0
        for file in try FileManager.default.contentsOfDirectory(at: sources, includingPropertiesForKeys: nil) where file.pathExtension == "swift" {
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                guard line.contains("\"…\"") || line.contains("\\u{2026}") else { continue }
                if line.hasSuffix("// names only") { marks += 1 } else { XCTFail("\(file.lastPathComponent): \(line)") }
            }
        }
        XCTAssertLessThanOrEqual(marks, 2, "more places shorten than the two for names")
        let long = "Both red tests are about glyphs wider than one cell, so I sent it the three files that decide the width and asked it to stop guessing."
        for size in [CGSize(width: 900, height: 600), CGSize(width: 1440, height: 900)] {
            let (rig, _) = try rig(BreakerSceneTests.day.map { .join($0.0, $0.1) } + BreakerSceneTests.said + [.say(3, long), .idle(3)], size: size)
            defer { rig.close() }
            XCTAssertEqual(Oracles.shortened(rig).first, nil, "\(size)")
        }
        // Without spaces: Japanese is broken between its characters, and an endless word where it has to be.
        let (wide, _) = try rig(BreakerSceneTests.day.map { .join($0.0, $0.1) } + [.say(0, "すべてのテストが成功しました。次はドキュメントを更新します。"), .idle(0), .say(1, String(repeating: "x", count: 60)), .idle(1)])
        defer { wide.close() }
        XCTAssertEqual(Oracles.shortened(wide).first, nil)
    }

    /// B24. A click on the count moves the row, and no card stays where it was.
    func testB24ScrollingTheRowLeavesNoGhosts() throws {
        for moves in [false, true] {
            let rig = try BreakerRig(size: CGSize(width: 1440, height: 900), scale: 1, dark: true, moves: moves)
            defer { rig.close() }
            var world = BreakerWorld()
            for index in 0..<40 { world.apply(.join("agent-\(index)", "Work")) }
            world.apply(.ask(39, ["Run it?"], ["Yes", "No"]))
            rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .idle)
            rig.turn(3)
            for _ in 0..<80 { _ = rig.frame(0.05) }
            XCTAssertEqual(rig.ghosts, [], "before")
            for left in [false, true] {
                rig.clickCount(left: left)
                rig.turn(1)
                for _ in 0..<20 { _ = rig.frame(0.05) }
                XCTAssertEqual(rig.ghosts, [], "after a click on the \(left ? "left" : "right") count, \(moves ? "with motion" : "without")")
                if let out = ProcessInfo.processInfo.environment["BREAKER_OUT"], !moves { try MockupGateTests.write(try rig.picture(1), "\(out)/B24-after-\(left ? "left" : "right").png") }
            }
        }
    }

    /// B24. The same while the window is made smaller and larger.
    func testB24ResizingLeavesNoGhosts() throws {
        for moves in [false, true] {
            let rig = try BreakerRig(size: CGSize(width: 3440, height: 1440), scale: 1, dark: true, moves: moves)
            defer { rig.close() }
            var world = BreakerWorld()
            for index in 0..<40 { world.apply(.join("agent-\(index)", "Work")) }
            rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .idle)
            rig.turn(3)
            for _ in 0..<80 { _ = rig.frame(0.05) }
            for width in [900, 3440, 1180, 2560] as [CGFloat] {
                rig.resize(CGSize(width: width, height: 900))
                for _ in 0..<40 { _ = rig.frame(0.05) }
                XCTAssertEqual(rig.ghosts, [], "at \(width), \(moves ? "with motion" : "without")")
            }
        }
    }

    /// B25. Send stands in the middle of a field of one line, at every text size.
    func testB25SendStandsInTheMiddleOfItsField() throws {
        for scale in [0.8, 1, 1.3, 1.6, 2] as [CGFloat] { for size in [CGSize(width: 900, height: 600), CGSize(width: 1440, height: 900), CGSize(width: 520, height: 1200)] {
            let rig = try BreakerRig(size: size, scale: scale, dark: true, moves: false)
            defer { rig.close() }
            rig.turn(4)
            let send = try XCTUnwrap(rig.stage.shownPanes.last).frame, field = rig.stage.shownPanes[rig.stage.shownPanes.count - 2].frame
            let top = send.minY - field.minY, foot = field.maxY - send.maxY
            XCTAssertLessThanOrEqual(abs(top - foot), 3, "text \(scale), \(size): \(top) over it, \(foot) under it")
            XCTAssertGreaterThanOrEqual(min(top, foot), 5, "text \(scale), \(size)")
        } }
    }

    /// B27. Where there is room for cards, there are cards.
    func testB27LargeWindowsShowCards() throws {
        for size in [CGSize(width: 2560, height: 1440), CGSize(width: 3440, height: 1440), CGSize(width: 5120, height: 2880), CGSize(width: 1920, height: 1080)] {
            let (rig, _) = try rig(BreakerSceneTests.day.map { .join($0.0, $0.1) } + BreakerSceneTests.said + [BreakerSceneTests.asks(7)], size: size)
            defer { rig.close() }
            XCTAssertEqual(rig.stage.settings.layout?.row, .cards, "\(size)")
        }
    }

    /// B28. The smallest window has a row that says who asks, and ten lines.
    func testB28TheSmallestWindowKeepsItsRules() throws {
        for scale in [0.8, 1, 1.3, 1.6, 2] as [CGFloat] { for agents in [1, 3, 10] { for bar in BreakerMatrix.Bar.allCases {
            let least = LayoutProposal.least(scale)
            let found = try BreakerMatrixTests.app(least, agents, scale, bar)
            XCTAssertEqual(found, [], "\(least), \(agents) agents, text \(scale), \(bar)")
        } } }
    }

    /// B31. The palette is whole in the window, at every size and text size.
    func testB31ThePaletteStaysInTheWindow() throws {
        for (size, scale) in [(CGSize(width: 900, height: 520), 2), (CGSize(width: 440, height: 330), 1), (CGSize(width: 1440, height: 900), 1), (CGSize(width: 520, height: 800), 1.3)] as [(CGSize, CGFloat)] {
            let rig = try BreakerRig(size: size, scale: scale, dark: true, moves: false)
            defer { rig.close() }
            var world = BreakerWorld()
            for (name, prompt) in BreakerSceneTests.day { world.apply(.join(name, prompt)) }
            rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .idle)
            rig.turn(4)
            let before = try rig.picture(1)
            rig.model.paletteShown = true
            rig.turn(6)
            let after = try rig.picture(1)
            // It changes nothing in the last points at the foot, where its shadow may be.
            var changed = 0
            for x in stride(from: 0, to: after.pixelsWide, by: 3) {
                guard let a = before.colorAt(x: x, y: after.pixelsHigh - 2), let b = after.colorAt(x: x, y: after.pixelsHigh - 2) else { continue }
                if abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent) > 0.25 { changed += 1 }
            }
            XCTAssertLessThan(changed, 4, "\(size), text \(scale): the palette reaches the window's foot")
        }
    }

    /// B33. One that starts to ask goes to the front, and none that is in sight jumps.
    func testB33GoingToTheFrontIsNoJump() throws {
        for (count, size) in [(40, CGSize(width: 1440, height: 900)), (10, CGSize(width: 900, height: 600)), (12, CGSize(width: 1180, height: 800))] {
            let rig = try BreakerRig(size: size, scale: 1, dark: true, moves: true)
            defer { rig.close() }
            var world = BreakerWorld()
            for index in 0..<count { world.apply(.join("agent-\(index)", "Work")) }
            func show() {
                rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .idle)
                rig.turn(2)
            }
            show()
            for _ in 0..<80 { _ = rig.frame(0.05) }
            var worst: (CGFloat, String) = (0, "")
            for event in [BreakerWorld.Event.ask(count - 1, ["Run it?"], ["Yes", "No"]), .ask(3, ["And this?"], ["Yes", "No"]), .work(count - 1, "Working"), .work(3, "Working")] {
                var last = Dictionary(rig.cards.map { ($0.id, $0.frame) }) { a, _ in a }
                world.apply(event)
                show()
                for _ in 0..<150 {
                    for card in rig.cards {
                        guard let around = card.host.superview, !around.isHidden, around.alphaValue > 0.3, let before = last[card.id] else { continue }
                        let row = rig.stage.frames.row
                        // In sight before and after.
                        guard card.frame.minX < row.maxX, card.frame.maxX > row.minX, before.minX < row.maxX, before.maxX > row.minX else { continue }
                        let jump = max(abs(before.minX - card.frame.minX), abs(before.width - card.frame.width))
                        if jump > worst.0 { worst = (jump, "\(card.card.row.name) \(Int(before.minX)) to \(Int(card.frame.minX)), strength \(around.alphaValue), after \(String(describing: event).prefix(14))") }
                    }
                    last = Dictionary(rig.cards.map { ($0.id, $0.frame) }) { a, _ in a }
                    _ = rig.frame()
                }
            }
            XCTAssertLessThanOrEqual(worst.0, 7, "\(count) agents, \(size): \(worst.1)")
        }
    }

    /// B34. A name in a script without spaces breaks between its characters and keeps its middle.
    func testB34AJapaneseNameIsWhole() throws {
        let name = String(repeating: "日本語の名前は", count: 4)
        for (size, count) in [(CGSize(width: 2560, height: 1440), 10), (CGSize(width: 3840, height: 2160), 20), (CGSize(width: 3840, height: 2160), 11), (CGSize(width: 1440, height: 900), 10)] {
          for name in [name] + [20, 26, 29, 33].map({ String(repeating: "日", count: $0) }) {
            let (rig, _) = try rig([.join(name, "")] + (1..<count).map { .join("agent-\($0)", "Look") }, size: size)
            defer { rig.close() }
            XCTAssertEqual(Oracles.shortened(rig).first { $0.kind.contains("name") }, nil, "\(size), \(count), \(name.count) characters")
          }
        }
    }

    /// B20 again. Notes too, on wide cards in the brightest part of the world.
    func testB20NotesOnWideCards() throws {
        for dark in [true, false] { for size in [CGSize(width: 3840, height: 2160), CGSize(width: 5120, height: 2880), CGSize(width: 2560, height: 1440)] {
            for count in [2, 4, 6, 8] {
                let rig = try BreakerRig(size: size, scale: 1, dark: dark, moves: true)
                defer { rig.close() }
                var world = BreakerWorld()
                for index in 0..<count { world.apply(.join("agent-\(index)", "Run the full suite against the new renderer. Then report.")) }
                rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .working)
                rig.turn(3)
                // The lights of the world drift, so the brightest part comes by.
                for step in 0..<900 {
                    _ = rig.frame(0.1)
                    guard step % 150 == 149 else { continue }
                    XCTAssertEqual(Oracles.contrast(rig), [], "\(count) cards, \(size), \(dark ? "dark" : "light"), drift \(rig.stage.drift)")
                }
            }
        } }
    }

    /// B35. The bar and the layout agree and come to rest, whatever is queued.
    func testB35AQueueLetsTheWindowRest() throws {
        for (size, agents, queue) in [
            (CGSize(width: 900, height: 480), 25, 1), (CGSize(width: 960, height: 640), 40, 2), (CGSize(width: 960, height: 640), 10, 2), (CGSize(width: 900, height: 600), 10, 3), (CGSize(width: 1440, height: 900), 10, 6),
            (CGSize(width: 440, height: 400), 3, 1), (CGSize(width: 700, height: 560), 7, 2),
        ] {
            for scale in [1, 1.3, 1.6] as [CGFloat] {
                let rig = try BreakerRig(size: size, scale: scale, dark: true, moves: true)
                defer { rig.close() }
                var world = BreakerWorld()
                for index in 0..<agents { world.apply(.join("agent-\(index)", "Work")) }
                rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .working)
                rig.turn(3)
                for _ in 0..<80 { _ = rig.frame(0.05) }
                for index in 0..<queue { rig.model.outbox.append(queue == 1 ? String(repeating: "x", count: 400) : "Then run step \(index) and tell me what came of it.") }
                rig.turn(5)
                var rows: Set<String> = [], left = 200
                while left > 0, rig.frame(0.05) { left -= 1; rig.turn(1); rows.insert("\(rig.stage.settings.layout!.row) \(Int(rig.stage.frames.bar.height))") }
                XCTAssertGreaterThan(left, 0, "\(size), \(agents) agents, \(queue) queued, text \(scale) never rests, last \(rows.count) states")
                rig.turn(3)
                XCTAssertEqual(Oracles.pane(rig, hasContent: true), [], "\(size), \(agents) agents, \(queue) queued, text \(scale)")
            }
        }
    }

    /// B37. A chip is one line, whatever the name.
    func testB37AChipIsOneLine() throws {
        for (size, scale) in [(CGSize(width: 960, height: 640), 1.6), (CGSize(width: 900, height: 480), 1), (CGSize(width: 1400, height: 500), 1.3), (CGSize(width: 900, height: 520), 2)] as [(CGSize, CGFloat)] {
            for name in [BreakerSceneTests.longName, String(repeating: "W", count: 60), String(repeating: "日本語", count: 20), "مراجع-الكود-الطويل-جدا-هنا-للاختبار", "a b c d e f g h i j k l m n o p q r s t u v w x y z"] {
                let rig = try BreakerRig(size: size, scale: scale, dark: true, moves: false)
                defer { rig.close() }
                var world = BreakerWorld()
                world.apply(.join(name, "Look"))
                for index in 0..<9 { world.apply(.join("agent-\(index)", "Look")) }
                rig.model.notice = "I rewrote the layout and reran the gate, everything passes now except one test that is about the cost of the world, which I left as it is."
                rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .idle)
                rig.turn(4)
                guard rig.stage.settings.layout?.row == .chips else { continue }
                let card = try XCTUnwrap(rig.cards.first { $0.card.row.name == rig.model.store.rows[0].name })
                let pixels = try XCTUnwrap(rig.ink(card.host)), box = card.host.bounds
                XCTAssertFalse(pixels.hasInk(CGRect(x: 0, y: 0, width: box.width, height: 1)), "top, \(size) \(scale) \(name.prefix(12))")
                XCTAssertFalse(pixels.hasInk(CGRect(x: 0, y: box.height - 1, width: box.width, height: 1)), "foot, \(size) \(scale) \(name.prefix(12))")
                if let out = ProcessInfo.processInfo.environment["BREAKER_OUT"], name == BreakerSceneTests.longName {
                    try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
                    try MockupGateTests.write(try rig.picture(1), "\(out)/B37-\(Int(size.width))-\(Int(scale * 100)).png")
                }
            }
        }
    }

    /// B42. The orchestrator's pane keeps its room in every frame, also while a
    /// window that became smaller is on its way to its new layout.
    func testB42ThePaneNeverVanishesOnTheWay() throws {
        for (from, to) in [
            (CGSize(width: 2560, height: 1440), CGSize(width: 900, height: 480)), (CGSize(width: 1440, height: 900), CGSize(width: 900, height: 600)),
            (CGSize(width: 1440, height: 900), CGSize(width: 520, height: 500)), (CGSize(width: 1728, height: 1079), CGSize(width: 864, height: 540)),
        ] {
            for scale in [1, 1.6] as [CGFloat] { for queue in [0, 3] { for asks in [false, true] {
                let rig = try BreakerRig(size: from, scale: scale, dark: true, moves: true)
                defer { rig.close() }
                var world = BreakerWorld()
                for (name, prompt) in BreakerSceneTests.day { world.apply(.join(name, prompt)) }
                for event in BreakerSceneTests.said { world.apply(event) }
                if asks { world.apply(.ask(3, BreakerSceneTests.twelve, BreakerSceneTests.options)) }
                for index in 0..<queue { rig.model.outbox.append("Then run step \(index) and tell me what came of it.") }
                rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .working)
                rig.turn(4)
                for _ in 0..<80 { _ = rig.frame(0.05) }
                rig.resize(to)
                var least = CGFloat.infinity, at = 0, under = 0
                for step in 0..<360 {
                    let height = rig.stage.frames.pane.height
                    if height < 100 { under += 1 }
                    if height < least { (least, at) = (height, step) }
                    _ = rig.frame()
                    if step % 8 == 0 { rig.turn(1) }
                }
                XCTAssertGreaterThanOrEqual(least, 100, "\(from) to \(to), text \(scale), \(queue) queued\(asks ? ", one asks" : ""): \(Int(least)) pt at frame \(at), under 100 for \(under) frames of 120 a second")
            } } }
        }
    }

    /// B43. The pane comes to its place softly, at the end of a motion too.
    func testB43ThePaneDoesNotSnapAtTheEnd() throws {
        for seed in [10280, 10465, 10547, 10852, 10953, 11143, 11476] as [UInt64] {
            try autoreleasepool {
                let found = try BreakerFuzzTests.run(BreakerCase(seed: seed)).filter { $0.kind.contains("jumps") }
                XCTAssertEqual(found, [], "seed \(seed)")
            }
        }
    }

    /// B49. A name has three lines at most, then its middle is cut.
    func testB49ANameHasThreeLinesAtMost() throws {
        var report = ""
        for seed in [12028, 12847, 11796] as [UInt64] {
            try autoreleasepool {
                for fault in try BreakerFuzzTests.run(BreakerCase(seed: seed)) where fault.kind.contains("three lines") { report += "seed \(seed): \(fault.detail)\n" }
            }
        }
        XCTAssertEqual(report, "")
    }

    /// B48. However seldom the app has its turn, at rest the message field is in
    /// its bar and the terminal has its pane's size.
    func testB48TheFieldIsInItsBarHoweverBusyTheMacIs() throws {
        var report = ""
        for seed in [11741, 12390, 12949, 10441, 10641, 445, 12755] as [UInt64] { for turns in [0, 2, 3, 7] {
            try autoreleasepool {
                let found = try BreakerFuzzTests.run(BreakerCase(seed: seed), turns: turns)
                for fault in found where fault.kind.contains("field") || fault.kind.contains("terminal") { report += "seed \(seed), \(turns) turns: \(fault.kind): \(fault.detail)\n" }
            }
        } }
        XCTAssertEqual(report, "")
    }

    /// The seeds that found something, whole, so that a test can not miss what they did.
    func testTheSeedsThatFoundSomething() throws {
        for seed in [1, 5, 31, 105, 106, 117, 160, 182, 189, 194, 249, 309, 335, 404, 412, 445, 469, 472, 10065, 11006, 12008, 12859, 12755, 11741, 10641, 12028, 12847, 11796, 278, 385, 357, 61, 371, 440,
            // B57 to B63, and one of each misreading the reader was mended for (0af97a61).
            965, 1450, 2008, 2618, 5220, 1715, 1803, 1839, 1852, 1857, 1858, 1862, 1865, 1804, 6685, 3060, 7224, 2146, 3411, 4520, 8097, 9681,
            1854, 2596, 2863, 4380, 8107, 8465, 7212, 576, 4214, 5105, 930, 7292, 1334, 3375,
            // And one of each misreading mended after the run on 346a4e43.
            118, 2191, 768, 5734, 5914, 3624, 6892, 1796] as [UInt64] {
            try autoreleasepool {
                XCTAssertEqual(try BreakerFuzzTests.run(BreakerCase(seed: seed)), [], "seed \(seed)")
            }
        }
    }

    /// B38. No way of AppKit leads to a window under its least size: not a person's
    /// hand, not a frame kept from before, not a smaller screen.
    func testB38TheWindowIsNeverUnderItsLeastSize() throws {
        for scale in [0.8, 1, 1.3, 1.6, 2] as [CGFloat] {
            let least = WindowLayout.least(scale)
            let window = MainWindow(
                contentRect: NSRect(x: 100, y: 100, width: 1200, height: 800), styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            window.fitText(scale)
            XCTAssertEqual(window.minSize, least)
            // A frame kept from a run with smaller text.
            window.setFrame(from: "100 100 300 200 0 0 1728 1080 ")
            XCTAssertGreaterThanOrEqual(window.frame.width, least.width - 0.5, "a kept frame, text \(scale): \(window.frame)")
            XCTAssertGreaterThanOrEqual(window.frame.height, least.height - 0.5, "a kept frame, text \(scale): \(window.frame)")
        }
        // A display that is gone, and any frame there can be: what comes back is a
        // whole window, on the screen that is there.
        var random = Seeded(38)
        for _ in 0..<20_000 {
            let screen = random.pick([NSRect(x: 0, y: 0, width: 1728, height: 1079), NSRect(x: -1440, y: 300, width: 1440, height: 875), NSRect(x: 0, y: 0, width: 1024, height: 743), NSRect(x: 0, y: 80, width: 1080, height: 1800)])
            let frame = NSRect(
                x: CGFloat(random.below(16_000)) - 8000, y: CGFloat(random.below(12_000)) - 6000, width: CGFloat(1 + random.below(6000)), height: CGFloat(1 + random.below(4000)))
            let least = WindowLayout.least(random.pick([0.8, 1, 1.6, 2]))
            let back = MainWindow.frame(frame, on: screen, least: least)
            XCTAssertTrue([back.minX, back.minY, back.width, back.height].allSatisfy(\.isFinite), "\(frame) on \(screen): \(back)")
            XCTAssertGreaterThanOrEqual(back.width, least.width - 0.5, "\(frame) on \(screen): \(back)")
            XCTAssertGreaterThanOrEqual(back.height, least.height - 0.5, "\(frame) on \(screen): \(back)")
            XCTAssertTrue(screen.insetBy(dx: -0.5, dy: -0.5).contains(back), "\(frame) on \(screen): \(back)")
        }
    }
}
