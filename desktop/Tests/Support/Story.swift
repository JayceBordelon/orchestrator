import Foundation
import XCTest

/// A test tells what it does as a story: given, when, then, each with its time. The
/// story goes to the output, and into the folder of the run where there is one
/// (`ORCHESTRATOR_RT_TEST_RUN`), so a failure can be read from its start.
public final class Story: @unchecked Sendable {
    public let name: String
    private let began = Date()
    private let lock = NSLock()
    private var lines: [String] = []
    private let file: URL?

    public static var runFolder: URL? {
        ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_TEST_RUN"].map { URL(fileURLWithPath: $0) }
    }

    public init(_ name: String = #function, suite: String = #fileID) {
        let suiteName = (suite as NSString).lastPathComponent.replacingOccurrences(of: ".swift", with: "")
        self.name = "\(suiteName).\(name.replacingOccurrences(of: "()", with: ""))"
        if let folder = Story.runFolder?.appendingPathComponent("stories") {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            file = folder.appendingPathComponent("\(self.name).log")
            try? Data().write(to: file!)
        } else {
            file = nil
        }
        say("TEST", self.name)
    }

    private func say(_ step: String, _ text: String) {
        let line = String(format: "[%8.3f s] %@ %@", Date().timeIntervalSince(began), step.padding(toLength: 5, withPad: " ", startingAt: 0), text)
        lock.lock()
        lines.append(line)
        lock.unlock()
        print(line)
        guard let file, let handle = try? FileHandle(forWritingTo: file) else { return }
        handle.seekToEndOfFile()
        handle.write(Data((line + "\n").utf8))
        try? handle.close()
    }

    public func given(_ text: String) { say("GIVEN", text) }
    public func when(_ text: String) { say("WHEN", text) }
    public func then(_ text: String) { say("THEN", text) }
    public func note(_ text: String) { say("NOTE", text) }

    /// Equal or it fails, saying the scenario, what was expected and what was there.
    public func expect<T: Equatable>(_ actual: T, _ expected: T, _ scenario: String, file: StaticString = #filePath, line: UInt = #line) {
        if actual == expected {
            say("OK", scenario)
            return
        }
        let words = "\(scenario)\n  expected: \(Story.show(expected))\n  actual:   \(Story.show(actual))\(Story.difference(expected, actual))"
        say("FAIL", words)
        XCTFail(words, file: file, line: line)
    }

    public func expect(_ condition: Bool, _ scenario: String, actual: @autoclosure () -> String = "", file: StaticString = #filePath, line: UInt = #line) {
        if condition {
            say("OK", scenario)
            return
        }
        let found = actual()
        let words = "\(scenario)\n  expected: this to hold\n  actual:   \(found.isEmpty ? "it does not" : found)"
        say("FAIL", words)
        XCTFail(words, file: file, line: line)
    }

    /// Waits until something holds, and says what it waited for when it does not.
    @MainActor
    @discardableResult
    public func wait(for what: String, seconds: Double = 10, file: StaticString = #filePath, line: UInt = #line, until done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() >= end {
                let words = "waited \(seconds) s for \(what), and it did not come"
                say("FAIL", words)
                XCTFail(words, file: file, line: line)
                return false
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        say("OK", "\(what) (after \(String(format: "%.0f", Date().timeIntervalSince(began) * 1000)) ms of the test)")
        return true
    }

    static func show<T>(_ value: T) -> String {
        if let text = value as? String { return text.debugDescription }
        return String(describing: value)
    }

    /// The lines that differ, for texts and lists of lines.
    static func difference<T>(_ expected: T, _ actual: T) -> String {
        let a: [String], b: [String]
        if let expected = expected as? String, let actual = actual as? String {
            a = expected.components(separatedBy: "\n")
            b = actual.components(separatedBy: "\n")
        } else if let expected = expected as? [String], let actual = actual as? [String] {
            a = expected
            b = actual
        } else {
            return ""
        }
        guard a.count > 1 || b.count > 1 else { return "" }
        var out = "\n  difference by line (- expected, + actual):"
        var shown = 0
        for change in b.difference(from: a).sorted(by: { Story.offset($0) < Story.offset($1) }) {
            guard shown < 40 else { out += "\n    and more"; break }
            switch change {
            case let .remove(offset, element, _): out += "\n    - \(offset + 1): \(element.debugDescription)"
            case let .insert(offset, element, _): out += "\n    + \(offset + 1): \(element.debugDescription)"
            }
            shown += 1
        }
        return out
    }

    private static func offset(_ change: CollectionDifference<String>.Change) -> Int {
        switch change {
        case let .remove(offset, _, _), let .insert(offset, _, _): offset
        }
    }
}

/// The numbers a run measured against their budgets, kept as one table in the folder
/// of the run (`budgets.tsv`), for the report of the phase.
public enum Budgets {
    private static let lock = NSLock()

    public static func record(_ name: String, _ value: Double, budget: Double, unit: String = "") {
        let line = "\(name)\t\(String(format: "%.2f", value))\t\(String(format: "%.2f", budget))\t\(value < budget ? "pass" : "FAIL")\n"
        print("BUDGET \(line)", terminator: "")
        guard let file = Story.runFolder?.appendingPathComponent("budgets.tsv") else { return }
        lock.lock()
        defer { lock.unlock() }
        if !FileManager.default.fileExists(atPath: file.path) { try? Data("measure\tvalue\tbudget\tverdict\n".utf8).write(to: file) }
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        handle.seekToEndOfFile()
        handle.write(Data(line.utf8))
        try? handle.close()
    }
}

extension Story {
    /// Where two texts first differ, in words, for a failure that names the place.
    public static func firstDifference(_ expected: String, _ actual: String) -> String {
        let a = expected.components(separatedBy: "\n"), b = actual.components(separatedBy: "\n")
        for index in 0..<min(a.count, b.count) where a[index] != b[index] {
            return "line \(index + 1) differs: expected \(a[index].debugDescription), actual \(b[index].debugDescription) (\(a.count) and \(b.count) lines)"
        }
        return a.count == b.count ? "they are the same" : "expected \(a.count) lines, actual \(b.count) lines, the same up to the shorter one"
    }
}
