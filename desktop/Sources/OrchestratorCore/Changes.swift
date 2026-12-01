import Foundation

/// Which files of a repository differ from its last commit, without running
/// anything it names. `git` gets a folder of its own with a config of ours. From the
/// repository it has the objects and a copy of the index, which are data, and the
/// files. A filter or a monitor that .gitattributes or .git/config names is not known
/// there, so there is nothing to run.
public enum Changes {
    static let git = "/usr/bin/git"
    static let most = 500
    static let seconds = 10.0

    /// Nil when there is no repository, or it can not be read this way.
    public static func list(in cwd: String) -> [String]? {
        guard let repository = Repository(cwd) else { return nil }
        let own = FileManager.default.temporaryDirectory.appendingPathComponent("changes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: own) }
        do {
            for name in ["objects", "refs", "home"] {
                try FileManager.default.createDirectory(
                    at: own.appendingPathComponent(name), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            guard let head = repository.head() else { return nil }
            let isLong = head.count == 64
            try Data((head.isEmpty ? "ref: refs/heads/none\n" : head + "\n").utf8).write(to: own.appendingPathComponent("HEAD"))
            try Data("""
            [core]
            \trepositoryformatversion = \(isLong ? 1 : 0)
            \tbare = false
            \tignorecase = true
            \tprecomposeunicode = true
            \tfsmonitor = false
            \thooksPath = /dev/null

            """.utf8).write(to: own.appendingPathComponent("config"))
            if isLong { try Data("[extensions]\n\tobjectformat = sha256\n".utf8).append(to: own.appendingPathComponent("config")) }
            if let index = Plain.read(repository.folder.appendingPathComponent("index"), limit: 256 << 20) {
                try index.write(to: own.appendingPathComponent("index"))
            }
        } catch { return nil }
        let environment = [
            "PATH": "/usr/bin:/bin", "HOME": own.appendingPathComponent("home").path, "XDG_CONFIG_HOME": own.appendingPathComponent("home").path,
            "GIT_DIR": own.path, "GIT_WORK_TREE": repository.root.path, "GIT_INDEX_FILE": own.appendingPathComponent("index").path,
            "GIT_OBJECT_DIRECTORY": repository.common.appendingPathComponent("objects").path,
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_ATTR_NOSYSTEM": "1", "GIT_OPTIONAL_LOCKS": "0",
            "GIT_TERMINAL_PROMPT": "0", "GIT_NO_LAZY_FETCH": "1", "GIT_NO_REPLACE_OBJECTS": "1", "GIT_PAGER": "/bin/cat", "PAGER": "/bin/cat",
            "GIT_SSH_COMMAND": "/usr/bin/false", "GIT_ASKPASS": "/usr/bin/false", "GIT_EDITOR": "/usr/bin/false", "LC_ALL": "C",
        ]
        guard let data = run(
            ["status", "--porcelain=v1", "-z", "--untracked-files=normal", "--ignore-submodules=all", "--no-renames"],
            environment, in: repository.root)
        else { return nil }
        return listed(data)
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
    static func read(_ url: URL, limit: Int) -> Data? {
        let file = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit else { return nil }
        return try? handle.read(upToCount: limit) ?? Data()
    }
}

extension Data {
    fileprivate func append(to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: self)
    }
}
