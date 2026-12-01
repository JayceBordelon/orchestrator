import Foundation

/// Which files of a repository differ from its last commit, without running
/// anything it names. `git` gets a folder of its own, in a place only the person's own
/// programs write, and no config file at all. From the repository it has the objects
/// and a copy of the index, which are data, and the files. A filter or a monitor that
/// .gitattributes or .git/config names is not known there, so nothing can run.
public enum Changes {
    static let git = "/usr/bin/git"
    static let most = 500
    static let seconds = 10.0
    /// Says it where files are kept through a filter, which is not run.
    static let filtered = "Files that go through a filter are compared as they are."

    /// The app's own folder, or beside its runtime in a test run.
    public static var ownPlace: URL {
        let environment = ProcessInfo.processInfo.environment
        return MessageFile.directory(testRun: bundledTestDirectory ?? environment["ORCHESTRATOR_RT_DESKTOP_DIR"]).appendingPathComponent("changes")
    }

    /// Why there is no list, where that can be said.
    public static func why(_ cwd: String) -> String {
        guard let repository = Repository(cwd) else { return "This folder is in no repository." }
        if repository.head()?.count == 64 { return "This repository has long hashes (SHA-256), which are not compared here." }
        if repository.hasSplitIndex { return "This repository keeps its index in two files, which are not compared here." }
        return "This repository could not be read."
    }

    /// Nil when there is no repository, or it can not be read this way.
    public static func list(in cwd: String, place: URL = ownPlace, meanwhile: ((URL) -> Void)? = nil) -> [String]? {
        guard let repository = Repository(cwd), let head = repository.head(), head.count != 64, let own = OwnFolder(in: place) else { return nil }
        defer { own.remove() }
        // Made before anything is in it, filled by descriptor.
        guard own.folder("objects"), own.folder("refs"), own.folder("info"), own.folder("home"),
            own.write("HEAD", Data((head.isEmpty ? "ref: refs/heads/none\n" : head + "\n").utf8))
        else { return nil }
        let index = repository.folder.appendingPathComponent("index")
        switch Plain.look(index, limit: 256 << 20) {
        case .missing: break
        // Its date says which entries git has to look at anew.
        case let .file(data, date): guard own.write("index", data, date: date) else { return nil }
        case .unreadable: return nil
        }
        if case let .text(text) = SafeFiles.read(repository.common.appendingPathComponent("info/exclude")) { _ = own.write("info/exclude", Data(text.utf8)) }
        meanwhile?(own.url)
        // Whoever could write there would name a command before git reads.
        guard own.isWhole else { return nil }
        let environment = [
            "PATH": "/usr/bin:/bin", "HOME": own.path("home"), "XDG_CONFIG_HOME": own.path("home"),
            "GIT_DIR": own.url.path, "GIT_WORK_TREE": repository.root.path, "GIT_INDEX_FILE": own.path("index"),
            "GIT_OBJECT_DIRECTORY": repository.common.appendingPathComponent("objects").path,
            "GIT_CONFIG": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_ATTR_NOSYSTEM": "1", "GIT_OPTIONAL_LOCKS": "0",
            "GIT_TERMINAL_PROMPT": "0", "GIT_NO_LAZY_FETCH": "1", "GIT_NO_REPLACE_OBJECTS": "1", "GIT_PAGER": "/bin/cat", "PAGER": "/bin/cat",
            "GIT_SSH_COMMAND": "/usr/bin/false", "GIT_ASKPASS": "/usr/bin/false", "GIT_EDITOR": "/usr/bin/false", "LC_ALL": "C",
        ]
        var settings: [String] = []
        for (name, value) in [
            ("core.fsmonitor", "false"), ("core.hooksPath", "/dev/null"), ("core.ignoreCase", "true"), ("core.precomposeUnicode", "true"),
            ("core.fileMode", repository.hasModes ? "true" : "false"), ("core.untrackedCache", "false"), ("core.attributesFile", "/dev/null"),
        ] { settings += ["-c", "\(name)=\(value)"] }
        let data = run(
            settings + ["status", "--porcelain=v1", "-z", "--untracked-files=normal", "--ignore-submodules=all", "--no-renames"],
            environment, in: repository.root)
        guard let data, own.isWhole else { return nil }
        let lines = listed(data)
        return !lines.isEmpty && repository.hasFilters ? lines + [filtered] : lines
    }

