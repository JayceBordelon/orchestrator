import CoreServices
import Foundation

/// One thing the system said about a path.
public struct FileEvent: Equatable, Sendable {
    public var path: String
    public var flags: UInt32

    public init(path: String, flags: UInt32) {
        self.path = path
        self.flags = flags
    }

    public var isFolder: Bool { flags & UInt32(kFSEventStreamEventFlagItemIsDir) != 0 }
    /// Made, and not moved into its place: a save through a temporary file is a rename.
    public var isCreated: Bool {
        flags & UInt32(kFSEventStreamEventFlagItemCreated) != 0 && flags & UInt32(kFSEventStreamEventFlagItemRenamed) == 0
    }
    /// Something came, went or was renamed: what a folder holds is different now.
    public var changesFolder: Bool {
        flags & UInt32(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed) != 0
    }
    /// What a file holds may be different now. A change of its owner or mode alone is not.
    public var changesContent: Bool {
        flags & UInt32(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed
            | kFSEventStreamEventFlagItemModified) != 0
    }
    /// The system lost count and everything under the path must be looked at again.
    public var mustRescan: Bool {
        flags & UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged) != 0
    }
}

/// Listens to the system for changes under folders, file by file. What it hears comes
/// in batches on its own queue, about 50 ms after the first of them.
public final class FolderWatcher: @unchecked Sendable {
    public static let latency = 0.05
    private var stream: FSEventStreamRef?
    private let queue: DispatchQueue
    private let onEvents: @Sendable ([FileEvent]) -> Void
    public private(set) var roots: [String] = []

    public init(queue: DispatchQueue, onEvents: @escaping @Sendable ([FileEvent]) -> Void) {
        self.queue = queue
        self.onEvents = onEvents
    }

    deinit { stop() }

    /// Starts to listen to these folders, and to no other. False where the system refuses.
    @discardableResult
    public func watch(_ folders: [String]) -> Bool {
        stop()
        roots = folders
        guard !folders.isEmpty else { return true }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagUseCFTypes)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info, let paths = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            var events: [FileEvent] = []
            events.reserveCapacity(count)
            for index in 0..<min(count, paths.count) { events.append(FileEvent(path: paths[index], flags: flags[index])) }
            watcher.onEvents(events)
        }
        guard let made = FSEventStreamCreate(
            nil, callback, &context, folders as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), Self.latency, flags)
        else { return false }
        FSEventStreamSetDispatchQueue(made, queue)
        guard FSEventStreamStart(made) else {
            FSEventStreamInvalidate(made)
            FSEventStreamRelease(made)
            return false
        }
        stream = made
        return true
    }

    public func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }
}

/// What is never watched: what tools make and keep for themselves, and what
/// `.gitignore` leaves out. Git is asked in batches and each answer is kept.
public final class IgnoreRules: @unchecked Sendable {
    /// Folders left out by their name, wherever they are.
    public static let names: Set<String> = [".git", "node_modules", "target", ".build", "dist"]

    private let root: String
    private let git: String
    private let lock = NSLock()
    private var answers: [String: Bool] = [:]
    private let hasGit: Bool
    /// How often git was started, for the test that it is asked in batches.
    public private(set) var asks = 0

    public init(root: String, git: String = "/usr/bin/git") {
        self.root = root
        self.git = git
        hasGit = FileManager.default.fileExists(atPath: root + "/.git")
    }

    /// Whether a path under the root has a part that is left out by its name.
    public static func byName(_ relative: String) -> Bool {
        for part in relative.split(separator: "/") where names.contains(String(part)) { return true }
        return relative.hasSuffix(".DS_Store")
    }

