import XCTest

@testable import OrchestratorCore

/// Stack detection and dev commands, against the fixture apps in Fixtures/live.
final class LiveStackTests: XCTestCase {
    static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures/live")

    func stack(_ name: String, near: String? = nil) -> LiveStack? {
        let folder = Self.fixtures.appendingPathComponent(name)
        if case let .success(stack) = StackDetector.detect(folder, near: near.map { folder.appendingPathComponent($0) }) { return stack }
        return nil
    }

    func testEachFrameworkIsKnownByItsDependencies() {
        let expected: [(String, LiveStack.Framework, LiveStack.PackageManager?, String?)] = [
            ("vite-react", .vite, .npm, "dev"), ("vite-objects", .vite, .yarn, "dev"), ("next-app", .next, .pnpm, "dev"),
            ("next-pages", .next, .yarn, "dev"), ("rr-config", .reactRouter, .bun, "dev"), ("remix-flat", .remix, .npm, "dev"),
            ("sveltekit", .svelteKit, .pnpm, "dev"), ("astro", .astro, .npm, "dev"), ("nuxt", .nuxt, .pnpm, "dev"),
            ("static", .staticHTML, nil, nil),
        ]
        for (name, framework, manager, script) in expected {
            let found = stack(name)
            XCTAssertEqual(found?.framework, framework, name)
            XCTAssertEqual(found?.packageManager, manager, name)
            XCTAssertEqual(found?.script, script, name)
        }
    }

    func testAFolderWithoutAFrontendSaysWhyInPlainWords() {
        let library = StackDetector.detect(Self.fixtures.appendingPathComponent("library"))
        XCTAssertEqual(library, .failure(.noFrontend("library")))
        XCTAssertEqual(LiveStackMiss.noFrontend("library").words, "library has no frontend to preview.")
        // `next start` serves a build, it is no dev server.
        XCTAssertEqual(StackDetector.detect(Self.fixtures.appendingPathComponent("no-script")), .failure(.noDevScript(.next)))
        XCTAssertEqual(StackDetector.detect(Self.fixtures.appendingPathComponent("not-there")), .failure(.noFolder))
    }

    func testAMonorepoPicksTheFrontendPackageTheAgentWorksIn() {
        // Nothing changed yet: the web looking app wins over docs, the api is no frontend.
        XCTAssertEqual(stack("monorepo")?.root.lastPathComponent, "web")
        XCTAssertEqual(stack("monorepo")?.installRoot.lastPathComponent, "monorepo", "the lock file is at the workspace root")
        // The agent writes in docs: docs is shown.
        XCTAssertEqual(stack("monorepo", near: "apps/docs/src/pages/index.astro")?.framework, .astro)
        XCTAssertEqual(stack("monorepo", near: "apps/docs/src/pages/index.astro")?.root.lastPathComponent, "docs")
        // A change in the api, which has no frontend, keeps the frontend of the workspace.
        XCTAssertEqual(stack("monorepo", near: "apps/api/server.js")?.root.lastPathComponent, "web")
        // pnpm-workspace.yaml names the members, the lock file the manager.
        let site = stack("pnpm-mono")
        XCTAssertEqual(site?.root.lastPathComponent, "site")
        XCTAssertEqual(site?.packageManager, .pnpm)
    }

    func testInstalledIsSeenInThePackageOrTheWorkspaceRoot() throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("live-stack-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        try FileManager.default.copyItem(at: Self.fixtures.appendingPathComponent("monorepo"), to: scratch)
        XCTAssertEqual(try XCTUnwrap(stackAt(scratch)).isInstalled, false)
        try FileManager.default.createDirectory(at: scratch.appendingPathComponent("node_modules"), withIntermediateDirectories: true)
        XCTAssertEqual(try XCTUnwrap(stackAt(scratch)).isInstalled, true, "hoisted node_modules at the workspace root count")
    }

    func stackAt(_ folder: URL) -> LiveStack? {
        if case let .success(stack) = StackDetector.detect(folder) { return stack }
        return nil
    }

    // MARK: Dev commands

