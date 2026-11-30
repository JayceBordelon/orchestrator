import AppKit
import BuildCore

/// For test runs only. With `BUILD_RT_UI_SHOTS` set, SIGUSR1 writes a picture
/// of the app's own window there, and the numbers of the run beside it.
@MainActor
enum TestHooks {
    private static var signalSource: DispatchSourceSignal?
    private static var shots = 0

    static func install(_ delegate: AppDelegate, window: @escaping @MainActor () -> NSWindow?) {
        guard let directory = ProcessInfo.processInfo.environment["BUILD_RT_UI_SHOTS"] else { return }
        signal(SIGUSR1, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated { capture(window(), into: directory) }
        }
        source.resume()
        signalSource = source
        FrameMeter.shared.start()
    }

    private static func capture(_ window: NSWindow?, into directory: String) {
        guard let window,
            let image = CGWindowListCreateImage(
                .null, .optionIncludingWindow, CGWindowID(window.windowNumber),
                [.boundsIgnoreFraming, .bestResolution])
        else { return Log.shared.error("no picture of the window") }
        shots += 1
        let bitmap = NSBitmapImageRep(cgImage: image)
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        try? bitmap.representation(using: .png, properties: [:])?.write(
            to: URL(fileURLWithPath: "\(directory)/window-\(shots).png"))
    }
}

/// How long the main thread is away, measured by a timer that should fire
/// every 8 ms. A late tick is a frame the interface could not draw.
@MainActor
final class FrameMeter {
    static let shared = FrameMeter()
    private var last = CACurrentMediaTime()
    private var gaps: [Double] = []
    private var timer: Timer?
    private var echoes: [Double] = []

    func start() {
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func echo(_ seconds: Double) { echoes.append(seconds) }

    private func tick() {
        let now = CACurrentMediaTime()
        gaps.append(now - last)
        last = now
        guard gaps.count >= 1200 else { return }
        let sorted = gaps.sorted()
        let missed = gaps.filter { $0 > 1.0 / 60 + 0.002 }.count
        var line = String(
            format: "frames: p50 %.1f ms, p99 %.1f ms, max %.1f ms, over 18.7 ms %d of %d",
            sorted[600] * 1000, sorted[1188] * 1000, sorted[1199] * 1000, missed, gaps.count)
        if !echoes.isEmpty {
            let e = echoes.sorted()
            line += String(
                format: ", echo p50 %.1f ms, p95 %.1f ms, max %.1f ms of %d", e[e.count / 2] * 1000,
                e[e.count * 95 / 100] * 1000, e[e.count - 1] * 1000, e.count)
        }
        Log.shared.info(line)
        gaps.removeAll(keepingCapacity: true)
        echoes.removeAll()
    }
}