    /// The paths of these that are left out, by name or by `.gitignore`. Paths are
    /// absolute and under the root.
    public func ignored(_ paths: [String]) -> Set<String> {
        var out: Set<String> = []
        var unknown: [String] = []
        lock.lock()
        for path in paths {
            let relative = PathKey.relative(path, to: root) ?? path
            if Self.byName(relative) {
                out.insert(path)
            } else if let known = answers[path] {
                if known { out.insert(path) }
            } else {
                unknown.append(path)
            }
        }
        lock.unlock()
        guard hasGit, !unknown.isEmpty else { return out }
        // Git answers for a batch at once. The lines it gives back are the ignored ones.
        var found: Set<String> = []
        var at = 0
        while at < unknown.count {
            let batch = Array(unknown[at..<min(at + 200, unknown.count)])
            at += batch.count
            let relatives = batch.map { PathKey.relative($0, to: root) ?? $0 }
            let environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "GIT_OPTIONAL_LOCKS": "0"]
            lock.withLock { asks += 1 }
            // One path a line. A name with a line end in it is not asked about rightly, and is then watched.
            guard let data = Shell.output(git, ["-C", root, "-c", "core.quotePath=false", "check-ignore", "--"] + relatives, environment: environment, timeout: 5) else { continue }
            for part in data.split(separator: 0x0A) {
                if let relative = String(data: Data(part), encoding: .utf8) { found.insert(root + "/" + relative) }
            }
        }
        lock.lock()
        for path in unknown { answers[path] = found.contains(path) }
        // A new or changed .gitignore changes the answers.
        if answers.count > 20_000 { answers.removeAll() }
        lock.unlock()
        return out.union(found)
    }

    /// Forgets what git said, as after a `.gitignore` changed.
    public func forget() { lock.withLock { answers.removeAll() } }
}

/// A file of the project changed on disk.
public struct DiskChange: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// A file whose text is known: the hunks from what was known to what is there.
        case text(new: String, diff: LineDiff.Result)
        /// It is gone.
        case gone
        /// A file whose text is not known here changed. It is only marked.
        case touched
        /// A file whose text was known holds something now that is no text, and why.
        case refused(String)
    }

    public var path: String
    public var kind: Kind
    public var at: Date

    public init(path: String, kind: Kind, at: Date) {
        self.path = path
        self.kind = kind
        self.at = at
    }
}

/// Everything that changed since the last look, each file once.
public struct DiskBatch: Equatable, Sendable {
    /// The files whose text is known first, so what is open is on screen first.
    public var changes: [DiskChange] = []
    /// The folders whose entries are different now, for one update of the tree.
    public var folders: Set<String> = []
    /// The files that are new: made just now, not put in the place of one that was there.
    public var created: Set<String> = []
    /// What was passed over, and why, for the log.
    public var skipped: [String] = []
    /// When the first of it was heard.
    public var heard = Date()

    public var isEmpty: Bool { changes.isEmpty && folders.isEmpty }
}

/// Turns what the system says about paths into what changed in the project: it leaves
/// out what is ignored, takes each file once, reads the files whose text is known and
/// says the difference in lines. Nothing here is on the main thread.
public final class ProjectWatcher: @unchecked Sendable {
    public let root: String
    private let rules: IgnoreRules
    private let queue = DispatchQueue(label: "orchestrator.project-watcher", qos: .userInitiated)
    private let lock = NSLock()
    /// The text last known for each file that is open or changed lately.
    private var known: [String: String] = [:]
    private var watcher: FolderWatcher?
    private let onBatch: @Sendable (DiskBatch) -> Void
    /// How many files changed lately keep their text, beside the open ones.
    public static let recent = 64
    private var recentOrder: [String] = []
    private var pinned: Set<String> = []
    private let git: String
    /// The ignore rules of each folder that is watched beside the project's: a lane.
    private var laneRules: [String: IgnoreRules] = [:]

