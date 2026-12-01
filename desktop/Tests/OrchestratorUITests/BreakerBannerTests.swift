import AppKit
import XCTest
@testable import OrchestratorCore
@testable import OrchestratorUI

/// What the app says over the orchestrator's pane of who answered for the person.
@MainActor
final class BreakerBannerTests: XCTestCase {
    private static let screen = " Do you want to proceed?\n ❯ 1. Yes\n   2. No, and tell Claude what to do differently\n\n Esc to cancel"

    private func entry(_ seq: UInt64, _ source: String?, by: String? = nil, kind: String = "answered", text: String? = nil, pane: String = "w1:p2") throws -> JournalEntry {
        var object: [String: Any] = ["seq": seq, "at_ms": 1, "kind": kind, "pane_id": pane, "text": text ?? ("2\n" + Self.screen)]
        object["source"] = source
        object["by"] = by
        return try JSONDecoder().decode(JournalEntry.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private static let sizes: [(CGSize, CGFloat)] = [
        (CGSize(width: 1440, height: 900), 1), (CGSize(width: 1440, height: 900), 1.6), (CGSize(width: 900, height: 600), 1), (CGSize(width: 520, height: 800), 1.3), (CGSize(width: 1480, height: 1440), 1),
    ]

    private func rig(_ size: CGSize, _ scale: CGFloat, _ dark: Bool) throws -> BreakerRig {
        let rig = try BreakerRig(size: size, scale: scale, dark: dark, moves: false)
        var world = BreakerWorld()
        for (name, prompt) in BreakerSceneTests.day { world.apply(.join(name, prompt)) }
        rig.model.store.show(phase: .live, rows: world.rows(), journal: world.journal, master: PictureTests.master, masterState: .idle)
        rig.turn(5)
        return rig
    }

    private func save(_ rig: BreakerRig, _ name: String) throws {
        guard let out = ProcessInfo.processInfo.environment["BREAKER_OUT"], let data = try rig.picture(1).representation(using: .png, properties: [:]) else { return }
        try data.write(to: URL(fileURLWithPath: "\(out)/banner-\(name).png"))
    }

    private func read(_ rig: BreakerRig) throws -> [String] {
        let pixels = try XCTUnwrap(BreakerEye.ink(rig.root, dark: rig.dark))
        // A sentence may be longer than a tile of what is read.
        let lines = BreakerEye.lines(pixels, dark: rig.dark, keepsCut: true).map(\.text)
        // A button stands beside the first line of its sentence, so it is read last.
        return lines.filter { !$0.hasPrefix("Dismiss") } + lines.filter { $0.hasPrefix("Dismiss") }
    }

    /// Each kind can be read, whole, in both looks.
    func testEachKindCanBeRead() throws {
        let cases: [(String, JournalEntry, [String])] = [
            ("orchestrator", try entry(1, "orchestrator"), ["The orchestrator answered", "Do you want to proceed"]),
            ("unknown", try entry(2, "unknown", by: "zsh (pid 812) of Terminal"), ["Something else answered", "pid 812"]),
            ("nobody", try entry(3, "unknown"), ["Something else answered", "does not know who"]),
            ("attached", try entry(4, "unknown", by: "zsh (pid 812)", kind: "attached", text: "took the terminal over"), ["Something unknown", "pid 812"]),
            ("stands", try entry(5, nil, kind: "stands", text: "It waits for a limit of its plan."), ["does not go on", "limit of its plan"]),
        ]
        var report = ""
        for (size, scale) in Self.sizes { for dark in [true, false] { for (name, entry, wants) in cases {
            try autoreleasepool {
                let rig = try self.rig(size, scale, dark)
                defer { rig.close() }
                rig.model.store.onTraffic([entry])
                rig.turn(8)
                try save(rig, "\(name)-\(Int(size.width))-\(Int(scale * 100))-\(dark ? "dark" : "light")")
                let all = try read(rig).joined(separator: " ")
                for want in wants + ["Dismiss"] where BreakerReader.share(of: want, in: all) < 0.8 {
                    report += "\(name) \(Int(size.width))x\(Int(size.height)) text \(scale) \(dark ? "dark" : "light"): '\(want)' can not be read\n"
                }
            }
        } } }
        XCTAssertEqual(report, "")
    }

    /// What is looked for is not found where it is not, or a missing button would pass.
    func testWhatIsLookedForIsNotFoundElsewhere() {
        let sentence = "Something else answered for desktop with 2, No, and tell Claude what to do differently. It asked: Do you want to proceed? It came from zsh (pid 813) of Terminal. The orchestrator answered desktop with 2."
        for wanted in ["Dismiss", "and 2 more", "and 1 more", "The runtime does not know who"] {
            XCTAssertLessThan(BreakerReader.share(of: wanted, in: sentence), 0.8, wanted)
        }
        XCTAssertGreaterThan(BreakerReader.share(of: "Dismiss", in: sentence + " Dismiss"), 0.8)
        XCTAssertGreaterThan(BreakerReader.share(of: "and 2 more", in: sentence + " and 2 more"), 0.8)
    }

    /// The least the window can be, and what a program has left of its pane.
    func testTheSmallestWindows() throws {
        var report = ""
        for (size, scale) in [(CGSize(width: 440, height: 345), 1), (CGSize(width: 500, height: 420), 1), (CGSize(width: 900, height: 480), 1.6), (CGSize(width: 700, height: 600), 2)] as [(CGSize, CGFloat)] { for dark in [true, false] { for crowd in [false, true] {
            try autoreleasepool {
                let least = LayoutProposal.least(scale)
                let rig = try self.rig(CGSize(width: max(size.width, least.width), height: max(size.height, least.height)), scale, dark)
                defer { rig.close() }
                rig.model.store.onTraffic([try entry(1, "unknown", by: "zsh (pid 813) of Terminal")])
                if crowd { for seq in 4...8 as ClosedRange<UInt64> { rig.model.store.onTraffic([try entry(seq, "orchestrator")]) } }
                rig.turn(8)
                let name = "\(Int(rig.size.width))x\(Int(rig.size.height)) text \(scale) \(dark ? "dark" : "light")\(crowd ? " crowd" : "")"
                try save(rig, "small-\(crowd ? "crowd-" : "")\(Int(rig.size.width))-\(Int(rig.size.height))-\(Int(scale * 100))-\(dark ? "dark" : "light")")
                let all = try read(rig).joined(separator: " ")
                if BreakerReader.share(of: "Something else answered", in: all) < 0.8 { report += "\(name): not in sight\n" }
                if BreakerReader.share(of: "Dismiss", in: all) < 0.8 { report += "\(name): no Dismiss\n" }
                for fault in Oracles.drawn(rig) + Oracles.places(rig) where fault.kind != "pane under 100 pt" { report += "\(name): \(fault.kind) \(fault.detail)\n" }
            }
        } } }
        XCTAssertEqual(report, "")
    }

    /// Several answers of nobody known: one in sight, the number of the others in
    /// words, and a way to close each. The same after one of the orchestrator's.
    func testSeveralOfNobodyKnownCanAllBeClosed() throws {
        var report = ""
        for (size, scale) in Self.sizes { for dark in [true, false] { for crowd in [false, true] {
            try autoreleasepool {
                let rig = try self.rig(size, scale, dark)
                defer { rig.close() }
                for seq in 1...3 as ClosedRange<UInt64> { rig.model.store.onTraffic([try entry(seq, "unknown", by: "zsh (pid 81\(seq)) of Terminal")]) }
                if crowd { for seq in 4...8 as ClosedRange<UInt64> { rig.model.store.onTraffic([try entry(seq, "orchestrator")]) } }
                let name = "\(Int(size.width))x\(Int(size.height)) text \(scale) \(dark ? "dark" : "light")\(crowd ? " crowd" : "")"
                for left in [2, 1, 0] {
                    rig.turn(8)
                    try save(rig, "several-\(left)-\(crowd ? "crowd-" : "")\(Int(size.width))-\(Int(scale * 100))-\(dark ? "dark" : "light")")
                    let all = try read(rig).joined(separator: " ")
                    if BreakerReader.share(of: "Something else answered", in: all) < 0.8 { report += "\(name), \(left) more: not in sight\n" }
                    if left > 0, BreakerReader.share(of: "and \(left) more", in: all) < 0.8 { report += "\(name): 'and \(left) more' can not be read\n" }
                    if BreakerReader.share(of: "Dismiss", in: all) < 0.8 { report += "\(name), \(left) more: no Dismiss\n" }
                    // Its button is inside the pane and is the one that closes it.
                    let id = rig.model.passed.first { $0.stays }?.id
                    XCTAssertNotNil(id)
                    if let id { rig.model.dismissPassed(id) }
                }
                rig.turn(8)
                if rig.model.passed.contains(where: \.stays) { report += "\(name): one can not be closed\n" }
            }
        } } }
        XCTAssertEqual(report, "")
    }

    /// What scrolls goes out softly at the foot, as in Settings.
    func testACrowdIsNotSlicedAtTheFoot() throws {
        var report = ""
        for dark in [true, false] {
            let rig = try self.rig(CGSize(width: 1440, height: 900), 1, dark)
            defer { rig.close() }
            for seq in 1...6 as ClosedRange<UInt64> { rig.model.store.onTraffic([try entry(seq, "orchestrator")]) }
            rig.turn(8)
            // The rows of the pane with letters in them, from the top. A row that ends
            // is either the end of a line or a slice: after a slice the letters of
            // the last row are as many as in the middle of a line.
            let picture = try rig.picture(2), left = Int(rig.stage.frames.pane.minX * 2) + 60
            let top = Int(rig.stage.frames.pane.minY * 2) + 2
            func strong(_ y: Int) -> Int {
                var count = 0, tones: [Double] = []
                for x in left..<left + 700 {
                    let c = picture.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                    tones.append(Pixels.luminance((Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent), 1)))
                }
                let ground = tones.sorted()[tones.count / 2]
                for tone in tones where (max(tone, ground) + 0.05) / (min(tone, ground) + 0.05) > 3 { count += 1 }
                return count
            }
            let rows = (top..<top + 300).map(strong)
            // The lowest row with letters, and how many rows before it had some.
            guard let last = rows.lastIndex(where: { $0 > 0 }) else { report += "nothing can be read\n"; continue }
            // Right of the letters, which would be taken for the ground. A whole banner has its ground for eight points under its letters. A slice
            // ends it right there, in one row. A soft end has no such row.
            func ground(_ y: Int) -> Double {
                let tones = (left + 1700..<left + 1800).map { x -> Double in
                    let c = picture.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                    return Pixels.luminance((Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent), 1))
                }.sorted()
                return tones[50]
            }
            let steps = (0..<10).map { (row: $0, step: abs(ground(top + last + $0) - ground(top + last + $0 + 1)) / ground(top + last + $0)) }
            let most = steps.max { $0.step < $1.step }!
            print("slice: \(dark ? "dark" : "light") last row \(last), the ground steps by \(Int(most.step * 1000)) thousandths \(most.row) rows under it")
            // 42 percent without the fade, 3.5 with it: ten is far from both.
            if most.step > 0.10 { report += "\(dark ? "dark" : "light"): the ground ends \(most.row) rows under the letters, by \(Int(most.step * 100)) percent\n" }
        }
        XCTAssertEqual(report, "")
    }

    /// An answer of nobody known is in sight however many the orchestrator gives
    /// after it.
    func testTheForeignOneStaysInSight() throws {
        var report = ""
        for (size, scale) in Self.sizes { for dark in [true, false] {
            try autoreleasepool {
                let rig = try self.rig(size, scale, dark)
                defer { rig.close() }
                rig.model.store.onTraffic([try entry(1, "unknown", by: "zsh (pid 812) of Terminal")])
                for seq in 2...6 as ClosedRange<UInt64> { rig.model.store.onTraffic([try entry(seq, "orchestrator")]) }
                rig.turn(8)
                try save(rig, "crowd-\(Int(size.width))-\(Int(scale * 100))-\(dark ? "dark" : "light")")
                if BreakerReader.share(of: "Something else answered", in: try read(rig).joined(separator: " ")) < 0.8 {
                    report += "\(Int(size.width))x\(Int(size.height)) text \(scale) \(dark ? "dark" : "light")\n"
                }
            }
        } }
        XCTAssertEqual(report, "", "what nobody known answered is out of sight")
    }
}