    func withBin(_ name: String, _ binaries: [String], body: (LiveStack) throws -> Void) throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("live-cmd-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        try FileManager.default.copyItem(at: Self.fixtures.appendingPathComponent(name), to: scratch)
        let bin = scratch.appendingPathComponent("node_modules/.bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for binary in binaries {
            let file = bin.appendingPathComponent(binary)
            try "#!/bin/sh\n".write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        try body(XCTUnwrap(stackAt(scratch)))
    }

    func command(_ stack: LiveStack, port: Int = 41234, path: String = "/usr/bin:/bin") -> DevCommand? {
        if case let .success(command) = DevCommand.make(stack, port: port, environment: ["PATH": path, "NODE_ENV": "production"]) { return command }
        return nil
    }

    func testAPlainScriptRunsTheFrameworkStraightWithItsOwnPortFlags() throws {
        try withBin("vite-react", ["vite"]) { stack in
            let command = try XCTUnwrap(self.command(stack))
            XCTAssertTrue(command.executable.hasSuffix("node_modules/.bin/vite"))
            XCTAssertEqual(command.arguments, ["--port", "41234", "--strictPort", "--host", "127.0.0.1"])
            XCTAssertEqual(command.url.absoluteString, "http://127.0.0.1:41234/")
            XCTAssertEqual(command.environment["PORT"], "41234")
            XCTAssertEqual(command.environment["BROWSER"], "none", "no browser of its own opens")
            XCTAssertNil(command.environment["NODE_ENV"], "a production NODE_ENV of the shell would break a dev server")
            XCTAssertTrue(command.environment["PATH"]?.hasPrefix(stack.root.appendingPathComponent("node_modules/.bin").path) == true)
        }
        // `vite --open --port 3000`: its own port and --open give way to ours.
        try withBin("vite-objects", ["vite"]) { stack in
            XCTAssertEqual(try XCTUnwrap(self.command(stack)).arguments, ["--port", "41234", "--strictPort", "--host", "127.0.0.1"])
        }
        try withBin("next-app", ["next"]) { stack in
            XCTAssertEqual(try XCTUnwrap(self.command(stack)).arguments, ["dev", "--turbopack", "--port", "41234", "--hostname", "127.0.0.1"])
        }
        try withBin("next-pages", ["next"]) { stack in
            XCTAssertEqual(try XCTUnwrap(self.command(stack)).arguments, ["dev", "--port", "41234", "--hostname", "127.0.0.1"], "-p 3000 is dropped")
        }
        try withBin("astro", ["astro"]) { stack in
            XCTAssertEqual(try XCTUnwrap(self.command(stack)).arguments, ["dev", "--port", "41234", "--host", "127.0.0.1"])
        }
        try withBin("rr-config", ["react-router"]) { stack in
            XCTAssertEqual(try XCTUnwrap(self.command(stack)).arguments, ["dev", "--port", "41234", "--strictPort", "--host", "127.0.0.1"])
        }
        try withBin("sveltekit", ["vite"]) { stack in
            XCTAssertEqual(try XCTUnwrap(self.command(stack)).arguments, ["dev", "--port", "41234", "--strictPort", "--host", "127.0.0.1"])
        }
    }

    func testAScriptWithShellSyntaxRunsThroughThePackageManager() throws {
        let tools = FileManager.default.temporaryDirectory.appendingPathComponent("live-tools-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tools) }
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        for tool in ["npm", "pnpm"] {
            let file = tools.appendingPathComponent(tool)
            try "#!/bin/sh\n".write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        let composite = try XCTUnwrap(stack("composite"))
        let command = try XCTUnwrap(self.command(composite, path: tools.path))
        XCTAssertEqual(command.executable, tools.appendingPathComponent("npm").path)
        XCTAssertEqual(command.arguments, ["run", "dev", "--", "--port", "41234", "--hostname", "127.0.0.1"], "npm needs -- before the script's arguments")
        // Not installed and no binary: pnpm runs the script, with no -- (it would reach the script).
        let nuxt = try XCTUnwrap(stack("nuxt"))
        XCTAssertEqual(try XCTUnwrap(self.command(nuxt, path: tools.path)).arguments, ["run", "dev", "--port", "41234", "--host", "127.0.0.1"])
        // bun is not on this PATH: said in plain words.
        let bun = try XCTUnwrap(stack("rr-config"))
        XCTAssertEqual(DevCommand.make(bun, port: 1, environment: ["PATH": tools.path]), .failure(.missingTool("bun")))
        XCTAssertEqual(DevCommand.Miss.missingTool("bun").words, "bun is not installed on this Mac. It is needed to run this app.")
    }

    func testInstallRunsInTheFolderOfTheLockFile() throws {
        let tools = FileManager.default.temporaryDirectory.appendingPathComponent("live-tools-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tools) }
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        let npm = tools.appendingPathComponent("npm")
        try "#!/bin/sh\n".write(to: npm, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: npm.path)
        let web = try XCTUnwrap(stack("monorepo"))
        guard case let .success(install) = DevCommand.install(web, environment: ["PATH": tools.path]) else { return XCTFail("no install") }
        XCTAssertEqual(install.directory.lastPathComponent, "monorepo")
        XCTAssertEqual(install.arguments, ["install", "--no-audit", "--no-fund"], "never a global install")
    }

    func testFlagsTheCommandSaysItselfAreTakenOutOfTheScript() {
        XCTAssertEqual(DevCommand.strip(["--open", "--port", "3000", "--mode", "x"]), ["--mode", "x"])
        XCTAssertEqual(DevCommand.strip(["--port=3000", "--host", "--force"]), ["--force"], "a bare --host takes no value")
        XCTAssertEqual(DevCommand.strip(["dev", "-p", "3000", "-H", "0.0.0.0"]), ["dev"])
        XCTAssertNil(DevCommand.plainWords("NODE_OPTIONS=--inspect next dev"))
        XCTAssertNil(DevCommand.plainWords("vite && node x"))
        XCTAssertEqual(DevCommand.plainWords("vite  --force"), ["vite", "--force"])
    }

    func testAFreePortIsFreeAndAnswersOnlyWhenTaken() {
        let port = FreePort.pick()
        XCTAssertNotNil(port)
        XCTAssertFalse(FreePort.answers(port ?? 1))
    }
}