    /// The lane a path is in, with the path from its root. The deepest where one
    /// lane's folder lies in another's.
    private func lane(of path: String, in rules: [String: IgnoreRules]) -> (rules: IgnoreRules, relative: String)? {
        var best: (root: String, rules: IgnoreRules, relative: String)?
        for (root, rule) in rules {
            guard let relative = PathKey.relative(path, to: root), !relative.isEmpty, root.count > (best?.root.count ?? -1) else { continue }
            best = (root, rule, relative)
        }
        return best.map { ($0.rules, $0.relative) }
    }

    public init(root: String, git: String = "/usr/bin/git", onBatch: @escaping @Sendable (DiskBatch) -> Void) {
        self.root = PathKey.canonical(root)
        self.git = git
        rules = IgnoreRules(root: self.root, git: git)
        self.onBatch = onBatch
    }

    /// Starts to listen to the project's folder and to these beside it.
    public func start(also folders: [String] = []) {
        let watcher = FolderWatcher(queue: queue) { [weak self] events in
            guard let self else { return }
            let batch = self.process(events)
            if !batch.isEmpty || !batch.skipped.isEmpty { self.onBatch(batch) }
        }
        self.watcher = watcher
        if !watcher.watch([root] + folders) { Log.shared.error("the system refused to watch \(root)") }
    }

    public func stop() {
        watcher?.stop()
        watcher = nil
    }

    /// The folders that are watched beside the project's own, from now on: the
    /// lanes of the agents. The same folders again change nothing.
    public func also(_ folders: [String]) {
        // Each lane is a checkout with ignore rules of its own. What git said of one
        // that stays is kept.
        lock.withLock {
            var rules: [String: IgnoreRules] = [:]
            for folder in folders { rules[folder] = laneRules[folder] ?? IgnoreRules(root: folder, git: git) }
            laneRules = rules
        }
        guard let watcher, Array(watcher.roots.dropFirst()) != folders else { return }
        if !watcher.watch([root] + folders) { Log.shared.error("the system refused to watch \(folders.joined(separator: ", ")) beside \(root)") }
    }

    /// What is watched beside the project's own folder.
    public var alsoWatched: [String] { Array((watcher?.roots ?? []).dropFirst()) }

    /// A file is open with this text: its changes come as hunks from here on.
    public func track(_ path: String, text: String) {
        lock.withLock {
            known[path] = text
            pinned.insert(path)
        }
    }

    /// The file is closed. Its text is not kept for it any more.
    public func untrack(_ path: String) {
        lock.withLock {
            pinned.remove(path)
            known[path] = nil
            recentOrder.removeAll { $0 == path }
        }
    }

    /// The file is closed, and what it holds stays known like that of any file that
    /// changed lately, so its next change comes as hunks.
    public func release(_ path: String) {
        guard let text = lock.withLock({ () -> String? in
            pinned.remove(path)
            return known[path]
        }) else { return }
        remember(path, text)
    }

    /// The text the app itself is about to write, so its own write is no change.
    public func expect(_ path: String, text: String) {
        lock.withLock { if known[path] != nil || pinned.contains(path) { known[path] = text } }
    }

    public func knownText(_ path: String) -> String? { lock.withLock { known[path] } }

    /// One batch of what the system said, as what changed. Each file is looked at
    /// once, however often it was named.
    /// Whether a file was born in the last seconds. The system keeps saying "created"
    /// for a file for a while, so its own birth time is asked too.
    static func isYoung(_ path: String, now: Date) -> Bool {
        guard let born = (try? FileManager.default.attributesOfItem(atPath: path))?[.creationDate] as? Date else { return false }
        return abs(now.timeIntervalSince(born)) < 5
    }

