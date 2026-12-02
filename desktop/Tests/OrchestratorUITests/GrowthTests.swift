import AppKit
import SwiftUI
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// Cards that change all day do not grow the heap.
@MainActor
final class GrowthTests: XCTestCase {
    /// How many objects of a class there are, by looking at every block there is.
    private func count(_ name: String) -> Int {
        guard let wanted = NSClassFromString(name) else { return -1 }
        final class Found { var count = 0; let isa: UInt; init(_ isa: UInt) { self.isa = isa } }
        let found = Found(UInt(bitPattern: Unmanaged.passUnretained(wanted as AnyObject).toOpaque()))
        var zones: UnsafeMutablePointer<vm_address_t>?, number: UInt32 = 0
        guard malloc_get_all_zones(mach_task_self_, nil, &zones, &number) == KERN_SUCCESS, let zones else { return -1 }
        let context = Unmanaged.passUnretained(found).toOpaque()
        for index in 0..<Int(number) {
            guard let zone = UnsafeMutablePointer<malloc_zone_t>(bitPattern: UInt(zones[index])), let look = zone.pointee.introspect?.pointee.enumerator else { continue }
            _ = look(mach_task_self_, context, UInt32(MALLOC_PTR_IN_USE_RANGE_TYPE), zones[index], nil) { _, context, _, ranges, count in
                guard let context, let ranges else { return }
                let found = Unmanaged<Found>.fromOpaque(context).takeUnretainedValue()
                for index in 0..<Int(count) where ranges[index].size >= 16 {
                    // The class is in the low bits of the first word.
                    let word = UnsafePointer<UInt>(bitPattern: UInt(ranges[index].address))?.pointee ?? 0
                    if word & 0x7F_FFFF_FFF8 == found.isa & 0x7F_FFFF_FFF8 { found.count += 1 }
                }
            }
        }
        return found.count
    }

    private final class Canary: NSObject {}

    /// The way of counting is right.
    func testTheCountCounts() {
        let name = NSStringFromClass(Canary.self), before = count(name)
        let some = (0..<500).map { _ in Canary() }
        XCTAssertEqual(count(name) - before, 500)
        XCTAssertEqual(some.count, 500)
    }

    /// A line of text that comes is a view that SwiftUI adds to the card's hosting
    /// view, and AppKit keeps something of each that came, three blocks more with it.
    /// It shows in an optimized build and not in this one unoptimized, so
    /// `scripts/growth-test`, on the app itself, is the guard beside it.
    func testAChangeOfACardLeavesNothingInAppKit() {
        // In a window as the app's, which is never put on the screen.
        let model = PictureTests().model()
        let window = MainWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        defer { window.close() }
        let around = NSHostingView(rootView: MainView(model: model))
        window.contentView = around
        var world = BreakerWorld()
        for index in 0..<4 { world.apply(.join("agent-\(index)", "Work")) }
        func change(_ number: Int) {
            // Lines come and go, and so do states.
            let text = number % 2 == 0 ? "Reading." : "Reading file \(number % 7) of the parser, then its tests, then whatever else there is to read in it."
            world.apply(number % 5 == 4 ? .idle(number % 4) : .work(number % 4, text))
            model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .working)
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            around.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
        // Through a whole life of each card's views, and then two more.
        let names = ["NSKeyValueDependency", "NSKeyValueDependencyContext", "__NSMallocBlock__"]
        for number in 0..<520 { autoreleasepool { change(number) } }
        var lows: [[Int]] = []
        for _ in 0..<2 {
            var low = names.map { _ in Int.max }
            for number in 0..<520 {
                autoreleasepool { change(number) }
                if number % 65 == 64 { low = zip(low, names.map(count)).map(min) }
            }
            lows.append(low)
        }
        for (index, name) in names.enumerated() {
            print("growth \(name): at least \(lows[0][index]), then \(lows[1][index]) after 520 more changes")
            XCTAssertGreaterThan(lows[0][index], 0, "\(name) is there to be counted")
            XCTAssertLessThan(lows[1][index] - lows[0][index], 100, name)
        }
    }