    private static func run(_ arguments: [String], _ environment: [String: String], in folder: URL) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: git)
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = folder
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        // A disk that does not answer, or a pipe in the place of a file, is not waited for.
        let end = DispatchWorkItem { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: end)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        end.cancel()
        return process.terminationStatus == 0 && process.terminationReason == .exit ? data : nil
    }

    /// Each entry is its state and its path. A rename would have a second one.
    public static func listed(_ data: Data) -> [String] {
        var parts = data.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }[...], lines: [String] = []
        while let part = parts.popFirst(), lines.count < most {
            if part.hasPrefix("R") || part.hasPrefix("C") || part.dropFirst().hasPrefix("R"), let from = parts.popFirst() {
                lines.append(Text.clean("\(part), was \(from)"))
            } else {
                lines.append(Text.clean(part))
            }
        }
        return lines
    }

    /// Where a repository keeps what is needed, read from its files.
    private struct Repository {
        let root: URL
        /// With HEAD and the index. A worktree has one of its own.
        let folder: URL
        /// With the objects and the refs.
        let common: URL

        init?(_ cwd: String) {
            var at = URL(fileURLWithPath: cwd).standardizedFileURL
            for _ in 0..<40 {
                let dot = at.appendingPathComponent(".git")
                var isFolder: ObjCBool = false
                if FileManager.default.fileExists(atPath: dot.path, isDirectory: &isFolder) {
                    var folder = dot
                    if !isFolder.boolValue {
                        guard case let .text(text) = SafeFiles.read(dot, limit: 4096), text.hasPrefix("gitdir: "),
                            let line = text.split(separator: "\n").first
                        else { return nil }
                        folder = URL(fileURLWithPath: String(line.dropFirst("gitdir: ".count)), relativeTo: at).standardizedFileURL
                    }
                    var common = folder
                    if case let .text(text) = SafeFiles.read(folder.appendingPathComponent("commondir"), limit: 4096) {
                        common = URL(
                            fileURLWithPath: text.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: folder).standardizedFileURL
                    }
                    root = at
                    self.folder = folder
                    self.common = common
                    return
                }
                let parent = at.deletingLastPathComponent()
                if parent.path == at.path { return nil }
                at = parent
            }
            return nil
        }

        /// Read as text, never by git: whether the mode of a file counts here.
        var hasModes: Bool {
            guard case let .text(text) = SafeFiles.read(common.appendingPathComponent("config"), limit: 1 << 20) else { return true }
            return !text.split(separator: "\n").contains {
                $0.lowercased().filter { !$0.isWhitespace } == "filemode=false"
            }
        }

        var hasSplitIndex: Bool {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            return names.contains { $0.hasPrefix("sharedindex.") }
        }

        var hasFilters: Bool {
            [root.appendingPathComponent(".gitattributes"), common.appendingPathComponent("info/attributes")].contains {
                if case let .text(text) = SafeFiles.read($0) { text.contains("filter=") } else { false }
            }
        }

        /// The last commit, empty when there is none yet, nil when it can not be told.
        func head() -> String? {
            guard case let .text(text) = SafeFiles.read(folder.appendingPathComponent("HEAD"), limit: 4096) else { return nil }
            var now = text.trimmingCharacters(in: .whitespacesAndNewlines)
            for _ in 0..<5 {
                if Self.isHash(now) { return now }
                guard now.hasPrefix("ref: ") else { return nil }
                let name = String(now.dropFirst(5))
                guard name.hasPrefix("refs/"), !name.contains(".."), !name.contains("//"), name.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value != 127 }),
                    // Kept in tables, which only git can read.
                    name != "refs/heads/.invalid"
                else { return nil }
                switch SafeFiles.read(common.appendingPathComponent(name), limit: 4096) {
                case let .text(text): now = text.trimmingCharacters(in: .whitespacesAndNewlines)
                case .missing: return packed(name)
                default: return nil
                }
            }
            return nil
        }

        private func packed(_ name: String) -> String? {
            switch SafeFiles.read(common.appendingPathComponent("packed-refs"), limit: 16 << 20) {
            case let .text(text):
                for line in text.split(separator: "\n") where line.hasSuffix(" " + name) {
                    let hash = String(line.dropLast(name.count + 1))
                    return Self.isHash(hash) ? hash : nil
                }
                return ""
            case .missing: return ""
            default: return nil
            }
        }

        private static func isHash(_ text: String) -> Bool {
            (text.count == 40 || text.count == 64) && text.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
        }
    }
}

/// A plain file's bytes. Never waits on a pipe or a device.
enum Plain {
    enum Found { case missing, unreadable, file(Data, timespec) }

    static func look(_ url: URL, limit: Int) -> Found {
        let file = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return errno == ENOENT ? .missing : .unreadable }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit,
            let data = try? handle.read(upToCount: limit) ?? Data()
        else { return .unreadable }
        return .file(data, info.st_mtimespec)
    }
}

/// A folder that is made for one look, and everything in it, by descriptor. What was
/// put there since by another is seen.
private final class OwnFolder {
    let url: URL
    private let descriptor: Int32
    private var inside: Set<String> = []
    private var identity: (dev_t, ino_t) = (0, 0)

    init?(in place: URL) {
        try? FileManager.default.createDirectory(at: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let around = open(place.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard around >= 0 else { return nil }
        defer { close(around) }
        var info = stat()
        // The person's, and no other's to write.
        guard fstat(around, &info) == 0, info.st_uid == getuid(), fchmod(around, 0o700) == 0 else { return nil }
        let name = UUID().uuidString
        guard mkdirat(around, name, 0o700) == 0 else { return nil }
        descriptor = openat(around, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        // By its real path, so no link on the way to it can be another later.
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard descriptor >= 0, fstat(descriptor, &info) == 0, info.st_uid == getuid(), fcntl(descriptor, F_GETPATH, &path) == 0 else { return nil }
        identity = (info.st_dev, info.st_ino)
        url = URL(fileURLWithPath: String(cString: path))
    }

    deinit { if descriptor >= 0 { close(descriptor) } }

    func path(_ name: String) -> String { url.appendingPathComponent(name).path }

    func folder(_ name: String) -> Bool {
        inside.insert(name)
        return mkdirat(descriptor, name, 0o700) == 0
    }

    func write(_ name: String, _ data: Data, date: timespec? = nil) -> Bool {
        let file = openat(descriptor, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { return false }
        if !name.contains("/") { inside.insert(name) }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        guard (try? handle.write(contentsOf: data)) != nil else { return false }
        if let date {
            var times = [date, date]
            return futimens(file, &times) == 0
        }
        return true
    }

    /// Still the folder that was made, at its path, with nothing in it but what was put
    /// there. No config above all.
    var isWhole: Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_dev == identity.0, info.st_ino == identity.1, info.st_mode & 0o777 == 0o700,
            let names = try? FileManager.default.contentsOfDirectory(atPath: url.path)
        else { return false }
        return Set(names).isSubset(of: inside)
            && (try? FileManager.default.contentsOfDirectory(atPath: path("home")))?.isEmpty == true
    }

    func remove() { try? FileManager.default.removeItem(at: url) }
}
