import Combine
import CryptoKit
import AppKit
import Foundation
import OrchestratorCore

/// For test runs only (`ORCHESTRATOR_RT_STAGE_TRACE=<folder>` with a test runtime): the
/// stage writes down what it showed, so a script outside the app can prove that every
/// edit of a real agent arrived, with its name and in time. The same folder takes
/// commands, one a line in a file named `do`: `open <file>` opens a file, `type <file>` types into a file without
/// saving, `stop` ends that, `say <file> <words>` types the words once and leaves the
/// saving to the editor, `follow on` and `follow off` are the eye, `dump` writes the text of every open file as the editor
/// holds it. It also writes down what the tree, the agents' rows and the reply that
/// is being written show, each time they change. With two windows a line `@<project> <command>`
/// or a file `do.<project>` speaks to one of them, a plain line to the first opened. Nothing of
/// this exists in the app a person runs.
@MainActor
final class StageTrace {
    /// Set by a unit test of the commands, else from the environment of a test run.
    static var folder: URL? = {
        guard TestRun.isOn, let path = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_STAGE_TRACE"] else { return nil }
        return URL(fileURLWithPath: path)
    }()

    private let folder: URL
    private weak var bench: Workbench?
    private var typist: Task<Void, Never>?
    private var dumps = 0
    private var saidVisibility = false
    private let began = Date()
    private var bag: Set<AnyCancellable> = []
    private var rows: [String: String] = [:]

    init?(_ bench: Workbench) {
        guard let folder = Self.folder else { return nil }
        self.folder = folder
        self.bench = bench
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        note("opened", ["project": bench.project.root.path])
        // The tree: which rows came and went.
        var before: Set<String> = []
        bench.tree.$rows.sink { [weak self] rows in
            let now = Set(rows.map(\.id))
            let came = now.subtracting(before).sorted(), went = before.subtracting(now).sorted()
            let first = before.isEmpty
            before = now
            if !first, !(came.isEmpty && went.isEmpty) { self?.note("tree", ["came": came, "went": went]) }
        }.store(in: &bag)
        // The dots beside files he has not looked at.
        var dots: Set<String> = []
        bench.live.$shown.sink { [weak self] shown in
            let now = Set(shown.keys)
            for path in now.subtracting(dots).sorted() { self?.note("dot", ["path": path]) }
            dots = now
        }.store(in: &bag)
        bench.$active.removeDuplicates().sink { [weak self] path in self?.note("front", ["path": path ?? ""]) }.store(in: &bag)
        Self.traces.append(Weak(self))
        Self.listen(folder)
        keepAwake()
    }

    // MARK: Commands, one reader for every window

    private struct Weak { weak var trace: StageTrace?; init(_ trace: StageTrace) { self.trace = trace } }
    /// Every window's trace, the first opened first.
    private static var traces: [Weak] = []
    private static var source: DispatchSourceFileSystemObject?

    /// The project's own name in commands: its folder's name.
    var name: String { bench?.project.root.lastPathComponent ?? "" }

    /// One reader of the folder for all windows, so two windows never race for a command
    /// (UX-44). A line `@<project> <command>` goes to that project's window, and so does
    /// every line of a file `do.<project>`. Any other line goes to the first window opened.
    private static func listen(_ folder: URL) {
        guard source == nil else { return }
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let watch = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        watch.setEventHandler { MainActor.assumeIsolated { route(folder) } }
        watch.setCancelHandler { close(descriptor) }
        watch.resume()
        source = watch
    }

    static func route(_ folder: URL) {
        traces.removeAll { $0.trace?.bench == nil }
        let alive = traces.compactMap(\.trace)
        guard let first = alive.first else { return }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        // A script writes `do.tmp` and moves it to its name, so a file still being written is left alone.
        for file in names.sorted() where (file == "do" || file.hasPrefix("do.")) && !file.hasSuffix(".tmp") {
            let url = folder.appendingPathComponent(file)
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            try? FileManager.default.removeItem(at: url)
            let addressed = file == "do" ? nil : String(file.dropFirst(3))
            for line in text.split(separator: "\n").map(String.init) {
                var target = addressed.flatMap { name in alive.first { $0.name == name } } ?? (addressed == nil ? first : nil)
                var command = line
                if line.hasPrefix("@") {
                    let parts = line.dropFirst().split(separator: " ", maxSplits: 1).map(String.init)
                    target = alive.first { $0.name == parts.first }
                    command = parts.count > 1 ? parts[1] : ""
                }
                guard let target else {
                    first.note("unaddressed", ["line": line])
                    continue
                }
                target.keepAwake()
                target.run(command)
            }
        }
    }