    /// A card that is made anew stands where it stood, says the same, and is opened by
    /// the same press. Not while the pointer is on it.
    func testACardMadeAnewIsTheSameCard() throws {
        let rig = try BreakerRig(size: CGSize(width: 1440, height: 900), scale: 1, dark: true, moves: false)
        defer { rig.close() }
        var world = BreakerWorld()
        for index in 0..<4 { world.apply(.join("agent-\(index)", "Work")) }
        func show(_ number: Int) {
            world.apply(.work(1, number % 2 == 0 ? "Reading." : "Reading the parser, then its tests."))
            rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .working)
            rig.turn(1)
        }
        show(0)
        let id = rig.model.store.rows[1].id
        func card() -> BreakerRig.Card { rig.cards.first { $0.id == id }! }
        let first = card()
        rig.model.hovered = id
        for number in 1...140 { show(number) }
        XCTAssertTrue(card().host === first.host, "not under the pointer")
        rig.model.hovered = nil
        show(142)
        let now = card()
        XCTAssertFalse(now.host === first.host)
        XCTAssertEqual(now.frame, first.frame)
        XCTAssertEqual(now.host.frame, first.host.frame)
        XCTAssertEqual(rig.cards.count, 4)
        XCTAssertEqual(rig.hover(now.host.superview!), rig.hover(now.host.superview!).filter { !$0.isEmpty })
        XCTAssertTrue(rig.spoken(now.host).contains { $0.contains("agent-1") })
        XCTAssertEqual(now.card.row.activity, rig.model.store.rows[1].activity)
    }

    /// The row made anew keeps every card, in its order and place, and what VoiceOver
    /// is told of it. AppKit's records of the cards that were put into the old row go
    /// with it (measured on the app, `scripts/growth-test`).
    func testARowMadeAnewIsTheSameRow() throws {
        let rig = try BreakerRig(size: CGSize(width: 1440, height: 900), scale: 1, dark: true, moves: false)
        defer { rig.close() }
        var world = BreakerWorld()
        for (name, prompt) in BreakerSceneTests.day.prefix(6) { world.apply(.join(name, prompt)) }
        rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .working)
        rig.turn(5)
        let before = rig.stage.rowCards, frames = rig.stage.frames
        XCTAssertEqual(before.count, 6)
        XCTAssertTrue(rig.stage.mayRenewRow, "at rest")
        let seen = try rig.picture(1)
        rig.stage.renewRow()
        let after = try rig.picture(1)
        // Not a pixel differs at the swap.
        XCTAssertEqual(seen.tiffRepresentation, after.tiffRepresentation, "the frame of the swap is the frame before")
        rig.turn(3)
        XCTAssertEqual(rig.stage.rowRenewals, 1)
        XCTAssertTrue(zip(rig.stage.rowCards, before).allSatisfy { $0 === $1 }, "the same cards in the same order")
        XCTAssertEqual(rig.stage.frames.cards, frames.cards, "in the same place")
        XCTAssertEqual(rig.stage.frames.row, frames.row)
        let row = try XCTUnwrap(rig.stage.rowCards.first?.superview)
        XCTAssertEqual(row.accessibilityLabel(), "Agents")
        XCTAssertEqual(row.accessibilityChildrenInNavigationOrder()?.count, 6)
        XCTAssertTrue(rig.stage.accessibilityChildrenInNavigationOrder()?.first as AnyObject === row)
        // It goes on as before, and while a card joins it is not made anew.
        world.apply(.join("seventh", "Write the notes"))
        rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .working)
        rig.turn(5)
        XCTAssertEqual(rig.stage.rowCards.count, 7)
        XCTAssertTrue(rig.stage.rowCards.allSatisfy { $0.superview === row })
    }

    /// Not while a card moves in, and not while the row is scrolled.
    func testARowIsNotMadeAnewWhileItMovesOrScrolls() throws {
        let rig = try BreakerRig(size: CGSize(width: 1180, height: 760), scale: 1, dark: true, moves: true)
        defer { rig.close() }
        var world = BreakerWorld()
        for index in 0..<16 { world.apply(.join("agent-\(index)", "Work")) }
        rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .working)
        for _ in 0..<900 where !rig.stage.mayRenewRow { _ = rig.frame(1.0 / 60); rig.turn(1) }
        XCTAssertTrue(rig.stage.mayRenewRow, "at rest at last, it waits for \(rig.stage.rowWaitsFor ?? "")")
        world.apply(.join("joins", "Write the notes"))
        rig.model.store.show(phase: .live, rows: world.rows(), journal: [], master: PictureTests.master, masterState: .working)
        _ = rig.frame(1.0 / 60)
        rig.turn(1)
        XCTAssertEqual(rig.stage.rowWaitsFor, "motion", "while a card moves in")
        for _ in 0..<900 where !rig.stage.mayRenewRow { _ = rig.frame(1.0 / 60); rig.turn(1) }
        XCTAssertTrue(rig.stage.mayRenewRow)
        // Sixteen do not fit in a row of 1180, so it scrolls.
        let row = rig.stage.frames.row
        let at = rig.stage.convert(NSPoint(x: row.midX, y: row.midY), to: nil)
        let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: -40, wheel3: 0))
        let screen = rig.stage.window!.convertPoint(toScreen: at)
        // A CGEvent counts from the top of the main screen, AppKit from its foot.
        wheel.location = CGPoint(x: screen.x, y: (NSScreen.screens.first?.frame.height ?? 0) - screen.y)
        let cards = rig.stage.frames.cards
        let event = try XCTUnwrap(NSEvent(cgEvent: wheel))
        XCTAssertEqual(rig.stage.convert(event.locationInWindow, from: nil).x, row.midX, accuracy: 1)
        rig.stage.scrollWheel(with: event)
        rig.turn(1)
        XCTAssertNotEqual(rig.stage.frames.cards, cards, "it scrolled")
        XCTAssertEqual(rig.stage.rowWaitsFor, "a scroll", "while it is scrolled")
    }

    /// The long run on the app keeps every sample in its log too. A log it can not
    /// write refuses the run before anything starts, so a night is never measured
    /// for nothing.
    func testTheLongRunRefusesALogItCanNotWrite() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let shut = NSTemporaryDirectory() + "growth-shut-\(getpid())"
        try FileManager.default.createDirectory(atPath: shut, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: shut)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shut)
            try? FileManager.default.removeItem(atPath: shut)
        }
        let process = Process(), said = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [root.appendingPathComponent("scripts/growth-test").path, "/nowhere/Orchestrator.app", "8"]
        process.environment = ["GROWTH_LOG": shut + "/samples", "PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory()]
        process.standardError = said
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        let words = String(decoding: said.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(process.terminationStatus, 1)
        XCTAssertEqual(words, "refused: can not write \(shut)/samples\n")
    }
}
