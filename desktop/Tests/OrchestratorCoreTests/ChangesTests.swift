import XCTest

@testable import OrchestratorCore

/// What changed in an agent's folder, and that nothing of it runs.
final class ChangesTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")
    private var ran: URL { folder.appendingPathComponent("../ran-\(folder.lastPathComponent)").standardizedFileURL }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("changes-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.removeItem(at: ran)
    }

    @discardableResult
    private func git(_ arguments: [String], in place: URL? = nil) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", (place ?? folder).path, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false"] + arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    private func put(_ name: String, _ text: String, in place: URL? = nil) throws {
        let url = (place ?? folder).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// With one commit of three files.
    private func repository() throws {
        try git(["init", "-q", "-b", "main"])
        for name in ["a.txt", "b.txt", "dir/c.txt"] { try put(name, name) }
        try git(["add", "."])
        try git(["commit", "-q", "-m", "one"])
    }

    /// What git itself says, where the repository is our own.
    private func said(_ place: URL? = nil) throws -> [String] {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", (place ?? folder).path, "status", "--porcelain=v1", "-z", "--untracked-files=normal", "--ignore-submodules=all", "--no-renames"]
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Changes.listed(data)
    }

    // MARK: It is the same as git's own

    func testItSaysWhatGitSays() throws {
        try repository()
        XCTAssertEqual(Changes.list(in: folder.path), [])
        try put("a.txt", "changed")
        try put("new.txt", "x")
        try put("staged.txt", "x")
        try git(["add", "staged.txt"])
        try FileManager.default.removeItem(at: folder.appendingPathComponent("b.txt"))
        try put(".gitignore", "ignored\n")
        try put("ignored", "x")
        let found = Changes.list(in: folder.path)
        XCTAssertEqual(found, try said())
        XCTAssertEqual(found?.contains(" M a.txt"), true)
        XCTAssertEqual(found?.contains(" D b.txt"), true)
        XCTAssertEqual(Changes.list(in: folder.appendingPathComponent("dir").path), found, "from inside of it")
        // Refs and objects that are packed, and a branch with a folder in its name.
        try git(["checkout", "-q", "-b", "feature/deep"])
        try git(["pack-refs", "--all"])
        try git(["gc", "-q"])
        XCTAssertEqual(Changes.list(in: folder.path), try said())
        // No branch.
        try git(["checkout", "-q", "--detach"])
        XCTAssertEqual(Changes.list(in: folder.path), try said())
    }

    func testARepositoryWithoutACommitAndNone() throws {
        XCTAssertNil(Changes.list(in: "/"))
        try git(["init", "-q"])
        try put("a", "a")
        try git(["add", "a"])
        try put("b", "b")
        XCTAssertEqual(Changes.list(in: folder.path), try said())
    }

    func testAWorktreeAndLongHashes() throws {
        try repository()
        let tree = folder.appendingPathComponent("../tree-\(folder.lastPathComponent)").standardizedFileURL
        defer { try? FileManager.default.removeItem(at: tree) }
        try git(["worktree", "add", "-q", "-b", "other", tree.path])
        try put("a.txt", "in the tree", in: tree)
        XCTAssertEqual(Changes.list(in: tree.path), try said(tree))
        XCTAssertEqual(Changes.list(in: tree.path), [" M a.txt"])
        let long = folder.appendingPathComponent("long")
        try FileManager.default.createDirectory(at: long, withIntermediateDirectories: true)
        if try git(["init", "-q", "--object-format=sha256"], in: long) == 0 {
            try put("a", "a", in: long)
            try git(["add", "a"], in: long)
            try git(["commit", "-q", "-m", "one"], in: long)
            try put("a", "b", in: long)
            XCTAssertEqual(Changes.list(in: long.path), [" M a"])
        }
    }

    func testItWritesNothing() throws {
        try repository()
        try put("a.txt", "changed")
        func marks() throws -> [String] {
            let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)!.allObjects as! [URL]
            return try all.map {
                let info = try FileManager.default.attributesOfItem(atPath: $0.path)
                return "\($0.path) \(info[.size]!) \((info[.modificationDate] as! Date).timeIntervalSince1970)"
            }.sorted()
        }
        let before = try marks()
        XCTAssertNotNil(Changes.list(in: folder.path))
        XCTAssertEqual(try marks(), before)
    }

    // MARK: Nothing of it runs

    /// Every way a repository has to name a command.
    func testARepositoryCanNotRunACommand() throws {
        let hook = "#!/bin/sh\necho x >> '\(ran.path)'\ncat\n"
        let settings: [(String, [(String, String)], [String: String])] = [
            ("filter", [("filter.x.clean", "HOOK"), ("filter.x.smudge", "HOOK"), ("filter.x.required", "true")], [".gitattributes": "* filter=x\n"]),
            ("filter process", [("filter.x.process", "HOOK"), ("filter.x.required", "true")], [".gitattributes": "* filter=x\n"]),
            ("fsmonitor", [("core.fsmonitor", "HOOK")], [:]),
            ("fsmonitor v2", [("core.fsmonitor", "HOOK"), ("core.fsmonitorHookVersion", "2")], [:]),
            ("textconv", [("diff.x.textconv", "HOOK"), ("diff.x.command", "HOOK")], [".gitattributes": "* diff=x\n"]),
            ("external diff", [("diff.external", "HOOK")], [:]),
            ("merge driver", [("merge.x.driver", "HOOK")], [".gitattributes": "* merge=x\n"]),
            ("ssh", [("core.sshCommand", "HOOK"), ("remote.origin.url", "ssh://example.invalid/x"), ("remote.origin.promisor", "true"), ("extensions.partialClone", "origin")], [:]),
            ("hooks", [("core.hooksPath", "HOOKS")], [:]),
            ("pager", [("core.pager", "HOOK"), ("pager.status", "HOOK")], [:]),
            ("alias", [("alias.status", "!HOOK")], [:]),
            ("editor and askpass", [("core.editor", "HOOK"), ("core.askPass", "HOOK"), ("credential.helper", "!HOOK")], [:]),
            ("gpg", [("gpg.program", "HOOK"), ("status.showSignature", "true"), ("log.showSignature", "true")], [:]),
            ("attributes elsewhere", [("core.attributesFile", "ATTRIBUTES"), ("filter.x.clean", "HOOK")], [:]),
            ("worktree config", [("extensions.worktreeConfig", "true")], ["//config.worktree": "[core]\n\tfsmonitor = HOOK\n[filter \"x\"]\n\tclean = HOOK\n", ".gitattributes": "* filter=x\n"]),
            ("include", [("include.path", "INCLUDED")], [".gitattributes": "* filter=x\n"]),
            ("include if", [("includeIf.gitdir:/.path", "INCLUDED")], [".gitattributes": "* filter=x\n"]),
            ("other work tree", [("core.worktree", "/")], [:]),
        ]
        for (what, config, files) in settings {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: ran)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try repository()
            let dot = folder.appendingPathComponent(".git")
            let script = dot.appendingPathComponent("evil.sh")
            for name in ["evil.sh", "hooks2/post-index-change", "hooks2/pre-commit", "hooks/post-index-change", "hooks/fsmonitor-watchman"] {
                try put(name, hook, in: dot)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dot.appendingPathComponent(name).path)
            }
            try put("attributes", "* filter=x\n", in: dot)
            try put("included", "[filter \"x\"]\n\tclean = \(script.path)\n[core]\n\tfsmonitor = \(script.path)\n", in: dot)
            func real(_ text: String) -> String {
                text.replacingOccurrences(of: "HOOKS", with: dot.appendingPathComponent("hooks2").path).replacingOccurrences(of: "HOOK", with: script.path)
                    .replacingOccurrences(of: "ATTRIBUTES", with: dot.appendingPathComponent("attributes").path)
                    .replacingOccurrences(of: "INCLUDED", with: dot.appendingPathComponent("included").path)
            }
            for (name, text) in files {
                if name.hasPrefix("//") { try put(String(name.dropFirst(2)), real(text), in: dot) } else { try put(name, text) }
            }
            // The file is written by hand: git itself may already run what is in it.
            var lines = try String(contentsOf: dot.appendingPathComponent("config"), encoding: .utf8)
            for (key, value) in config {
                let parts = key.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
                let section = parts.count > 2 ? "[\(parts[0]) \"\(parts[1..<(parts.count - 1)].joined(separator: "."))\"]" : "[\(parts[0])]"
                lines += "\(section)\n\t\(parts.last!) = \(real(value))\n"
            }
            try put("config", lines, in: dot)
            // A change of the same size, so its content has to be looked at.
            try put("a.txt", "A.txt")
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: folder.appendingPathComponent("a.txt").path)
            let found = Changes.list(in: folder.path)
            XCTAssertFalse(FileManager.default.fileExists(atPath: ran.path), "\(what) ran")
            XCTAssertEqual(found?.contains(" M a.txt"), true, "\(what): \(found ?? ["nothing"])")
        }
    }

    /// The test above can tell: with git as it is, a filter does run.
    func testTheProofWouldSeeACommand() throws {
        try repository()
        let script = folder.appendingPathComponent(".git/evil.sh")
        try put(".git/evil.sh", "#!/bin/sh\necho x >> '\(ran.path)'\ncat\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try git(["config", "filter.x.clean", script.path])
        try put(".gitattributes", "* filter=x\n")
        try put("a.txt", "A.txt")
        _ = try said()
        XCTAssertTrue(FileManager.default.fileExists(atPath: ran.path))
    }

    /// A repository inside, as a submodule or as it is.
    func testOneInsideOfItRunsNothing() throws {
        try repository()
        let inside = folder.appendingPathComponent("inside")
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        try git(["init", "-q"], in: inside)
        try put("x", "x", in: inside)
        try git(["add", "x"], in: inside)
        try git(["commit", "-q", "-m", "x"], in: inside)
        try git(["add", "inside"])
        try git(["commit", "-q", "-m", "sub"])
        try put("evil.sh", "#!/bin/sh\necho x >> '\(ran.path)'\ncat\n", in: inside.appendingPathComponent(".git"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: inside.appendingPathComponent(".git/evil.sh").path)
        let evil = inside.appendingPathComponent(".git/evil.sh").path
        for (key, value) in [("core.fsmonitor", evil), ("filter.x.clean", evil)] { try git(["config", key, value], in: inside) }
        try put(".gitattributes", "* filter=x\n", in: inside)
        try put("x", "y", in: inside)
        try put("a.txt", "changed")
        try? FileManager.default.removeItem(at: ran)
        XCTAssertEqual(Changes.list(in: folder.path), [" M a.txt"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: ran.path))
    }

    /// Files that are no files, and text that is no ref.
    func testHostileFilesEndInNothing() throws {
        for (name, text) in [("HEAD", "ref: ../../../etc/passwd"), ("HEAD", "ref: refs/../../x"), ("HEAD", "junk"), ("HEAD", "ref: refs/heads/.invalid"), ("index", "junk")] {
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try repository()
            try put(".git/\(name)", text)
            XCTAssertNil(Changes.list(in: folder.path), "\(name) \(text)")
        }
        for name in [".git", ".git/HEAD", ".git/index", ".git/packed-refs"] {
            try? FileManager.default.removeItem(at: folder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try repository()
            let url = folder.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: url)
            XCTAssertEqual(mkfifo(url.path, 0o600), 0)
            let done = expectation(description: name), place = folder.path
            Thread { _ = Changes.list(in: place); done.fulfill() }.start()
            wait(for: [done], timeout: 5)
        }
    }
}