    /// The parked window's editor page draws as in a window someone sees (UX-41).
    private func keepAwake(tries: Int = 20) {
        guard MainWindow.drawsParked else { return }
        if let window = bench?.bridge?.view.window, let web = bench?.bridge?.view {
            if !window.isVisible, let main = window as? MainWindow { main.orderInNowhere() }
            // WebKit takes a window outside every display as covered, and holds the page back.
            let off = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
            if web.responds(to: off) {
                typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
                unsafeBitCast(web.method(for: off), to: Setter.self)(web, off, false)
            }
            // Written down once, so a run shows that its timings come from a page that draws.
            if !saidVisibility {
                saidVisibility = true
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(1))
                    let state = (try? await web.evaluateJavaScript("document.visibilityState")) as? String
                    self?.note("page", ["visibility": state ?? "unknown", "windowVisible": window.isVisible, "onScreen": window.screen != nil])
                }
            }
            return
        }
        guard tries > 0 else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            self?.keepAwake(tries: tries - 1)
        }
    }

    /// The agents' rows and the reply that is being written, each time they change.
    func watch(_ model: AppModel) {
        model.store.$rows.sink { [weak self] rows in
            guard let self else { return }
            for row in rows {
                let progress = row.progress.map { "\($0.done)/\($0.total) \($0.now)" } ?? ""
                let line = "\(row.state.word)|\(progress)"
                if self.rows[row.id] != line {
                    self.rows[row.id] = line
                    self.note("row", ["agent": row.name, "state": row.state.word, "progress": progress])
                }
            }
        }.store(in: &bag)
        model.feed.live.$blocks.sink { [weak self] blocks in
            let count = blocks.reduce(0) { $0 + $1.text.count }
            if count > 0 { self?.note("live", ["chars": count, "blocks": blocks.count]) }
        }.store(in: &bag)
        model.feed.$conversation.map(\.messages.count).removeDuplicates().sink { [weak self] count in
            self?.note("said", ["messages": count])
        }.store(in: &bag)
    }

    /// One line of the trace: what happened, when, and to which file. Where it names a
    /// file, also when the disk says that file was written last.
    func note(_ kind: String, _ fields: [String: Any]) {
        var object = fields
        object["kind"] = kind
        object["at"] = Date().timeIntervalSince1970
        if let path = fields["path"] as? String, !path.isEmpty {
            var info = stat()
            if stat(path, &info) == 0 { object["mtime"] = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9 }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        let file = folder.appendingPathComponent("trace.jsonl")
        if !FileManager.default.fileExists(atPath: file.path) { try? Data().write(to: file) }
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        handle.seekToEndOfFile()
        handle.write(data + Data("\n".utf8))
        try? handle.close()
    }

    private func run(_ line: String) {
        do {
            let words = line.split(separator: " ", maxSplits: 1).map(String.init)
            switch words.first {
            case "type": if words.count > 1 { type(words[1]) }
            case "open":
                if words.count > 1, let bench { bench.open(bench.project.root.appendingPathComponent(words[1]).path, focus: false) }
            case "say":
                let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
                if parts.count == 3, let bench {
                    let path = PathKey.canonical(bench.project.root.appendingPathComponent(parts[1]).path)
                    bench.open(path, focus: true)
                    Task { [weak self] in
                        try? await Task.sleep(for: .seconds(1.5))
                        guard let self, let bench = self.bench, bench.active == path else { return }
                        bench.bridge?.tell(.type(parts[2]))
                        self.note("said it", ["path": path, "words": parts[2]])
                    }
                }
            case "follow":
                // `follow off` and `follow on`, as the eye in the tab bar.
                if words.count > 1, let bench, (words[1] == "off") != (bench.follow == .off && !bench.followPaused) || (words[1] == "on" && bench.followPaused) {
                    bench.toggleFollow()
                    note("follow", ["on": bench.follow != .off])
                }
            case "stop":
                typist?.cancel()
                typist = nil
                note("stopped", [:])
            case "dump": dump()
            default: break
            }
        }
    }

    /// Types into a file every half second and never saves, as a person in the middle of a thought.
    private func type(_ name: String) {
        guard let bench else { return }
        let path = PathKey.canonical(bench.project.root.appendingPathComponent(name).path)
        bench.open(path, focus: true)
        typist?.cancel()
        typist = Task { [weak self] in
            var count = 0
            try? await Task.sleep(for: .seconds(1.5))
            while !Task.isCancelled {
                guard let self, let bench = self.bench, bench.active == path else { break }
                count += 1
                bench.bridge?.tell(.type(count == 1 ? "// his unsaved words:" : " \(count)"))
                if count == 1 { self.note("typing", ["path": path]) }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    /// The text of every open file as the editor holds it, with what waits beside it.
    private func dump() {
        guard let bench, let bridge = bench.bridge else { return }
        dumps += 1
        let number = dumps
        bench.catchUpAll()
        let open = bench.tabs.filter { $0.body == .text }.map(\.id)
        var texts: [String: Any] = [:]
        var left = open.count
        func finish() {
            let object: [String: Any] = ["files": texts, "active": bench.active ?? "", "unseen": bench.unseen]
            if let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .prettyPrinted]) {
                try? data.write(to: self.folder.appendingPathComponent("dump-\(number).json"))
            }
            self.note("dumped", ["number": number, "files": open.count])
        }
        if open.isEmpty { return finish() }
        for path in open {
            bridge.tell(.text(id: path)) { reply in
                var entry: [String: Any] = ["text": reply.string("text") ?? "", "dirty": reply.bool("dirty") ?? false]
                if let held = bench.held(path) {
                    entry["heldText"] = held.text
                    entry["heldBy"] = held.agent ?? ""
                }
                texts[path] = entry
                left -= 1
                if left == 0 { finish() }
            }
        }
    }

    static func sha(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
