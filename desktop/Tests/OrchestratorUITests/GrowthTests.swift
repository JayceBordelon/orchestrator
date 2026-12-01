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
    /// That shows only in an app whose window is displayed, so `scripts/growth-test`
    /// is the guard for it. This one passes with and without, and stands for what a
    /// change may never leave even here.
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
        for number in 0..<60 { change(number) }
        RunLoop.main.run(until: Date().addingTimeInterval(2))
        let names = ["NSKeyValueDependency", "NSKeyValueDependencyContext", "__NSMallocBlock__"]
        let before = names.map(count)
        for number in 0..<300 { autoreleasepool { change(number) } }
        RunLoop.main.run(until: Date().addingTimeInterval(2))
        for (name, was) in zip(names, before) {
            let now = count(name)
            print("growth \(name) \(now - was) in 300 changes, from \(was)")
            XCTAssertGreaterThan(was, 0, "\(name) is there to be counted")
            XCTAssertLessThan(now - was, 100, name)
        }
    }
}
