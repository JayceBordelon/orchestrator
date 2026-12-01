import AppKit
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// One test for each finding that was still open, by its number in BUGS.md.
@MainActor
final class OpenFindingsTests: XCTestCase {
    /// B46. A long paste while a question stands: the field has its height at once,
    /// so what stands over it gives way at once too, in every frame.
    func testB46APasteUnderAQuestionLeavesTheWindowItsHalf() throws {
        for (size, scale) in [
            (CGSize(width: 900, height: 600), 1), (CGSize(width: 1440, height: 900), 1), (CGSize(width: 900, height: 600), 1.6),
            (CGSize(width: 1180, height: 640), 1.3), (CGSize(width: 700, height: 560), 1),
        ] as [(CGSize, CGFloat)] {
            let rig = try BreakerRig(size: size, scale: scale, dark: true, moves: true)
            defer { rig.close() }
            var world = BreakerWorld()
            for (name, prompt) in BreakerSceneTests.day.prefix(3) { world.apply(.join(name, prompt)) }
            world.apply(.ask(0, BreakerSceneTests.twelve, BreakerSceneTests.options))
            for index in 0..<3 { rig.model.outbox.append("Then run step \(index) and tell me what came of it.") }
            rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .working)
            rig.turn(4)
            for _ in 0..<80 { _ = rig.frame(0.05) }
            rig.turn(3)
            rig.model.messageText?.put(String(repeating: "And then look at every file that was changed. ", count: 60), replacing: true)
            var most: CGFloat = 0, at = 0
            for step in 0..<240 {
                if step % 4 == 0 { rig.turn(1) }
                if rig.stage.frames.bar.height > most { (most, at) = (rig.stage.frames.bar.height, step) }
                _ = rig.frame()
            }
            XCTAssertLessThanOrEqual(most, size.height * 0.5, "\(size), text \(scale): the bar is \(Int(most)) of \(Int(size.height)) at frame \(at)")
        }
    }

    /// B48. Also while what stands over it comes and goes, the field is in its bar
    /// and on the window, in every frame, however many frames are dropped.
    func testB48TheFieldIsInItsBarWhileItMoves() throws {
        for (size, scale) in [
            (CGSize(width: 1440, height: 900), 1), (CGSize(width: 900, height: 480), 0.85), (CGSize(width: 1368, height: 810), 1.6),
        ] as [(CGSize, CGFloat)] { for dropped in [0, 1, 5] {
            let rig = try BreakerRig(size: size, scale: scale, dark: true, moves: true)
            defer { rig.close() }
            var world = BreakerWorld()
            for (name, prompt) in BreakerSceneTests.day.prefix(3) { world.apply(.join(name, prompt)) }
            func show() { rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .working) }
            show()
            rig.turn(4)
            for _ in 0..<80 { _ = rig.frame(0.05) }
            var worst: CGFloat = 0, what = ""
            func watch(_ name: String) {
                for step in 0..<120 {
                    rig.turn(1)
                    let scroll = rig.model.messageText!.enclosingScrollView!
                    let box = scroll.convert(scroll.bounds, to: rig.stage), bar = rig.stage.frames.bar
                    let off = max(box.maxY - bar.maxY, bar.minY - box.minY, 0)
                    if off > worst { (worst, what) = (off, "\(name), frame \(step), field \(box) bar \(bar)") }
                    _ = rig.frame(Double(dropped + 1) / 120)
                }
            }
            for index in 0..<3 { rig.model.outbox.append("Then run step \(index) and tell me what came of it.") }
            watch("a queue comes")
            world.apply(.ask(0, BreakerSceneTests.twelve, BreakerSceneTests.options))
            show()
            watch("one asks")
            rig.model.outbox = []
            watch("the queue goes")
            XCTAssertLessThanOrEqual(worst, 0.5, "\(size), text \(scale), \(dropped) dropped: \(what)")
            for _ in 0..<200 { rig.turn(1); if !rig.frame(0.05) { break } }
            rig.turn(3)
            XCTAssertEqual(Oracles.pane(rig, hasContent: true) + Oracles.field(rig), [], "\(size), text \(scale), \(dropped) dropped, at rest")
        } }
    }

    /// B47. Every ink of Settings on the ground that is worst for it: the brightest
    /// in the dark look and the darkest in the light one, over every size a window
    /// can have and wherever the lights drift. By the renderer's pixels, 4.5 each.
    func testB47TheInksOfSettingsOnTheirWorstGround() throws {
        let renderer = try XCTUnwrap(BreakerRig.renderer)
        typealias Tone = SIMD3<Double>
        func lum(_ c: Tone) -> Double { Pixels.luminance((c.x, c.y, c.z, 1)) }
        func ratio(_ a: Tone, _ b: Tone) -> Double { (max(lum(a), lum(b)) + 0.05) / (min(lum(a), lum(b)) + 0.05) }
        func over(_ under: Tone, _ color: Tone, _ a: Double) -> Tone { color * a + under * (1 - a) }
        func tone(_ color: NSColor, _ dark: Bool) -> (Tone, Double) {
            var found = color
            NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance { found = color.usingColorSpace(.sRGB)! }
            return (Tone(Double(found.redComponent), Double(found.greenComponent), Double(found.blueComponent)), Double(found.alphaComponent))
        }
        var worst: [String: (ratio: Double, at: String)] = [:]
        let widths: [CGFloat] = [440, 480, 667, 900, 1402, 1728, 2560, 5120], heights: [CGFloat] = [330, 520, 640, 900, 1595, 2459, 2880]
        for dark in [true, false] { for width in widths { for height in heights { for (scale, drift) in [(1, 0), (0.8, 3.1), (2, 9.4)] as [(CGFloat, Double)] {
            let size = CGSize(width: width, height: height)
            let layout = SettingsLayout(size: size, scale: scale)
            guard layout.panel.width > 40, layout.panel.height > 40 else { continue }
            // A fourth of the points shows a field of light whole.
            let part = SettingsWorld.part(layout.panel, dark: dark, solid: false)
            let found = try XCTUnwrap(renderer.image([part], .init(size: size, scale: 0.25, dark: dark, drift: drift)))
            // Its bytes are in another order than `Pixels` reads.
            let plain = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: found.width, pixelsHigh: found.height, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            try XCTUnwrap(NSGraphicsContext(bitmapImageRep: plain)).cgContext.draw(found, in: CGRect(x: 0, y: 0, width: found.width, height: found.height))
            let pixels = Pixels(plain, 0.25)
            func extreme(_ box: CGRect) -> Tone? {
                var best: Tone?
                for y in stride(from: Int(box.minY / 4) + 1, to: min(Int(box.maxY / 4) - 1, pixels.height), by: 2) {
                    for x in stride(from: Int(box.minX / 4) + 1, to: min(Int(box.maxX / 4) - 1, pixels.width), by: 2) {
                        let c = pixels.at(x, y), t = Tone(c.r, c.g, c.b)
                        if best == nil || (dark ? lum(t) > lum(best!) : lum(t) < lum(best!)) { best = t }
                    }
                }
                return best
            }
            func judge(_ ground: Tone, _ place: String, _ inks: [(String, NSColor)]) {
                for (name, ink) in inks {
                    let r = ratio(tone(ink, dark).0, ground), key = "\(dark ? "dark" : "light") \(name) on \(place)"
                    if r < (worst[key]?.ratio ?? .infinity) { worst[key] = (r, "\(Int(width))x\(Int(height)) text \(scale) drift \(drift)") }
                }
            }
            let text = ("text", Theme.textNS), muted = ("muted", Theme.mutedNS), warm = ("warm", Theme.warmNS), accent = ("accent", Theme.tealNS), working = ("working", Theme.workingNS)
            let white = Tone(1, 1, 1), mark = tone(Theme.textNS, dark).0
            let inner = layout.panel.insetBy(dx: 12, dy: 12)
            if let panel = extreme(inner) {
                judge(panel, "panel", [text, muted, warm, accent])
                judge(over(panel, mark, 0.09), "a chip that is on", [text])
                judge(over(panel, white, 0.08), "card", [text, muted, warm, accent, working])
                judge(over(over(panel, white, 0.08), white, 0.08), "a button on a card", [text, muted])
            }
            if !layout.isNarrow, let side = extreme(CGRect(x: layout.edge, y: layout.panel.minY, width: layout.side, height: layout.panel.height)) {
                judge(side, "side", [text, muted])
                judge(over(side, mark, 0.09), "the page that is on", [text])
            }
        } } } }
        let report = worst.sorted { $0.value.ratio < $1.value.ratio }.map { String(format: "%.2f %@, %@", $0.value.ratio, $0.key, $0.value.at) }
        print("b47:\n" + report.joined(separator: "\n"))
        XCTAssertGreaterThan(worst.count, 20, "nothing was judged")
        for (key, found) in worst where found.ratio < 4.6 { XCTFail(String(format: "%.2f %@, %@", found.ratio, key, found.at)) }
    }

    /// B50. What nobody known did stands over everything else until it is closed by
    /// hand, one at a time with how many more there are, and a long one keeps its button.
    func testB50TheUnknownOneIsOnTopUntilItIsClosed() throws {
        func entry(_ seq: UInt64, _ source: String?, by: String? = nil, kind: String = "answered", text: String = "2\n ❯ 1. Yes\n   2. No") throws -> JournalEntry {
            var object: [String: Any] = ["seq": seq, "at_ms": 1, "kind": kind, "pane_id": "w1:p2", "text": text]
            object["source"] = source
            object["by"] = by
            return try JSONDecoder().decode(JournalEntry.self, from: JSONSerialization.data(withJSONObject: object))
        }
        for (size, scale) in [(CGSize(width: 1440, height: 900), 1), (CGSize(width: 900, height: 600), 1), (CGSize(width: 900, height: 600), 1.6)] as [(CGSize, CGFloat)] { for dark in [true, false] {
            let rig = try BreakerRig(size: size, scale: scale, dark: dark, moves: false)
            defer { rig.close() }
            var world = BreakerWorld()
            for (name, prompt) in BreakerSceneTests.day.prefix(3) { world.apply(.join(name, prompt)) }
            rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .idle)
            rig.turn(5)
            func read() throws -> String {
                rig.turn(8)
                let lines = try BreakerEye.lines(XCTUnwrap(BreakerEye.ink(rig.root, dark: dark)), dark: dark, keepsCut: true).map(\.text)
                // A button stands beside the first line of its sentence, so it is read last.
                let isBeside = { (line: String) in line.hasPrefix("Dismiss") || line.hasPrefix("and ") && line.hasSuffix("more") }
                return (lines.filter { !isBeside($0) } + lines.filter(isBeside)).joined(separator: " ")
            }
            func has(_ want: String, _ what: String) throws {
                let all = try read()
                XCTAssertGreaterThanOrEqual(BreakerReader.share(of: want, in: all), 0.8, "\(size), text \(scale), \(dark ? "dark" : "light"), \(what): no '\(want)' in \(all.prefix(500))")
            }
            let store = rig.model.store
            store.onTraffic([try entry(1, "unknown", by: "first (pid 811)")])
            store.onTraffic([try entry(2, "unknown", by: "second (pid 812)")])
            // Neither the orchestrator nor an agent that stands still pushes it away.
            for seq in 3...8 as ClosedRange<UInt64> {
                store.onTraffic([try entry(seq, "orchestrator")])
                store.onTraffic([try entry(seq + 20, nil, kind: "stands", text: "It waits for a limit.")])
            }
            XCTAssertEqual(rig.model.held.first?.id, 2)
            try has("It came from second", "two unknown")
            try has("and 7 more", "two unknown and six that stand")
            rig.model.dismissPassed(2)
            try has("It came from first", "one closed")
            rig.model.dismissPassed(1)
            try has("does not go on", "both closed")
            XCTAssertEqual(rig.model.held.filter(\.isForeign).count, 0)
            store.onTraffic([try entry(40, "unknown", by: String(repeating: "a very long name of who it was ", count: 40))])
            try has("Something else answered", "a long one")
            try has("and 6 more", "a long one")
            try has("Dismiss", "a long one")
            XCTAssertGreaterThan(rig.stage.frames.pane.height, 100)
        } }
    }

    /// B44. A note that is too long ends where a sentence or a clause does, also a
    /// Japanese one in the middle of a run without spaces, and not at some word past it.
    func testB44ANoteEndsAtAJapaneseSentenceToo() {
        let japanese = "すべてのテストが成功しました。次はドキュメントを更新します。"
        let note = "Implementing the authentication middleware x claude-opus-5-5 \(japanese) shipped I rewrote `TerminalHost.layout` in desktop/Sources/OrchestratorUI/TerminalHost.swift:355 and reran the gate, everything passes now."
        func plain(_ text: String) -> String { text.filter { !$0.isWhitespace } }
        for scale in [1, 1.6] as [CGFloat] { for room in [96, 150, 296] as [CGFloat] {
            var seen = 0
            for most in 1...14 {
                let found = Lines.layout(note, style: .small, scale: scale, room: room, most: most)
                let shown = plain(found.lines.joined())
                XCTAssertLessThanOrEqual(found.lines.count, most)
                guard shown != plain(note) else { continue }
                let first = plain("Implementing the authentication middleware x claude-opus-5-5 すべてのテストが成功しました。")
                if shown.count >= first.count {
                    XCTAssertTrue(shown.last == "。" || shown.last == ",", "\(most) lines in \(room), text \(scale): '\(shown.suffix(30))'")
                    seen += 1
                }
            }
            XCTAssertGreaterThan(seen, 0, "nothing past the first sentence at \(room), text \(scale)")
        } }
        // What is taken from the screen keeps its own spaces.
        XCTAssertEqual(OrchestratorCore.Text.sentencePrefixes(japanese), ["すべてのテストが成功しました。", japanese])
        XCTAssertEqual(OrchestratorCore.Text.sentencePrefixes("はい。 次へ"), ["はい。", "はい。 次へ"])
        XCTAssertEqual(OrchestratorCore.Text.sentencePrefixes("彼は「はい。」と言った。次"), ["彼は「はい。」", "彼は「はい。」と言った。", "彼は「はい。」と言った。次"])
        XCTAssertEqual(OrchestratorCore.Text.sentencePrefixes("Done. Two of 4.060 failed! Why?"), ["Done.", "Done. Two of 4.060 failed!", "Done. Two of 4.060 failed! Why?"])
        XCTAssertEqual(OrchestratorCore.Text.clausePrefixes("a, b: c.swift:35 d、e"), ["a,", "a, b:", "a, b: c.swift:35 d、", "a, b: c.swift:35 d、e"])
    }

    /// B49. A name stands on three lines at most, whatever it is made of, and then
    /// loses its middle.
    func testB49ANameHasThreeLinesAtMost() {
        var shortened = 0
        for name in [String(repeating: "W", count: 30), String(repeating: "日", count: 30), String(repeating: "long-name-", count: 5), String(repeating: "n", count: 60), "a b c d e f g h i j k l m n o p q r s t u v w x y z"] {
            for scale in [0.85, 1, 1.3, 1.6, 2] as [CGFloat] { for room in stride(from: CGFloat(64), through: 296, by: 8) {
                for lines in [1, 2, 3] as [CGFloat] {
                    let tall = lines * Lines.lineHeight(.title) * scale
                    let found = Lines.layout(name, style: .title, scale: scale, room: room, tall: tall)
                    XCTAssertLessThanOrEqual(found.lines.count, 3, "'\(name.prefix(12))' at \(room), text \(scale), \(Int(lines)) lines of height: \(found.lines)")
                    if found.lines.joined().contains("…") { shortened += 1 }
                }
            } }
        }
        XCTAssertGreaterThan(shortened, 20, "no name was long enough")
    }

    /// B52. Under a banner of nobody known the first one of the orchestrator has its
    /// Dismiss in sight, whole and as dark as any, at every size.
    func testB52TheFirstDismissIsInSight() throws {
        func entry(_ seq: UInt64, _ source: String, by: String? = nil) throws -> JournalEntry {
            var object: [String: Any] = ["seq": seq, "at_ms": 1, "kind": "answered", "pane_id": "w1:p2", "source": source]
            object["text"] = "2\n Do you want to proceed?\n ❯ 1. Yes\n   2. No, and tell Claude what to do differently\n\n Esc to cancel"
            object["by"] = by
            return try JSONDecoder().decode(JournalEntry.self, from: JSONSerialization.data(withJSONObject: object))
        }
        var report = ""
        for (size, scale) in [
            (CGSize(width: 1440, height: 900), 1), (CGSize(width: 900, height: 600), 1), (CGSize(width: 520, height: 800), 1.3), (CGSize(width: 520, height: 800), 1),
            (CGSize(width: 900, height: 600), 1.6), (CGSize(width: 700, height: 560), 1), (WindowLayout.least(1), 1), (WindowLayout.least(1.6), 1.6), (WindowLayout.least(2), 2),
        ] as [(CGSize, CGFloat)] { for dark in [true, false] { for crowd in [1, 5] as [UInt64] { try autoreleasepool {
            let rig = try BreakerRig(size: size, scale: scale, dark: dark, moves: false)
            defer { rig.close() }
            var world = BreakerWorld()
            for (name, prompt) in BreakerSceneTests.day.prefix(2) { world.apply(.join(name, prompt)) }
            rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .idle)
            rig.turn(5)
            rig.model.store.onTraffic([try entry(1, "unknown", by: "zsh (pid 812) of Terminal")])
            for seq in 2...(crowd + 1) { rig.model.store.onTraffic([try entry(seq, "orchestrator")]) }
            rig.turn(8)
            let lines = BreakerEye.lines(try XCTUnwrap(BreakerEye.ink(rig.root, dark: dark)), dark: dark, keepsCut: true)
            let picture = try rig.picture(2), pane = rig.stage.frames.pane
            if let out = ProcessInfo.processInfo.environment["BREAKER_OUT"], crowd == 5, dark { try MockupGateTests.write(picture, "\(out)/b52-\(Int(size.width))x\(Int(size.height)).png") }
            let found = lines.filter { BreakerReader.share(of: "Dismiss", in: $0.text) > 0.8 }
            let whole = found.filter { pane.contains($0.box) && (BreakerEye.ratio(picture, 2, $0.box.insetBy(dx: -1, dy: -2)) ?? 0) >= 4.14 }
            // Since B53 the orchestrator's are one line in a window under 400 pt.
            let isOne = size.height < 400 && crowd > 1
            if isOne, whole.count == 1, lines.contains(where: { BreakerReader.share(of: "Show", in: $0.text) > 0.8 && pane.contains($0.box) }) { return }
            if whole.count < 2 {
                report += "\(Int(size.width))x\(Int(size.height)) text \(scale) \(dark ? "dark" : "light"), \(crowd): \(whole.count) of \(found.map { "\(Int($0.box.minY)) to \(Int($0.box.maxY))" }), pane \(Int(pane.minY)) to \(Int(pane.maxY))\n"
            }
        } } } }
        XCTAssertEqual(report, "")
    }

    /// 91. What is shown larger, kept, or copied has no secret in it. A name is a key
    /// and is only drawn without.
    func testNoSecretIsShownOrKept() throws {
        let secret = "hunter2x!9Qz", key = "ghp_abcdEFGH0123ijklMNOP4567qrst"
        var world = BreakerWorld()
        world.apply(.join("token=\(secret)", "Log in with password: \(secret) and key \(key) please"))
        world.apply(.join("tests", "Run"))
        world.apply(.join("docs", "Write"))
        world.apply(.say(0, "I set the password: \(secret) and pushed."))
        world.apply(.idle(0))
        world.apply(.ask(1, ["May I run curl -H 'Authorization: Bearer \(key)' now?"], ["Yes, with token=\(secret)", "No"]))
        world.apply(.progress(2, 1, 3, "Sets API_KEY=\(secret)", 1))
        let rows = world.rows()
        XCTAssertEqual(rows.count, 3)
        var places: [(String, String)] = []
        for row in rows {
            let card = AgentCard(model: try BreakerRigless.model(), row: row, width: 330, scale: 1)
            places += [("task", row.task), ("prompt", row.prompt ?? ""), ("note", row.activity), ("question", "\(row.question as Any)"), ("progress", "\(row.progress as Any)"), ("name", row.shownName), ("hint", card.hint), ("spoken", card.spoken)]
        }
        XCTAssertTrue(rows.contains { $0.name == "token=\(secret)" }, "the name itself is a key")
        func entry(_ kind: String, _ text: String) throws -> JournalEntry {
            try JSONDecoder().decode(JournalEntry.self, from: JSONSerialization.data(withJSONObject: ["seq": 1, "at_ms": 1, "kind": kind, "pane_id": "w1:p2", "text": text, "source": "unknown", "by": "zsh token=\(secret)"] as [String: Any]))
        }
        for (kind, text) in [("answered", "1\n Set the password: \(secret)?\n ❯ 1. Yes, token=\(secret)\n   2. No\n\n Esc to cancel"), ("stands", "It waits, api_key=\(secret)"), ("attached", "opened password=\(secret)")] {
            places.append(("banner \(kind)", AppModel.told(try entry(kind, text), name: "secret=\(secret)").sentence))
        }
        places.append(("search", SearchView.built("line one\npassword: \(secret)\nkey \(key)").lines.joined(separator: "\n")))
        for word in [secret, key, String(key.dropFirst(4))] { XCTAssertEqual(SearchView.built("password: \(secret)\nkey \(key)").find(word).count, 0, "found out by searching") }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mask-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = Log(directory: folder)
        log.error("server start failed: token=\(secret)\nkey \(key)")
        log.flush()
        places.append(("log", try String(contentsOf: log.file, encoding: .utf8)))
        // A title is cut from what was said first, so it is masked before.
        let sessions = folder.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let filler = String(repeating: "and so on, ", count: 8)
        for (index, first) in ["Use ghp_abcdEFGH. 0123", "Please read \(filler) \(filler) then \(key) is the key", "password: \(secret). Log in!"].enumerated() {
            let line: [String: Any] = ["type": "user", "cwd": "/x", "message": ["content": first]]
            try JSONSerialization.data(withJSONObject: line).write(to: sessions.appendingPathComponent("s\(index).jsonl"))
        }
        let titles = Transcript.sessions(sessions).map(\.title)
        XCTAssertEqual(titles.count, 3)
        places += titles.map { ("title", $0) }
        let rig = try BreakerRig(size: CGSize(width: 1440, height: 900), scale: 1, dark: true, moves: false, screen: "\u{1b}[48;5;237m> my password: \(secret) here\u{1b}[K\u{1b}[0m\r\n⏺ ok\r\n")
        defer { rig.close() }
        rig.turn(5)
        places += rig.said.map { ("bubble", $0.text) }
        for (what, text) in places {
            for part in [secret, key, "hunter2x", "abcdEFGH0123ijkl"] { XCTAssertFalse(text.contains(part), "\(what): \(text)") }
        }
        XCTAssertTrue(places.contains { $0.1.contains("⟦secret") })
        XCTAssertTrue(places.contains { $0.0 == "bubble" }, "no bubble was drawn")
    }

    /// B53. In a window under 400 pt the orchestrator's answers are one line with their
    /// number, so where the unknown one came from can be read and the program has 80 pt.
    func testB53ALowWindowKeepsItsProgram() throws {
        func entry(_ seq: UInt64, _ source: String, by: String? = nil) throws -> JournalEntry {
            var object: [String: Any] = ["seq": seq, "at_ms": 1, "kind": "answered", "pane_id": "w1:p2", "source": source]
            object["text"] = "2\n Do you want to proceed?\n ❯ 1. Yes\n   2. No, and tell Claude what to do differently\n\n Esc to cancel"
            object["by"] = by
            return try JSONDecoder().decode(JournalEntry.self, from: JSONSerialization.data(withJSONObject: object))
        }
        var report = "", scrolled = 0
        for (size, scale) in [
            (WindowLayout.least(1), 1), (CGSize(width: 440, height: 345), 1), (CGSize(width: 560, height: 399), 1), (CGSize(width: 900, height: 380), 1),
            (WindowLayout.least(1.3), 1.3), (CGSize(width: 900, height: 390), 1.6), (WindowLayout.least(1.6), 1.6), (WindowLayout.least(2), 2),
        ] as [(CGSize, CGFloat)] { for dark in [true, false] { try autoreleasepool {
            let rig = try BreakerRig(size: CGSize(width: max(size.width, WindowLayout.least(scale).width), height: max(size.height, WindowLayout.least(scale).height)), scale: scale, dark: dark, moves: false)
            defer { rig.close() }
            var world = BreakerWorld()
            for (name, prompt) in BreakerSceneTests.day.prefix(2) { world.apply(.join(name, prompt)) }
            rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .idle)
            rig.turn(5)
            rig.model.store.onTraffic([try entry(1, "unknown", by: "zsh (pid 813) of Terminal")])
            for seq in 2...6 as ClosedRange<UInt64> { rig.model.store.onTraffic([try entry(seq, "orchestrator")]) }
            rig.turn(8)
            let name = "\(Int(rig.size.width))x\(Int(rig.size.height)) text \(scale) \(dark ? "dark" : "light")"
            let lines = BreakerEye.lines(try XCTUnwrap(BreakerEye.ink(rig.root, dark: dark)), dark: dark, keepsCut: true)
            let picture = try rig.picture(2), pane = rig.stage.frames.pane
            if let out = ProcessInfo.processInfo.environment["BREAKER_OUT"] { try MockupGateTests.write(picture, "\(out)/b53-\(Int(rig.size.width))-\(Int(rig.size.height))-\(Int(scale * 100))-\(dark ? "dark" : "light").png") }
            @MainActor func sees(_ want: String) -> Bool {
                lines.contains { BreakerReader.share(of: want, in: $0.text) > 0.8 && pane.contains($0.box) && (BreakerEye.ratio(picture, 2, $0.box.insetBy(dx: -1, dy: -2)) ?? 0) >= 4.14 }
            }
            // The words of one that stays are warm, on the ground of its banner.
            for line in lines where line.text.contains("desktop") || line.text.contains("Claude") || line.text.contains("Terminal") {
                let ratio = BreakerEye.ratio(picture, 2, line.box.insetBy(dx: -1, dy: -2)) ?? 0
                if pane.contains(line.box), ratio < 4.5 { report += "\(name): \(ratio) '\(line.text)'\n" }
            }
            for want in ["Dismiss", "Show", "5 answers"] where !sees(want) { report += "\(name): no '\(want)'\n" }
            // Where the banner has more than it shows, that goes out softly at its foot.
            let ink = try XCTUnwrap(BreakerEye.ink(rig.root, dark: dark))
            for scroll in MockupGateTests.findAll(NSScrollView.self, in: rig.root) as [NSScrollView] where !scroll.isHiddenOrHasHiddenAncestor {
                let box = scroll.convert(scroll.bounds, to: rig.stage)
                guard pane.contains(box), box.height < 140, (scroll.documentView?.frame.height ?? 0) > box.height + 2 else { continue }
                scrolled += 1
                // Letters over the ground of the banner, which has a strength of its own.
                func strongest(_ y: CGFloat) -> Double {
                    let row = (Int(box.minX * 2) + 2..<Int(box.maxX * 2) - 2).map { ink.at($0, Int(y * 2)).a }
                    return (row.max() ?? 0) - (row.min() ?? 0)
                }
                let foot = (1...3).map { strongest(box.maxY - CGFloat($0) * 0.5) }.max()!
                let whole = (0..<Int(box.height)).map { strongest(box.minY + CGFloat($0)) }.max()!
                if foot > 0.3 * whole { report += "\(name): cut hard at the banner's foot, \(foot) of \(whole)\n" }
            }
            // Larger text has its origin in the scroll of the banner.
            if scale <= 1, !sees("pid 813"), !sees("It came from zsh") { report += "\(name): where it came from can not be read\n" }
            let program = rig.terminal?.bounds.height ?? 0
            if program < 80 { report += "\(name): the program has \(Int(program)) pt\n" }
        } } }
        XCTAssertEqual(report, "")
        XCTAssertGreaterThan(scrolled, 2, "no banner scrolls at larger text, so nothing was tested")
    }

    /// 113. What the runtime says of staying awake is in History with its words, and a
    /// kind the app does not know shows its own name and its words, never another's.
    func testHistoryShowsKindsItDoesNotKnow() throws {
        func entry(_ seq: UInt64, _ kind: String, _ text: String?, pane: String? = "") throws -> JournalEntry {
            var object: [String: Any] = ["seq": seq, "at_ms": 1, "kind": kind]
            object["text"] = text
            object["pane_id"] = pane
            return try JSONDecoder().decode(JournalEntry.self, from: JSONSerialization.data(withJSONObject: object))
        }
        let awake = try entry(1, "awake", "the lid is held by tests. It could not be released: no permission.")
        let unknown = try entry(2, "moved_to_moon", "Two agents went. token=hunter2x!9Qz", pane: "w1:p2")
        let bare = try entry(3, "moved_to_moon", nil, pane: nil)
        let started = try entry(4, "started", nil, pane: "w1:p2")
        let server = try entry(6, "server", "A start went on without the lock, pid 4711 holds it.")
        XCTAssertEqual(server.kind, .server)
        XCTAssertEqual(awake.kind, .awake)
        XCTAssertEqual(unknown.kind, .other)
        XCTAssertEqual([awake, unknown, started].map(\.sentence), ["Staying awake", "moved to moon", "started"])
        XCTAssertEqual(HistoryView.story([awake, unknown, bare, started, server]).map(\.seq), [1, 2, 3, 6], "started is no news, the others are")
        // A newer kind is no end of work: an agent that died in the middle of it failed.
        let steps = [try entry(5, "working", nil, pane: "w1:p2"), unknown]
        XCTAssertEqual(RowBuilder.state(agent: nil, steps: steps), .failed)
        for dark in [true, false] {
            let rig = try BreakerRig(size: CGSize(width: 900, height: 640), scale: 1, dark: dark, moves: false)
            defer { rig.close() }
            var world = BreakerWorld()
            world.apply(.join("tests", "Run"))
            rig.model.store.show(phase: .live, rows: world.rows(), journal: [awake, unknown, bare, started, server], master: PictureTests.master, masterState: .idle)
            rig.model.showsHistory = true
            rig.turn(10)
            let all = BreakerEye.lines(try XCTUnwrap(BreakerEye.ink(rig.root, dark: dark)), dark: dark, keepsCut: true).map(\.text).joined(separator: " ")
            for want in ["Staying awake", "held by tests", "could not be released", "moved to moon", "Two agents went", "The runtime itself", "pid 4711 holds it"] {
                XCTAssertGreaterThanOrEqual(BreakerReader.share(of: want, in: all), 0.85, "'\(want)' in \(all.prefix(400))")
            }
            XCTAssertLessThan(BreakerReader.share(of: "hunter2x!9Qz", in: all), 0.8)
            XCTAssertLessThan(BreakerReader.share(of: "was started", in: all), 0.85)
        }
    }

    /// 114. A question is told once for each time an agent began to ask.
    func testAQuestionIsToldOnce() throws {
        let location = RuntimeLocation(directory: URL(fileURLWithPath: "/nonexistent"))
        let store = SessionStore(location: location, launcher: ServerLauncher(binary: nil))
        var told: [String] = []
        store.onNewQuestion = { told.append("\($0.paneID) \($0.seq)") }
        func snapshot(_ agents: [(String, String, UInt64)]) throws -> SessionSnapshot {
            let object: [String: Any] = [
                "version": "1", "protocol": 22, "workspaces": [["workspace_id": "w1"]], "tabs": [["tab_id": "w1:t1", "workspace_id": "w1"]],
                "panes": [["pane_id": "w1:p1", "terminal_id": "t", "workspace_id": "w1", "tab_id": "w1:t1", "agent_status": "idle", "revision": 1]],
                "agents": agents.map { ["pane_id": $0.0, "terminal_id": "t", "workspace_id": "w1", "tab_id": "w1:t1", "agent_status": $0.1, "state_change_seq": $0.2, "revision": 1, "launch_pending": false] as [String: Any] },
            ]
            return try JSONDecoder().decode(SessionSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
        }
        for _ in 0..<5 { store.announce(try snapshot([("w1:p2", "blocked", 7)])) }
        XCTAssertEqual(told, ["w1:p2 7"], "once, however often it is looked")
        store.announce(try snapshot([("w1:p2", "working", 8)]))
        XCTAssertEqual(told.count, 1)
        for _ in 0..<3 { store.announce(try snapshot([("w1:p2", "blocked", 9), ("w1:p3", "blocked", 2)])) }
        XCTAssertEqual(told, ["w1:p2 7", "w1:p2 9", "w1:p3 2"])
        // The orchestrator's own question is not told, it is there.
        store.announce(try snapshot([("w1:p1", "blocked", 3), ("w1:p2", "blocked", 9), ("w1:p3", "blocked", 2)]))
        XCTAssertEqual(told.count, 3)
    }

    /// 120. An agent that is gone in the middle of work failed, whatever was noted after
    /// that, and one whose work was finished did not.
    func testADiedAgentFailedWhateverCameAfter() throws {
        func entry(_ kind: String) throws -> JournalEntry {
            try JSONDecoder().decode(JournalEntry.self, from: JSONSerialization.data(withJSONObject: ["seq": 1, "at_ms": 1, "kind": kind, "pane_id": "w1:p2"] as [String: Any]))
        }
        // All there are, and one of a newer runtime.
        let all = JournalEntry.Kind.allCases.map(\.rawValue) + ["of_a_newer_runtime"]
        let says = ["working", "asked", "finished"]
        XCTAssertGreaterThan(all.count, 14)
        func state(_ kinds: [String]) throws -> RowState { RowBuilder.state(agent: nil, steps: try kinds.map(entry)) }
        for after in all {
            XCTAssertEqual(try state(["spawned", "prompted", "working", after]), after == "finished" ? .done : .failed, "working, then \(after)")
            XCTAssertEqual(try state(["working", "asked", after]), after == "finished" ? .done : .failed, "asked, then \(after)")
            XCTAssertEqual(try state(["working", "finished", after]), ["working", "asked"].contains(after) ? .failed : after == "prompted" ? .ended : .done, "finished, then \(after)")
            if !says.contains(after) { XCTAssertEqual(try state(["spawned", after]), after == "prompted" ? .ended : .done, "it never worked, \(after)") }
            // Two of them, as when it is read and told again.
            for second in all where !says.contains(after) && !says.contains(second) { XCTAssertEqual(try state(["working", after, second]), .failed, "working, \(after), \(second)") }
        }
        // One that is there and rests is done when it finished, also after it was read.
        func rests(_ kinds: [String]) throws -> RowState {
            let object: [String: Any] = ["pane_id": "w1:p2", "terminal_id": "t", "workspace_id": "w1", "tab_id": "w1:t1", "agent_status": "idle", "state_change_seq": 1, "revision": 1, "launch_pending": false]
            return RowBuilder.state(agent: try JSONDecoder().decode(AgentInfo.self, from: JSONSerialization.data(withJSONObject: object)), steps: try kinds.map(entry))
        }
        for after in all {
            let begins = ["working", "asked", "prompted", "answered", "spawned"].contains(after)
            XCTAssertEqual(try rests(["working", "finished", after]), begins ? .idle : .done, "rests, \(after)")
            XCTAssertEqual(try rests(["working", after]), after == "finished" ? .done : .idle, "rests, working, \(after)")
        }
    }

    /// 120. One that is gone and had not begun with the last message ended, in no color,
    /// and says so. One that was asked to leave is done.
    func testOneThatEndedBeforeItWorked() throws {
        func entry(_ seq: Int, _ kind: String, _ text: String? = nil) throws -> JournalEntry {
            var object: [String: Any] = ["seq": seq, "at_ms": seq, "kind": kind, "pane_id": "w1:p2"]
            object["text"] = text
            return try JSONDecoder().decode(JournalEntry.self, from: JSONSerialization.data(withJSONObject: object))
        }
        func row(_ text: String?, _ before: [String] = ["working", "finished"], _ after: [String] = []) throws -> AgentRow {
            var steps = try [entry(1, "spawned"), entry(2, "prompted", "Fix it")]
            for (index, kind) in before.enumerated() { steps.append(try entry(3 + index, kind)) }
            steps.append(try entry(20, "prompted", text))
            for (index, kind) in after.enumerated() { steps.append(try entry(21 + index, kind)) }
            let object: [String: Any] = [
                "version": "1", "protocol": 22, "workspaces": [["workspace_id": "w1"]], "agents": [],
                "tabs": [["tab_id": "w1:t1", "workspace_id": "w1"], ["tab_id": "w1:t2", "workspace_id": "w1"]],
                "panes": [("w1:p1", "w1:t1"), ("w1:p2", "w1:t2")].map { ["pane_id": $0.0, "terminal_id": "t", "workspace_id": "w1", "tab_id": $0.1, "agent_status": "unknown", "revision": 1] as [String: Any] },
            ]
            let snapshot = try JSONDecoder().decode(SessionSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
            return try XCTUnwrap(RowBuilder.rows(snapshot: snapshot, journal: steps, screens: ["w1:p2": "⏺ All is done.\n"], places: [:], firstSeen: [:], now: Date()).first)
        }
        for text in ["And now the docs", "exit the loop at 3", "/exit later", "/compact", "", nil] as [String?] {
            let found = try row(text)
            XCTAssertEqual(found.state, .ended, "\(text ?? "nil")")
            XCTAssertEqual(found.activity, "Ended before it worked on the last message.")
            XCTAssertEqual(AgentCardText.note(found, showsTask: true), "Ended before it worked on the last message.")
            XCTAssertEqual(found.word, "ended")
        }
        for text in ["/exit", " /exit\n", "/quit", "/EXIT", "exit", "quit", ":q", ":wq", "/logout"] {
            let found = try row(text)
            XCTAssertEqual(found.state, .done, text)
            XCTAssertEqual(found.activity, "All is done.", "its own last words stay")
        }
        XCTAssertEqual(try row("Go on", ["working"]).state, .failed, "it worked when it was told more")
        XCTAssertEqual(try row("Go on", ["working", "finished"], ["working"]).state, .failed, "it had begun")
        XCTAssertEqual(try row("Go on", ["working", "finished"], ["working", "finished"]).state, .done)
        XCTAssertEqual(try row("Go on", [], []).state, .ended, "it never worked at all")
        // Not green and not red.
        XCTAssertEqual(Theme.nsColor(.ended), Theme.nsColor(.idle))
        XCTAssertNotEqual(Theme.nsColor(.ended), Theme.nsColor(.done))
        XCTAssertNotEqual(Theme.nsColor(.ended), Theme.nsColor(.failed))
        XCTAssertEqual(RowState.allCases.max(), .ended, "it comes after all others")
    }

    /// 120. That the last message was not worked on can be read, whole, wherever cards show
    /// what they say, and under the pointer and for VoiceOver where they do not.
    func testTheNoteOfOneThatEndedCanBeRead() throws {
        let note = "Ended before it worked on the last message."
        var report = "", read = 0
        for (size, scale) in [(CGSize(width: 1440, height: 900), 1), (CGSize(width: 1180, height: 800), 1), (CGSize(width: 1440, height: 900), 1.3), (CGSize(width: 2560, height: 1440), 1.6), (CGSize(width: 900, height: 700), 1), (CGSize(width: 900, height: 480), 1)] as [(CGSize, CGFloat)] {
            for count in [1, 5, 10] { for dark in [true, false] { try autoreleasepool {
                let rig = try BreakerRig(size: size, scale: scale, dark: dark, moves: false)
                defer { rig.close() }
                var world = BreakerWorld()
                for index in 0..<count { world.apply(.join(index == 0 ? "tests" : "agent-\(index)", "Run the whole suite and fix what is red")) }
                world.apply(.end(0))
                rig.model.store.show(phase: .live, rows: world.rows(), journal: world.journal, master: PictureTests.master, masterState: .idle)
                rig.turn(6)
                let name = "\(Int(size.width))x\(Int(size.height)) text \(scale), \(count), \(dark ? "dark" : "light")"
                let row = try XCTUnwrap(rig.model.store.rows.first { $0.name == "tests" })
                XCTAssertEqual(row.state, .ended, name)
                guard let card = rig.cards.first(where: { $0.card.row.name == "tests" }) else { report += "\(name): no card\n"; return }
                if !card.card.hint.contains(note) || !card.card.spoken.contains(note) { report += "\(name): not under the pointer\n" }
                guard card.card.form == .cards, card.host.superview?.isHidden == false, card.frame.maxX <= rig.stage.frames.row.maxX + 1 else { return }
                read += 1
                let all = BreakerReader.lines(card, rig).joined(separator: " ")
                if BreakerReader.share(of: note, in: all) < 0.92 { report += "\(name): '\(all)'\n" }
                if let faint = Oracles.contrast(rig).first(where: { $0.kind.contains("ended") }) { report += "\(name): \(faint.detail)\n" }
            } } }
        }
        XCTAssertEqual(report, "")
        XCTAssertGreaterThan(read, 12, "cards that show a note")
    }
}

/// A model with no runtime.
@MainActor
enum BreakerRigless {
    static func model() throws -> AppModel {
        let location = RuntimeLocation(directory: URL(fileURLWithPath: "/nonexistent"))
        return AppModel(
            store: SessionStore(location: location, launcher: ServerLauncher(binary: nil)), pool: TerminalPool(location: location, metal: false),
            defaults: UserDefaults(suiteName: "breaker")!, messages: PictureTests.messages())
    }
}
