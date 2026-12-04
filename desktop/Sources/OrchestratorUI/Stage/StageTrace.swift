import Combine
import CryptoKit
import Foundation
import OrchestratorCore

/// For test runs only (`ORCHESTRATOR_RT_STAGE_TRACE=<folder>` with a test runtime): the
/// stage writes down what it showed, so a script outside the app can prove that every
/// edit of a real agent arrived, with its name and in time. The same folder takes
/// commands, one a line in a file named `do`: `open <file>` opens a file, `type <file>` types into a file without
/// saving, `stop` ends that, `say <file> <words>` types the words once and leaves the
/// saving to the editor, `follow on` and `follow off` are the eye, `dump` writes the text of every open file as the editor
/// holds it. It also writes down what the tree, the agents' rows and the reply that
/// is being written show, each time they change. Nothing of this exists in the app a
/// person runs.
@MainActor
final class StageTrace {
    static let folder: URL? = {
        guard TestRun.isOn, let path = ProcessInfo.processInfo.environment["ORCHESTRATOR_RT_STAGE_TRACE"] else { return nil }
        return URL(fileURLWithPath: path)
    }()

    private let folder: URL
    private weak var bench: Workbench?
    private var source: DispatchSourceFileSystemObject?
    private var typist: Task<Void, Never>?
    private var dumps = 0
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
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.readCommands() } }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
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

    private func readCommands() {
        let file = folder.appendingPathComponent("do")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(at: file)
        for line in text.split(separator: "\n") {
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
