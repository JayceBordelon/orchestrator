import Foundation
import XCTest

@testable import OrchestratorCore

/// A folder of files for one test, gone after it.
final class Scratch {
    let root: String

    init(_ files: [String: String]) {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("orch-progress-test-\(UUID().uuidString.prefix(8))").path
        for (path, text) in files { write(path, text) }
    }

    func write(_ path: String, _ text: String) {
        let full = (root as NSString).appendingPathComponent(path)
        try? FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: URL(fileURLWithPath: full))
    }

    deinit { try? FileManager.default.removeItem(atPath: root) }
}

final class ChangeKindTests: XCTestCase {
    func testAHonoServerSaysItsRoutesAreBackendAndItsTestsAreTests() {
        let scratch = Scratch(["package.json": #"{"dependencies":{"hono":"4"},"devDependencies":{"vitest":"3","@playwright/test":"1"}}"#])
        let facts = ProjectFacts.read(scratch.root)
        let kinds = [
            "src/routes/todos.ts": ChangeKind.backend, "src/app.ts": .backend, "src/store.ts": .backend, "src/db/schema.ts": .backend,
            "migrations/001_init.sql": .backend, "src/store.test.ts": .test, "e2e/todos.spec.ts": .test, "vitest.config.ts": .config,
            "package.json": .config, ".env": .config, "README.md": .docs, "playwright.config.ts": .config,
        ]
        for (path, kind) in kinds { XCTAssertEqual(ChangeKind.of(path, in: facts), kind, path) }
    }

    func testANextAppTellsItsPagesFromItsApi() {
        let scratch = Scratch(["package.json": #"{"dependencies":{"next":"15","react":"19"}}"#])
        let facts = ProjectFacts.read(scratch.root)
        XCTAssertEqual(ChangeKind.of("app/page.tsx", in: facts), .frontend)
        XCTAssertEqual(ChangeKind.of("app/api/todos/route.ts", in: facts), .backend)
        XCTAssertEqual(ChangeKind.of("pages/api/hello.ts", in: facts), .backend)
        XCTAssertEqual(ChangeKind.of("components/Button.tsx", in: facts), .frontend)
        XCTAssertEqual(ChangeKind.of("app/globals.css", in: facts), .frontend)
        XCTAssertEqual(ChangeKind.of("lib/data.server.ts", in: facts), .backend)
        XCTAssertEqual(ChangeKind.of("lib/format.ts", in: facts), .frontend)
    }

    func testAMonorepoAsksThePackageOfTheFile() {
        let scratch = Scratch([
            "package.json": #"{"workspaces":["apps/*"]}"#, "apps/web/package.json": #"{"dependencies":{"react":"19","vite":"6"}}"#,
            "apps/api/package.json": #"{"dependencies":{"express":"5"}}"#,
        ])
        let facts = ProjectFacts.read(scratch.root)
        XCTAssertEqual(ChangeKind.of("apps/web/src/lib/format.ts", in: facts), .frontend)
        XCTAssertEqual(ChangeKind.of("apps/api/src/lib/format.ts", in: facts), .backend)
        XCTAssertEqual(ChangeKind.of("apps/api/src/index.ts", in: facts), .backend)
        XCTAssertEqual(ChangeKind.of("apps/web/src/App.tsx", in: facts), .frontend)
    }

    func testSvelteKitAndOtherLanguages() {
        let scratch = Scratch(["package.json": #"{"devDependencies":{"@sveltejs/kit":"2","svelte":"5"}}"#])
        let facts = ProjectFacts.read(scratch.root)
        XCTAssertEqual(ChangeKind.of("src/routes/todos/+page.svelte", in: facts), .frontend)
        XCTAssertEqual(ChangeKind.of("src/routes/api/todos/+server.ts", in: facts), .backend)
        XCTAssertEqual(ChangeKind.of("src/routes/todos/+page.server.ts", in: facts), .backend)
        XCTAssertEqual(ChangeKind.of("api/users.py", in: facts), .backend)
        XCTAssertEqual(ChangeKind.of("tests/test_users.py", in: facts), .test)
        XCTAssertEqual(ChangeKind.of("pkg/users/users_test.go", in: facts), .test)
        XCTAssertEqual(ChangeKind.of("pkg/users/users.go", in: facts), .backend)
        XCTAssertEqual(ChangeKind.of("src/lib.rs", in: facts), .backend)
    }

    func testOnlyCodeAndTestsRunTests() {
        XCTAssertEqual(ChangeKind.allCases.filter(\.runsTests), [.backend, .shared, .test])
    }
}

final class RunnerDetectionTests: XCTestCase {
    func testFindsEveryRunnerByItsDependencyConfigOrScript() {
        let scratch = Scratch([
            "package.json": #"{"scripts":{"test":"vitest run","e2e":"playwright test"},"devDependencies":{"vitest":"3","@playwright/test":"1"}}"#,
            "vitest.config.ts": "", "playwright.config.ts": "",
            "server/package.json": #"{"scripts":{"test":"jest"}}"#,
            "tools/package.json": #"{"scripts":{"test":"node --test"}}"#,
            "py/pyproject.toml": "[tool.pytest.ini_options]\n", "svc/go.mod": "module example.com/svc\n",
            "crate/Cargo.toml": "[package]\nname = \"adder\"\n",
        ])
        let runners = TestRunner.detect(ProjectFacts.read(scratch.root))
        let said = runners.map { "\($0.kind.rawValue)@\($0.path)" }
        XCTAssertEqual(said, ["vitest@", "cargo-test@crate", "pytest@py", "jest@server", "go-test@svc", "node-test@tools", "playwright@"])
        XCTAssertEqual(runners.first?.config, "vitest.config.ts")
        XCTAssertEqual(runners.first?.script, "test")
        XCTAssertEqual(runners.last?.role, .e2e)
    }

    func testANodeProjectWithoutTestsHasNoRunner() {
        let scratch = Scratch(["package.json": #"{"dependencies":{"express":"5"}}"#])
        XCTAssertEqual(TestRunner.detect(ProjectFacts.read(scratch.root)), [])
    }
}

final class TestPlanTests: XCTestCase {
    static let api: [String: String] = [
        "package.json": #"{"dependencies":{"hono":"4"},"devDependencies":{"vitest":"3","@playwright/test":"1"}}"#,
        "playwright.config.ts": "export default defineConfig({ testDir: './e2e' })",
        "src/app.ts": "import todos from './routes/todos'\nimport users from './routes/users'\napp.get('/health', h)\napp.route('/todos', todos)\napp.route('/users', users)\n",
        "src/routes/todos.ts": "todos.get('/', list)\ntodos.patch('/:id/toggle', toggle)\n",
        "src/routes/users.ts": "users.get('/', list)\n",
        "src/store.ts": "export const x = 1\n",
        "e2e/todos.spec.ts": "await request.get('/todos')\n", "e2e/users.spec.ts": "await request.get('/users')\n",
        "e2e/health.spec.ts": "await request.get('/health')\n",
    ]

    func testARouteChangeRunsItsRelatedUnitsThenOnlyTheEndToEndTestsOfThatRoute() {
        let scratch = Scratch(Self.api)
        let facts = ProjectFacts.read(scratch.root)
        let steps = TestPlanner.plan(changed: ["src/routes/todos.ts"], facts: facts, runners: TestRunner.detect(facts))
        XCTAssertEqual(steps.map(\.runner.kind), [.vitest, .playwright])
        XCTAssertEqual(steps[0].scope, .related(["src/routes/todos.ts"]))
        XCTAssertEqual(steps[1].scope, .files(["e2e/todos.spec.ts"]))
        XCTAssertEqual(steps[1].reason, "End to end tests of /todos")
    }

    func testAChangeThatIsNoRouteRunsTheWholeEndToEndSuite() {
        let scratch = Scratch(Self.api)
        let facts = ProjectFacts.read(scratch.root)
        let steps = TestPlanner.plan(changed: ["src/store.ts"], facts: facts, runners: TestRunner.detect(facts))
        XCTAssertEqual(steps[1].scope, .all)
        XCTAssertEqual(steps[1].reason, "The end to end suite")
    }

    func testAFrontendOrDocsChangeRunsNothing() {
        let scratch = Scratch(Self.api)
        let facts = ProjectFacts.read(scratch.root)
        XCTAssertEqual(TestPlanner.plan(changed: ["README.md", "public/logo.svg"], facts: facts, runners: TestRunner.detect(facts)), [])
    }

    func testRoutesAreReadFromServersOfEveryKind() {
        let scratch = Scratch([
            "a.ts": "router.get('/api/users/:id', h)\napp.post(\"/api/login\", h)",
            "b.py": "@app.get(\"/items/{id}\")\ndef item(): pass\n@router.post('/orders')",
            "c.go": "mux.HandleFunc(\"GET /widgets/{id}\", h)",
            "app/api/todos/[id]/route.ts": "export async function GET() {}",
        ])
        XCTAssertEqual(ServerRoutes.of("a.ts", root: scratch.root), ["/api/login", "/api/users"])
        XCTAssertEqual(ServerRoutes.of("b.py", root: scratch.root), ["/items", "/orders"])
        XCTAssertEqual(ServerRoutes.of("c.go", root: scratch.root), ["/widgets"])
        XCTAssertEqual(ServerRoutes.of("app/api/todos/[id]/route.ts", root: scratch.root), ["/api/todos"])
        XCTAssertTrue(ServerRoutes.mentions("request.get(`/api/todos/${id}`)", "/api/todos"))
        XCTAssertFalse(ServerRoutes.mentions("request.get('/api/todosx')", "/api/todos"))
    }

    func testOtherRunnersChooseByTheirOwnUnits() {
        let scratch = Scratch([
            "pyproject.toml": "[tool.pytest.ini_options]\n", "app/users.py": "", "tests/test_users.py": "from app.users import create\n",
            "tests/test_orders.py": "import app.orders\n", "go.mod": "module example.com/svc\n", "pkg/users/users.go": "",
        ])
        let facts = ProjectFacts.read(scratch.root)
        let runners = TestRunner.detect(facts)
        let python = TestPlanner.plan(changed: ["app/users.py"], facts: facts, runners: runners)
        XCTAssertEqual(python.map(\.scope), [.files(["tests/test_users.py"])])
        let go = TestPlanner.plan(changed: ["pkg/users/users.go"], facts: facts, runners: runners)
        XCTAssertEqual(go.map(\.scope), [.packages(["./pkg/users"])])
    }

    func testCommandsUseTheProjectsOwnToolsWithTheirReporterAndAPortOfTheirOwn() throws {
        let scratch = Scratch(Self.api)
        let folder = URL(fileURLWithPath: scratch.root).appendingPathComponent(".run")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let facts = ProjectFacts.read(scratch.root)
        let steps = TestPlanner.plan(changed: ["src/routes/todos.ts"], facts: facts, runners: TestRunner.detect(facts))
        let events = folder.appendingPathComponent("events.ndjson")
        let vitest = try TestCommand.make(steps[0], root: scratch.root, folder: folder, events: events, port: 41234)
        XCTAssertEqual(vitest.arguments.prefix(5), ["npx", "--no-install", "vitest", "related", "--run"])
        XCTAssertTrue(vitest.arguments.contains("--reporter=\(folder.path)/vitest-reporter.mjs"))
        XCTAssertEqual(vitest.environment["PORT"], "41234")
        XCTAssertEqual(vitest.environment[Reporters.eventsVariable], events.path)
        let playwright = try TestCommand.make(steps[1], root: scratch.root, folder: folder, events: events, port: 41235)
        XCTAssertEqual(playwright.arguments.suffix(1), ["e2e/todos.spec.ts"])
        XCTAssertEqual(playwright.environment["DEBUG"], "pw:api")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("playwright-reporter.cjs").path))
    }

    func testAFileDatabaseOfTheProjectGetsAFreshOneInTheRunsFolder() {
        let scratch = Scratch([".env": "DATABASE_URL=file:./dev.db\nDB_PATH=./data.sqlite\nREDIS_URL=redis://x\n"])
        let folder = URL(fileURLWithPath: "/tmp/run")
        let environment = Isolation.databases(root: scratch.root, directory: scratch.root, folder: folder)
        XCTAssertEqual(environment, ["DATABASE_URL": "file:/tmp/run/test.db", "DB_PATH": "/tmp/run/test.db"])
        XCTAssertGreaterThan(Isolation.freePort(), 1023)
    }
}

final class RunReaderTests: XCTestCase {
    let reader = RunReader(root: "/tmp/orch-progress-api", base: "", runner: .vitest)

    func testAVitestFailureSaysExpectedAndActualAndTheLine() throws {
        let line = #"{"e":"end","file":"/private/tmp/orch-progress-api/src/routes/todos.test.ts","title":["todos routes","creates a todo"],"state":"failed","ms":14.5,"error":{"message":"expected 200 to be 201 // Object.is equality","expected":"201","actual":"200","stack":"AssertionError: expected 200 to be 201 // Object.is equality\n    at /private/tmp/orch-progress-api/src/routes/todos.test.ts:9:24\n    at file:///private/tmp/orch-progress-api/node_modules/@vitest/runner/dist/chunk-hooks.js:752:20"}}"#
        guard case .end(let test) = reader.event(Data(line.utf8)) else { return XCTFail("no end") }
        XCTAssertEqual(test.file, "src/routes/todos.test.ts")
        XCTAssertEqual(test.title, ["todos routes", "creates a todo"])
        XCTAssertEqual(test.state, .failed)
        XCTAssertEqual(test.seconds ?? 0, 0.0145, accuracy: 0.0001)
        XCTAssertEqual(test.failure?.summary, "Expected 201, got 200.")
        XCTAssertEqual(test.failure?.place, SourcePlace(file: "src/routes/todos.test.ts", line: 9, column: 24))
    }

    func testAPlaywrightApiTestKeepsItsRequestsAndTheAnswer() throws {
        let reader = RunReader(root: "/tmp/orch-progress-api", base: "", runner: .playwright)
        let line = #"{"e":"end","file":"/private/tmp/orch-progress-api/e2e/todos.spec.ts","title":["todos API","creates and lists a todo"],"line":4,"state":"failed","ms":31,"error":{"message":"Error: \u001b[2mexpect(\u001b[22m\u001b[31mreceived\u001b[39m\u001b[2m).\u001b[22mtoBe\u001b[2m(\u001b[22m\u001b[32mexpected\u001b[39m\u001b[2m) // Object.is equality\u001b[22m\n\nExpected: \u001b[32m201\u001b[39m\nReceived: \u001b[31m200\u001b[39m","file":"/private/tmp/orch-progress-api/e2e/todos.spec.ts","line":6,"column":30},"http":[{"method":"POST","url":"http://127.0.0.1:48124/todos","status":200,"statusText":"OK"}]}"#
        guard case .end(let test) = reader.event(Data(line.utf8)) else { return XCTFail("no end") }
        XCTAssertEqual(test.failure?.summary, "Expected 201, got 200.")
        XCTAssertEqual(test.failure?.expected, "201")
        XCTAssertEqual(test.failure?.actual, "200")
        XCTAssertEqual(test.failure?.place, SourcePlace(file: "e2e/todos.spec.ts", line: 6, column: 30))
        XCTAssertEqual(test.exchanges, [HTTPExchange(method: "POST", url: "http://127.0.0.1:48124/todos", status: 200, statusText: "OK")])
        XCTAssertEqual(test.exchanges.first?.path, "/todos")
        XCTAssertFalse(test.failure?.detail.contains("\u{1B}") ?? true)
    }

    func testToBeOKSaysTheStatusAndKeepsTheResponseText() {
        let reader = RunReader(root: "/r", base: "", runner: .playwright)
        let line = #"{"e":"end","file":"e2e/a.spec.ts","title":["a"],"state":"failed","error":{"message":"Error: expect(received).toBeOK()\n\nCall log:\n  - → GET http://127.0.0.1:5/todos\n  - ← 500 Internal Server Error\n\nResponse text:\n{\"error\":\"boom\"}"},"http":[{"method":"GET","url":"http://127.0.0.1:5/todos","status":500}]}"#
        guard case .end(let test) = reader.event(Data(line.utf8)) else { return XCTFail("no end") }
        XCTAssertEqual(test.failure?.summary, "The request answered 500 instead of a success.")
        XCTAssertEqual(test.exchanges.first?.response, #"{"error":"boom"}"#)
    }

    func testPlainAssertionsOfOtherRunners() {
        XCTAssertEqual(FailureWords.pair(in: "assert 500 == 200\n +  where 500 = resp.status_code")?.expected, "200")
        XCTAssertEqual(FailureWords.pair(in: "assert 500 == 200")?.actual, "500")
        XCTAssertEqual(FailureWords.pair(in: "Expected values to be strictly equal:\n\n3 !== 4\n")?.expected, "4")
        XCTAssertEqual(FailureWords.pair(in: "got 500, want 200")?.expected, "200")
        XCTAssertEqual(FailureWords.pair(in: "assertion `left == right` failed\n  left: 1\n right: 2")?.actual, "1")
    }

    func testGoTestJsonFollowsEachTestAndItsFailure() throws {
        let scratch = Scratch(["go.mod": "module example.com/svc\n"])
        var lines = GoTestLines(reader: RunReader(root: scratch.root, base: "", runner: .goTest))
        let input = [
            #"{"Action":"run","Package":"example.com/svc/users","Test":"TestCreate"}"#,
            #"{"Action":"output","Package":"example.com/svc/users","Test":"TestCreate","Output":"=== RUN   TestCreate\n"}"#,
            #"{"Action":"output","Package":"example.com/svc/users","Test":"TestCreate","Output":"    users_test.go:21: got 500, want 200\n"}"#,
            #"{"Action":"fail","Package":"example.com/svc/users","Test":"TestCreate","Elapsed":0.01}"#,
        ]
        let events = input.flatMap { lines.read(Data($0.utf8)) }
        guard case .begin(let begun) = events.first, case .end(let ended) = events.last else { return XCTFail("\(events)") }
        XCTAssertEqual(begun.file, "users")
        XCTAssertEqual(ended.failure?.summary, "got 500, want 200")
        XCTAssertEqual(ended.failure?.expected, "200")
        XCTAssertEqual(ended.failure?.place, SourcePlace(file: "users/users_test.go", line: 21))
    }

    func testCargoLinesSayPassesAtOnceAndFailuresWithTheirPanic() {
        var lines = CargoLines(reader: RunReader(root: "/r", base: "", runner: .cargoTest))
        let output = """
            running 2 tests
            test tests::adds ... ok
            test tests::subtracts ... FAILED

            failures:

            ---- tests::subtracts stdout ----
            thread 'tests::subtracts' panicked at src/lib.rs:12:9:
            assertion `left == right` failed
              left: 1
             right: 2

            failures:
                tests::subtracts

            test result: FAILED. 1 passed; 1 failed
            """
        var events = output.split(separator: "\n", omittingEmptySubsequences: false).flatMap { lines.read(String($0)) }
        events += lines.close()
        let ends = events.compactMap { event -> TestCase? in if case .end(let test) = event { return test } else { return nil } }
        XCTAssertEqual(ends.map(\.state), [.passed, .failed])
        XCTAssertEqual(ends[1].failure?.place, SourcePlace(file: "src/lib.rs", line: 12, column: 9))
        XCTAssertEqual(ends[1].failure?.expected, "2")
        XCTAssertEqual(ends[1].failure?.actual, "1")
    }

    func testADescribeBlockThatBeganIsNoTest() {
        var record = TestRunRecord(id: 1, started: Date(), trigger: [], steps: [], tests: [], problems: [], outcome: .running)
        record.take(.begin(TestCase(runner: .nodeTest, file: "t.js", title: ["sum"], state: .running)))
        record.take(.begin(TestCase(runner: .nodeTest, file: "t.js", title: ["sum", "adds"], state: .running)))
        record.take(.end(TestCase(runner: .nodeTest, file: "t.js", title: ["sum", "adds"], state: .passed)))
        XCTAssertEqual(record.tests.map(\.name), ["adds"])
        XCTAssertEqual(record.passed, 1)
    }

    func testAWorkspaceLikeCadenceRunsItsApiProjectAndItsE2eScriptOnItsOwnNode() throws {
        let scratch = Scratch([
            ".nvmrc": "24\n",
            "package.json": #"{"workspaces":["apps/api","apps/web"],"scripts":{"test:unit":"vitest run --project unit","test:e2e":"node scripts/e2e.mjs","test:e2e:json":"node scripts/e2e.mjs --reporter=json"},"devDependencies":{"vitest":"5","@playwright/test":"1"}}"#,
            "vitest.config.ts": "export default defineConfig({ test: { projects: [ { test: { name: \"unit\" } }, { test: { name: \"api\" } } ] } })",
            "playwright.config.ts": "export default defineConfig({ testDir: \"e2e\" })",
            "apps/api/package.json": #"{"name":"@cadence/api","dependencies":{"hono":"4"}}"#,
            "apps/api/src/routes/tasks.ts": "", "apps/web/package.json": #"{"dependencies":{"react":"19","vite":"8"}}"#, "e2e/board.spec.ts": "",
        ])
        let facts = ProjectFacts.read(scratch.root)
        let runners = TestRunner.detect(facts)
        XCTAssertEqual(runners.first?.projects, ["unit", "api"])
        XCTAssertEqual(runners.last?.script, "test:e2e")
        let steps = TestPlanner.plan(changed: ["apps/api/src/routes/tasks.ts"], facts: facts, runners: runners)
        XCTAssertEqual(steps.map(\.scope), [.related(["apps/api/src/routes/tasks.ts"]), .project("api"), .all])
        XCTAssertEqual(TestPlanner.plan(changed: ["apps/web/src/App.tsx"], facts: facts, runners: runners), [])
        let folder = URL(fileURLWithPath: scratch.root).appendingPathComponent(".run")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let e2e = try TestCommand.make(steps[2], root: scratch.root, folder: folder, events: folder.appendingPathComponent("e"), port: 1)
        XCTAssertEqual(e2e.arguments.prefix(5), ["npm", "run", "--silent", "test:e2e", "--"])
        let api = try TestCommand.make(steps[1], root: scratch.root, folder: folder, events: folder.appendingPathComponent("e"), port: 1)
        XCTAssertTrue(api.arguments.contains("--project"))
        let installed: [(version: [Int], bin: String)] = [([20, 19, 3], "/n/20"), ([24, 6, 0], "/n/24.6"), ([24, 14, 0], "/n/24.14"), ([22, 22, 0], "/n/22")]
        XCTAssertEqual(NodeVersion.bin(from: scratch.root + "/apps/api", root: scratch.root, installed: installed), "/n/24.14")
        scratch.write(".nvmrc", "v22.22\n")
        XCTAssertEqual(NodeVersion.bin(from: scratch.root, root: scratch.root, installed: installed), "/n/22")
        scratch.write(".nvmrc", "lts/*\n")
        XCTAssertNil(NodeVersion.bin(from: scratch.root, root: scratch.root, installed: installed))
    }
}
