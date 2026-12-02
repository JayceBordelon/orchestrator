import AppKit
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Seeded sessions through the real views, with oracles on every frame.
///   BREAKER_SEEDS=0-499       which seeds, a few by default
///   BREAKER_SHRINK=1          makes the first case of each kind as small as it goes
///   BREAKER_LIGHT=1           on slow cores, what an event costs is not checked
///   BREAKER_OUT=dir           failures as text, and a picture of each kind
@MainActor
final class BreakerFuzzTests: XCTestCase {
    static let environment = ProcessInfo.processInfo.environment

    /// Which edge of the pane jumps between two frames, over 7 pt.
    static func jumps(_ from: CGRect, _ to: CGRect) -> String? {
        if abs(to.minY - from.minY) > 7 { return "top" }
        return abs(to.maxY - from.maxY) > 7 ? "foot" : nil
    }

    /// Runs one case. `only` stops at the first fault of that kind.
    static func run(_ item: BreakerCase, only: String? = nil, turns: Int = 1, plant: ((BreakerRig, String) -> Void)? = nil, look: (BreakerRig, Violation) -> Void = { _, _ in }) throws -> [Violation] {
        var out: [Violation] = []
        let rig = try BreakerRig(
            size: CGSize(width: item.width, height: item.height), scale: item.scale, dark: item.dark, moves: item.moves,
            solid: item.solid, moreContrast: item.moreContrast, screen: "⏺ I will split this in ten.\n")
        defer { rig.close() }
        var world = BreakerWorld(), printed = true
        // A resize explains what moves until the window has come to rest.
        var stillMoves = false
        func report(_ found: [Violation]) -> Bool {
            for fault in found where !out.contains(where: { $0.kind == fault.kind }) {
                out.append(fault)
                look(rig, fault)
            }
            return only.map { kind in out.contains { $0.kind == kind } } ?? false
        }
        func show() {
            let rows = world.rows()
            let store = rig.model.store
            store.show(
                phase: store.phase, rows: rows, journal: world.journal, master: PictureTests.master, masterState: store.masterState)
        }
        for event in item.events {
            world.apply(event)
            let store = rig.model.store
            var explained = stillMoves
            let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            switch event {
            case let .resize(width, height):
                explained = true
                rig.resize(CGSize(width: width, height: height))
            case let .prints(text):
                rig.terminal?.show(Data(text.replacingOccurrences(of: "\n", with: "\r\n").utf8))
                printed = printed || !text.isEmpty
            case let .draft(text):
                // The field is as tall as its text at once, as a paste asks for.
                explained = true
                rig.model.messageText?.put(text, replacing: true)
                // Its height comes a few turns later.
                rig.turn(turns == 1 ? 5 : turns)
            case let .queue(text): rig.model.outbox.append(text)
            case let .notice(text): rig.model.notice = text
            case let .masterState(state):
                store.show(phase: store.phase, rows: store.rows, journal: store.journal, master: PictureTests.master, masterState: state)
            case .reconnecting:
                store.show(phase: .reconnecting(since: PictureTests.now), rows: store.rows, journal: store.journal, master: PictureTests.master, masterState: store.masterState)
            case .live:
                store.show(phase: .live, rows: store.rows, journal: store.journal, master: PictureTests.master, masterState: store.masterState)
            case let .open(index): if !store.rows.isEmpty { rig.model.select(store.rows[index % store.rows.count].id) }
            case .closeAll: rig.model.closeAll()
            case .history: rig.model.showsHistory = true
            case .palette: rig.model.paletteShown = true
            case let .flip(index):
                for _ in 0..<20 {
                    world.apply(.flip(index))
                    show()
                    _ = rig.frame(0.05)
                    if report(Oracles.places(rig)) { return out }
                }
            default: show()
            }
            plant?(rig, "event")
            let cost = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e6
            if case .flip = event {} else if case .draft = event {} else if case .prints = event {} else if case .resize = event {} else if cost > 250, environment["BREAKER_LIGHT"] != "1" {
                if report([Violation(kind: "an event costs over 250 ms", detail: "\(Int(cost)) ms, \(String(describing: event).prefix(80))")]) { return out }
            }
            // Every frame of what follows, until it rests.
            var last = Dictionary(rig.cards.map { ($0.id, $0.frame) }) { a, _ in a }
            var lastPane = rig.stage.frames.pane
            // How often the app has its turn between two things that happen. On a busy
            // Mac that is seldom, and what it was told late must not stay.
            rig.turn(turns)
            let fine = item.seed % 4 == 0 || only != nil ? 60 : 10
            for step in 0..<(item.moves ? fine + 40 : 1) {
                let isFine = step < fine
                let moves = rig.frame(isFine ? 1.0 / 120 : 0.05)
                plant?(rig, "frame \(step)")
                let frames = rig.cards
                if isFine, !explained {
                    for card in frames where card.frame.width > 1 && card.frame.midX > rig.stage.frames.row.minX && card.frame.midX < rig.stage.frames.row.maxX {
                        guard let before = last[card.id] else { continue }
                        let jump = max(abs(before.minX - card.frame.minX), abs(before.width - card.frame.width), abs(before.minY - card.frame.minY))
                        if item.moves, jump > max(7, rig.size.width > 2300 ? rig.size.width * 0.003 : 7) {
                            if report([Violation(kind: "card jumps over 7 pt in a frame", detail: "\(card.id) \(before) to \(card.frame), frame \(step) after \(String(describing: event).prefix(60))")]) { return out }
                        }
                    }
                    let pane = rig.stage.frames.pane
                    if item.moves, let edge = Self.jumps(lastPane, pane) {
                        if report([Violation(kind: "the \(edge) of the pane jumps over 7 pt in a frame", detail: "\(lastPane) to \(pane), frame \(step) after \(String(describing: event).prefix(60))")]) { return out }
                    }
                }
                last = Dictionary(frames.map { ($0.id, $0.frame) }) { a, _ in a }
                lastPane = rig.stage.frames.pane
                if step % 3 == 0, report(Oracles.places(rig) + Oracles.inside(rig)) { return out }
                if !moves, step > 2 { explained = false; break }
            }
            stillMoves = explained
        }
        rig.turn(3)
        // Ten seconds are more than any motion takes.
        var left = 200
        while item.moves, left > 0 {
            plant?(rig, "rest")
            guard rig.frame(0.05) else { break }
            left -= 1
        }
        if left == 0, report([Violation(kind: "never comes to rest", detail: "ten seconds after the last event")]) { return out }
        rig.turn(2)
        if report(Oracles.places(rig)) { return out }
        if report(Oracles.words(rig)) { return out }
        if report(Oracles.inSight(rig)) { return out }
        if report(Oracles.shortened(rig)) { return out }
        if report(Oracles.lastLine(rig)) { return out }
        if report(Oracles.inside(rig)) { return out }
        if report(Oracles.askedElsewhere(rig)) { return out }
        if report(Oracles.form(rig)) { return out }
        if rig.cards.count <= 12 || item.seed % 10 == 0 || only?.hasPrefix("read:") == true, report(BreakerReader.check(rig)) { return out }
        if report(Oracles.field(rig)) { return out }
        if report(Oracles.pane(rig, hasContent: printed)) { return out }
        if report(Oracles.said(rig)) { return out }
        if report(Oracles.notes(rig, world)) { return out }
        if report(Oracles.cardInk(rig)) { return out }
        if item.seed % 4 == 0 || only != nil, report(Oracles.contrast(rig)) { return out }
        // A click on each count, after all else so that it changes no seed.
        for left in [false, true] where left ? rig.stage.counts.left > 0 : rig.stage.counts.right > 0 {
            rig.clickCount(left: left)
            rig.turn(1)
            for _ in 0..<10 { _ = rig.frame(0.05) }
            if report(Oracles.places(rig)) { return out }
            rig.turn(2)
            if report(Oracles.cardInk(rig)) { return out }
        }
        return out
    }

