import AppKit
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

@MainActor
final class AwakeTests: XCTestCase {
    /// Everything there is to show.
    static var full: Awake {
        var awake = Awake(mode: .until)
        awake.untilMs = UInt64(Date().timeIntervalSince1970 * 1000) + 3_600_000
        awake.display = true
        awake.lid = true
        awake.lidAvailable = true
        awake.awakeNow = true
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
            ["While agents work", "Always", "Off", "-", "For 1 hour", "For 2 hours", "For 8 hours", "-",
             "Display too", "Lid closed too", "Lid closed on battery too"])
        XCTAssertEqual(titles.filter { $0.hasPrefix("Until ") }.count, 1)
        var asleep = Self.full
        asleep.awakeNow = false
        XCTAssertEqual(AwakeChoice.menuItem(asleep, target: nil, action: #selector(NSObject.description)).title, "May sleep")
    }
}
