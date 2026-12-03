import OrchestratorTestSupport
import XCTest

@testable import OrchestratorCore
@testable import OrchestratorUI

/// `project.open` on the app's own socket: what `orchestrator open` asks. Any
/// process of the same user may ask it, and nobody else.
final class ProjectSocketTests: XCTestCase {
    private var directory = ""

    override func setUp() {
        directory = "/tmp/ps\(UUID().uuidString.prefix(6))"
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: directory) }

    private var path: String { directory + "/orchestrator-app.sock" }

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var _opened: [String] = [], _judged = 0, _refused = 0, _shown = 0
        var opened: [String] { lock.withLock { _opened } }
        var judged: Int { lock.withLock { _judged } }
        var refused: Int { lock.withLock { _refused } }
        var shown: Int { lock.withLock { _shown } }
        func open(_ path: String) { lock.withLock { _opened.append(path) } }
        func judge() { lock.withLock { _judged += 1 } }
        func refuse() { lock.withLock { _refused += 1 } }
        func show() { lock.withLock { _shown += 1 } }
    }

    /// An app whose caller is never an orchestrator, as for a person's own shell.
    private func made(_ seen: Seen, answer: @escaping @Sendable (String) -> AppSocket.Answer = { .opened(path: $0) }) -> AppSocket {
        AppSocket(
            path: path, judge: { _ in seen.judge(); return false },
            show: { _ in seen.show(); return .shown(page: "orchestrator", found: true) },
            open: { seen.open($0); return answer($0) },
            refused: { seen.refuse() })
    }

    private func send(_ text: String) -> [String: Any]? {
        guard let socket = try? UnixSocket.connect(path: path) else { return nil }
        socket.setTimeout(read: 10, write: 2)
        try? socket.write(Data((text + "\n").utf8))
        var data = Data()
        while !data.contains(0x0A), let more = try? socket.read(), !more.isEmpty { data.append(more) }
        return (try? JSONSerialization.jsonObject(with: data.prefix { $0 != 0x0A })) as? [String: Any]
    }

    private func ask(_ path: Any) -> String {
        let request: [String: Any] = ["id": "cli:open", "method": "project.open", "params": ["path": path]]
        return String(data: try! JSONSerialization.data(withJSONObject: request), encoding: .utf8)!
    }

    private func code(_ answer: [String: Any]?) -> String? { (answer?["error"] as? [String: Any])?["code"] as? String }

    func testAProcessOfTheSameUserThatIsNoOrchestratorOpensAFolder() {
        let story = Story()
        story.given("the app's socket, and a caller that the runtime does not call an orchestrator")
        let seen = Seen(), socket = made(seen)
        XCTAssertTrue(socket.start())
        defer { socket.stop() }
        story.when("it asks to open /projects/alpha")
        let answer = send(ask("/projects/alpha"))
        story.expect(answer?["id"] as? String, "cli:open", "the answer carries the id of the request")
        let result = answer?["result"] as? [String: Any]
        story.expect(result?["type"] as? String, "project_opened", "the folder is opened")
        story.expect(result?["path"] as? String, "/projects/alpha", "the answer names the folder")
        story.expect(seen.opened, ["/projects/alpha"], "the app was asked to open exactly that folder, once")
        story.expect(seen.judged, 0, "the runtime was not asked who the caller is: no pane is needed to open a folder")
        story.expect(seen.refused, 0, "nothing was refused")
    }

    func testAPeerOfAnotherUserIsRefusedAndNothingIsOpened() {
        let story = Story()
        story.given("a socket where the kernel names another user for the connection (there is no second user in a test, so its answer is set)")
        for (who, peer) in [("another user", uid_t(getuid() + 1)), ("root", uid_t(0) == getuid() ? uid_t(1) : uid_t(0)), ("nobody the kernel names", nil as uid_t?)] {
            let seen = Seen(), socket = made(seen)
            socket.peerUser = { _ in peer }
            XCTAssertTrue(socket.start())
            story.when("\(who) asks to open a folder")
            let answer = send(ask("/projects/alpha"))
            story.expect(code(answer), "not_allowed", "\(who) is refused")
            story.expect(seen.opened, [], "\(who): nothing was opened")
            story.expect(seen.refused, 1, "\(who): the refusal is noted once")
            socket.stop()
        }
        story.then("the rule itself")
        story.expect(AppSocket.isSameUser(501, me: 501), true, "the same user is let in")
        story.expect(AppSocket.isSameUser(502, me: 501), false, "another user is not")
        story.expect(AppSocket.isSameUser(0, me: 501), false, "root is another user")
        story.expect(AppSocket.isSameUser(nil, me: 501), false, "a peer the kernel does not name is not let in")
    }

    func testTheKernelSaysThisUserForAConnectionOfThisProcess() throws {
        let story = Story()
        story.given("a real connection of this process to a real socket")
        var pair: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair), 0)
        defer { pair.forEach { close($0) } }
        story.expect(AppSocket.user(of: pair[0]), getuid(), "getpeereid names this user for the other end")
        story.expect(AppSocket.user(of: -1), nil, "what is no connection has no user")
    }

    func testAPathThatIsNotPlainAndAbsoluteIsRefusedBeforeTheAppSeesIt() {
        let story = Story()
        let seen = Seen(), socket = made(seen)
        XCTAssertTrue(socket.start())
        defer { socket.stop() }
        let long = "/" + String(repeating: "a", count: AppSocket.mostPath)
        for (what, value) in [
            ("a relative path", "projects/alpha" as Any), ("an empty path", ""), ("a path with a newline", "/projects/al\npha"),
            ("a path with an escape", "/projects/\u{1b}[31m"), ("a path longer than \(AppSocket.mostPath) bytes", long), ("a number", 7), ("a list", ["/a"]),
        ] {
            story.expect(code(send(ask(value))), "invalid_path", "\(what) is refused")
        }
        story.expect(code(send(#"{"id":"x","method":"project.open"}"#)), "invalid_path", "a request without a path is refused")
        story.expect(seen.opened, [], "the app was never asked to open anything")
        story.then("the longest path that is taken is taken")
        let most = "/" + String(repeating: "a", count: AppSocket.mostPath - 1)
        story.expect((send(ask(most))?["result"] as? [String: Any])?["type"] as? String, "project_opened", "a path of exactly \(AppSocket.mostPath) bytes")
    }

    func testWhatTheAppSaysOfTheFolderIsPassedOn() {
        let story = Story()
        let seen = Seen(), socket = made(seen) { _ in .refused(code: "not_a_folder", message: "/projects/a.txt is a file. A project is a folder.") }
        XCTAssertTrue(socket.start())
        defer { socket.stop() }
        let answer = send(ask("/projects/a.txt"))
        story.expect(code(answer), "not_a_folder", "the app's refusal is the answer")
        story.expect((answer?["error"] as? [String: Any])?["message"] as? String, "/projects/a.txt is a file. A project is a folder.", "with the app's own words")
    }

    func testShowingAPageStaysOnlyTheOrchestrators() {
        let story = Story()
        story.given("the same caller, which is no orchestrator")
        let seen = Seen(), socket = made(seen)
        XCTAssertTrue(socket.start())
        defer { socket.stop() }
        let answer = send(#"{"id":"x","method":"ui.show","params":{"view":"settings"}}"#)
        story.expect(code(answer), "not_master", "ui.show is still refused to anyone but an orchestrator")
        story.expect(seen.shown, 0, "no page was shown")
        story.expect(seen.judged, 1, "and for that the runtime was asked who the caller is")
    }

    func testAnAppThatOpensNoFoldersSaysSo() {
        let story = Story()
        let socket = AppSocket(path: path, judge: { _ in true }, show: { _ in .shown(page: "x", found: true) })
        XCTAssertTrue(socket.start())
        defer { socket.stop() }
        story.expect(code(send(ask("/projects/alpha"))), "unsupported", "without an opener the request is unsupported, not a crash and not a page")
    }
}