    /// The smallest case that still has this fault.
    static func shrunk(_ item: BreakerCase, _ kind: String) -> BreakerCase {
        func fails(_ item: BreakerCase) -> Bool { ((try? autoreleasepool { try run(item, only: kind) }) ?? []).contains { $0.kind == kind } }
        var best = item
        var chunk = max(best.events.count / 2, 1)
        while chunk >= 1 {
            var at = 0
            while at < best.events.count {
                var next = best
                next.events.removeSubrange(at..<min(at + chunk, next.events.count))
                if fails(next) { best = next } else { at += chunk }
            }
            if chunk == 1 { break }
            chunk /= 2
        }
        for change: (inout BreakerCase) -> Void in [
            { ($0.width, $0.height) = (1440, 900) }, { $0.scale = 1 }, { $0.dark = true }, { $0.solid = false }, { $0.moreContrast = false },
        ] {
            var next = best
            change(&next)
            if fails(next) { best = next }
        }
        return best
    }

    static func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    func testSeededSessions() throws {
        let range = (Self.environment["BREAKER_SEEDS"] ?? "0-7").split(separator: "-").compactMap { UInt64($0) }
        let out = Self.environment["BREAKER_OUT"]
        if let out { try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true) }
        var kinds: [String: (count: Int, seed: UInt64, detail: String)] = [:]
        let began = Date()
        var passed = 0
        for seed in range[0]...range[range.count - 1] {
            try autoreleasepool {
                let found = try Self.run(BreakerCase(seed: seed)) { rig, fault in
                    guard let out, kinds[fault.kind] == nil, let image = try? rig.picture(1) else { return }
                    try? MockupGateTests.write(image, "\(out)/\(fault.kind.replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: ",", with: ""))-seed\(seed).png")
                }
                if found.isEmpty { passed += 1 }
                for fault in found {
                    // Every seed, not the first of its kind alone.
                    print("breaker: seed \(seed): \(fault.kind): \(fault.detail)")
                    if let known = kinds[fault.kind] { kinds[fault.kind] = (known.count + 1, known.seed, known.detail) } else { kinds[fault.kind] = (1, seed, fault.detail) }
                }
            }
            if seed % 100 == 99 {
                print("breaker: \(seed + 1 - range[0]) cases, \(Int(Date().timeIntervalSince(began))) s, \(Int(Self.footprint())) MB")
            }
        }
        var report = "cases \(range[0])-\(range.last!), passed \(passed)\n"
        if Self.environment["BREAKER_LIGHT"] == "1" { report += "\tlight run, what an event costs is not checked\n" }
        for (kind, found) in kinds.sorted(by: { $0.value.count > $1.value.count }) {
            report += "\(found.count)\t\(kind)\tseed \(found.seed)\t\(found.detail)\n"
            if Self.environment["BREAKER_SHRINK"] == "1" {
                let small = Self.shrunk(BreakerCase(seed: found.seed), kind)
                report += "\tsmallest: \(small.width)x\(small.height) text \(small.scale) \(small.dark ? "dark" : "light") moves \(small.moves) solid \(small.solid): \(String(describing: small.events).replacingOccurrences(of: "OrchestratorUITests.BreakerWorld.Event.", with: "").prefix(700))\n"
            }
        }
        print(report)
        if let out { try report.write(toFile: "\(out)/report-\(range[0])-\(range.last!).txt", atomically: true, encoding: .utf8) }
        XCTAssertTrue(kinds.isEmpty, report)
    }
}
