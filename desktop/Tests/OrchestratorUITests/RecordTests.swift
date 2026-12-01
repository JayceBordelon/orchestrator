import AVFoundation
import AppKit
import Metal
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// The app's own views, store and terminals on a real runtime of their own with
/// ten agents, drawn off screen and recorded. `ORCHESTRATOR_RT_RECORD=file.mp4`.
/// The agents are the stand in of `scripts/fake-claude`.
@MainActor
final class RecordTests: XCTestCase {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    static let home = "/tmp/build-record-\(getpid())"
    private var server: Process?

    private func process(_ arguments: [String]) -> Process {
        let process = Process()
        process.executableURL = Self.root.appendingPathComponent("scripts/dev-runtime")
        process.arguments = arguments
        process.environment = [
            "DEV_HOME": Self.home, "HOME": NSHomeDirectory(), "USER": NSUserName(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        ]
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        return process
    }

    @discardableResult
    private func run(_ arguments: [String]) throws -> String {
        let process = process(arguments)
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    private func send(_ arguments: [String]) {
        let process = process(arguments)
        process.standardOutput = FileHandle.nullDevice
        try? process.run()
    }

    private func start(_ agent: String) throws {
        let found = try run(["pane", "split", "w1:p1", "--direction", "right", "--cwd", "/tmp", "--no-focus"])
        guard let range = found.range(of: "\"pane_id\":\""), let end = found[range.upperBound...].firstIndex(of: "\"") else {
            return XCTFail("no pane for \(agent): \(found)")
        }
        let pane = String(found[range.upperBound..<end])
        try run(["agent", "start", agent, "--kind", "claude", "--pane", pane])
    }

    override func tearDown() {
        StrandField.clock = nil
        _ = try? run(["server", "stop"])
        server?.waitUntilExit()
        try? FileManager.default.removeItem(atPath: Self.home)
        super.tearDown()
    }

    func testTenAgentsOnARealRuntime() throws {
        guard let path = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_RECORD"] else { throw XCTSkip("not asked to") }
        let dark = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_UI_LOOK"] != "light"
        let serve = process(["serve"])
        serve.standardOutput = FileHandle.nullDevice
        try serve.run()
        server = serve
        let location = RuntimeLocation(directory: URL(fileURLWithPath: Self.home + "/.config/orchestrator-dev"))
        let deadline = Date().addingTimeInterval(15)
        while (try? ApiClient(location: location).callBlocking("ping")) == nil {
            if Date() > deadline { return XCTFail("no runtime") }
            usleep(50_000)
        }
        try run(["workspace", "create", "--cwd", "/tmp"])
        sleep(1)
        try run(["pane", "run", "w1:p1", "claude"])
        sleep(1)

        let store = SessionStore(location: location, launcher: ServerLauncher(binary: nil))
        let model = AppModel(
            store: store, pool: TerminalPool(location: location, metal: false),
            defaults: UserDefaults(suiteName: "record-\(getpid())")!, messages: PictureTests.messages())
        let fps = 30.0
        var now = CACurrentMediaTime()
        StrandField.clock = { now }
        store.start()
        let size = MockupGateTests.window.size
        let parts = try MockupGateTests.Composite(model, size: size, dark: dark)
        parts.stage.isShown = { true }
        let lights = try XCTUnwrap(StrandRenderer(device: MTLCreateSystemDefaultDevice()))
        let film = try Film(path, size)

        // By the film's own seconds. What takes an agent time takes longer here,
        // because a picture is drawn slower than it plays.
        let slow = 6
        let names = MockupGateTests.names
        var script: [(Double, () throws -> Void)] = names.enumerated().map { index, name in
            (1 + Double(index) * 0.7, { try self.start(name) })
        }
        for (index, name) in names.enumerated() {
            script.append((10 + Double(index) * 0.25, {
                self.send(["agent", "prompt", name, name == "tests" ? "work \(6 * slow) ask work \(5 * slow)" : "work \((9 + index * 2) * slow)"])
            }))
        }
        script.append((16, { self.send(["agent", "prompt", "renderer", "tell audit"]) }))
        script.append((3, { self.send(["agent", "prompt", "w1:p1", "say"]) }))
        script.append((24, { model.select(store.rows.first { $0.name == "renderer" }?.id ?? "") }))
        script.append((28, { model.closeAll() }))
        script.append((30, { self.send(["pane", "send-text", store.rows.first { $0.name == "tests" }?.id ?? "", "1"]) }))
        script.append((38, { self.send(["pane", "close", store.rows.first { $0.name == "docs" }?.id ?? ""]) }))
        script.sort { $0.0 < $1.0 }

        let began = Date()
        var states: [String: Set<RowState>] = [:]
        var most = 0
        for frame in 0..<Int(42 * fps) {
            let at = Double(frame) / fps
            while let next = script.first, next.0 <= at {
                script.removeFirst()
                try next.1()
            }
            now += 1 / fps
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            _ = model.strands.advance(now)
            parts.refresh()
            let light = lights.image(
                model.strands, .init(size: size, scale: 2, now: now, dark: dark, still: false))
            try film.add(try parts.draw(on: size, lights: light), at: at)
            for row in store.rows { states[row.name, default: []].insert(row.state) }
            most = max(most, store.rows.count)
        }
        try film.end()
        print("record: \(Int(Date().timeIntervalSince(began))) s for 42 s, most agents \(most)")
        XCTAssertEqual(most, 10)
        for name in names { XCTAssertTrue(states[name]?.contains(.working) == true, "\(name) never worked: \(states[name] ?? [])") }
        for row in store.rows where row.state == .done {
            XCTAssertTrue(row.activity.contains("Finished"), "\(row.name) kept an old note: \(row.activity)")
        }
        XCTAssertTrue(states["tests"]?.contains(.needsYou) == true)
        store.stop()
        model.pool.closeAll()
    }

    /// Pictures into a file.
    @MainActor
    private final class Film {
        private let writer: AVAssetWriter
        private let input: AVAssetWriterInput
        private let adaptor: AVAssetWriterInputPixelBufferAdaptor

        init(_ path: String, _ size: NSSize) throws {
            try? FileManager.default.removeItem(atPath: path)
            writer = try AVAssetWriter(outputURL: URL(fileURLWithPath: path), fileType: .mp4)
            input = AVAssetWriterInput(
                mediaType: .video,
                outputSettings: [
                    AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: Int(size.width) * 2, AVVideoHeightKey: Int(size.height) * 2,
                ])
            adaptor = AVAssetWriterInputPixelBufferAdaptor(
                assetWriterInput: input,
                sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey as String: Int(size.width) * 2, kCVPixelBufferHeightKey as String: Int(size.height) * 2,
                ])
            writer.add(input)
            writer.startWriting()
            writer.startSession(atSourceTime: .zero)
        }

        func add(_ image: NSBitmapImageRep, at seconds: Double) throws {
            while !input.isReadyForMoreMediaData { usleep(1000) }
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(adaptor.pixelBufferPool), &made)
            let buffer = try XCTUnwrap(made)
            CVPixelBufferLockBaseAddress(buffer, [])
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            let context = try XCTUnwrap(CGContext(
                data: CVPixelBufferGetBaseAddress(buffer), width: image.pixelsWide, height: image.pixelsHigh,
                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
            context.draw(try XCTUnwrap(image.cgImage), in: CGRect(x: 0, y: 0, width: image.pixelsWide, height: image.pixelsHigh))
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(seconds * 600), timescale: 600))
        }

        func end() throws {
            input.markAsFinished()
            var isDone = false
            writer.finishWriting { isDone = true }
            while !isDone { usleep(10_000) }
        }
    }
}