    public func process(_ events: [FileEvent], now: Date = Date()) -> DiskBatch {
        var batch = DiskBatch()
        batch.heard = now
        var files: [String] = []
        var seen: Set<String> = []
        var rescan = false
        let lanes = lock.withLock { laneRules }
        // The files of each lane, to ask that lane's own rules about them.
        var inLanes: [ObjectIdentifier: (rules: IgnoreRules, files: [String])] = [:]
        for event in events {
            if event.mustRescan { rescan = true }
            let path = event.path
            guard let relative = PathKey.relative(path, to: root), !relative.isEmpty else {
                // A folder beside the project that is watched too (a lane). What is left out
                // by its name is judged from the lane's own root, so a lane that lies
                // under a folder called `target` or `dist` is not left out whole.
                guard event.changesContent, !event.isFolder else { continue }
                let found = lane(of: path, in: lanes)
                if IgnoreRules.byName(found?.relative ?? path) { continue }
                if let found, (found.relative as NSString).lastPathComponent == ".gitignore" { found.rules.forget() }
                guard seen.insert(path).inserted else { continue }
                files.append(path)
                if event.isCreated, Self.isYoung(path, now: now) { batch.created.insert(path) }
                if let found { inLanes[ObjectIdentifier(found.rules), default: (found.rules, [])].files.append(path) }
                continue
            }
            if IgnoreRules.byName(relative) {
                // The folder itself came or went: its row in the tree does. What is in
                // it is not looked at.
                if event.changesFolder, !IgnoreRules.byName((relative as NSString).deletingLastPathComponent) {
                    batch.folders.insert((path as NSString).deletingLastPathComponent)
                }
                continue
            }
            if (relative as NSString).lastPathComponent == ".gitignore" { rules.forget() }
            if event.changesFolder { batch.folders.insert((path as NSString).deletingLastPathComponent) }
            if event.isFolder { continue }
            guard event.changesContent else { continue }
            if seen.insert(path).inserted { files.append(path) }
            if event.isCreated, Self.isYoung(path, now: now) { batch.created.insert(path) }
        }
        if rescan {
            // Every file whose text is known is looked at again.
            for path in lock.withLock({ Array(known.keys) }) where seen.insert(path).inserted { files.append(path) }
            batch.folders.insert(root)
        }
        guard !files.isEmpty else { return batch }
        var ignored = rules.ignored(files.filter { $0.hasPrefix(root + "/") })
        for (rules, files) in inLanes.values { ignored.formUnion(rules.ignored(files)) }
        var marked: [DiskChange] = []
        for path in files where !ignored.contains(path) {
            let before = lock.withLock { known[path] }
            guard let before else {
                // Not known here: it is marked, and read once so its next change has hunks.
                var info = stat()
                if stat(path, &info) != 0 {
                    marked.append(DiskChange(path: path, kind: .gone, at: now))
                } else if info.st_mode & S_IFMT == S_IFREG {
                    switch FileText.read(path) {
                    case let .text(text):
                        remember(path, text)
                        marked.append(DiskChange(path: path, kind: .touched, at: now))
                    case let .refused(why):
                        batch.skipped.append("\((path as NSString).lastPathComponent): \(why)")
                    }
                }
                continue
            }
            switch FileText.read(path) {
            case let .text(text):
                guard text != before else { continue }
                let diff = LineDiff.edits(from: before, to: text)
                lock.withLock { known[path] = text }
                batch.changes.append(DiskChange(path: path, kind: .text(new: text, diff: diff), at: now))
            case let .refused(why):
                if !FileManager.default.fileExists(atPath: path) {
                    batch.changes.append(DiskChange(path: path, kind: .gone, at: now))
                } else {
                    batch.skipped.append("\((path as NSString).lastPathComponent): \(why)")
                    batch.changes.append(DiskChange(path: path, kind: .refused(why), at: now))
                }
            }
        }
        batch.changes.append(contentsOf: marked)
        return batch
    }

    /// Keeps the text of a file that changed lately, and lets the oldest of them go.
    private func remember(_ path: String, _ text: String) {
        lock.withLock {
            known[path] = text
            recentOrder.removeAll { $0 == path }
            recentOrder.append(path)
            while recentOrder.count > Self.recent {
                let old = recentOrder.removeFirst()
                if !pinned.contains(old) { known[old] = nil }
            }
        }
    }
}
