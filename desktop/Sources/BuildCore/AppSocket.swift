import Darwin
import Foundation

/// Where the app is asked to show a page. One request and one answer, a line of
/// JSON each, and only from the orchestrator's own pane: who asks is said by the
/// kernel and judged by the runtime, never by the request.
public final class AppSocket: @unchecked Sendable {
    public struct Ask: Equatable, Sendable {
        public var page: String?
        public var name: String?
    }

    public enum Answer: Equatable, Sendable {
        case shown(page: String, found: Bool)
        case refused(code: String, message: String)
    }

    /// Whether the process of this number is the orchestrator's.
    public typealias Judge = @Sendable (pid_t) -> Bool
    public typealias Show = @Sendable (Ask) async -> Answer

    static let most = 64 * 1024
    private let path: String
    private let judge: Judge
    private let show: Show
    private let refused: @Sendable () -> Void
    private let lock = NSLock()
    private var listener: Int32 = -1
    private var inode: UInt64 = 0
    // Who asks and waits can not pile up threads here.
    private let slots = DispatchSemaphore(value: 4)

    public init(path: String, judge: @escaping Judge, show: @escaping Show, refused: @escaping @Sendable () -> Void = {}) {
        self.path = path
        self.judge = judge
        self.show = show
        self.refused = refused
    }

    deinit { stop() }

    /// Beside the runtime's own, as the command looks for it. Nil for a runtime that
    /// is only watched: nothing is written into its folder.
    public static func path(for location: RuntimeLocation) -> String? {
        location.isWatched ? nil : location.directory.appendingPathComponent("orchestrator-app.sock").path
    }

    /// False where another app has it, or it can not be made.
    @discardableResult
    public func start() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard listener < 0 else { return true }
        var info = stat()
        if lstat(path, &info) == 0 {
            // One that nothing answers on is left over. Anything else is not ours.
            guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == getuid(), !UnixSocket.accepts(path) else { return false }
            unlink(path)
        }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            Darwin.close(descriptor)
            return false
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        // Nobody can connect before it listens, and by then it is the user's alone.
        guard bound == 0, chmod(path, 0o600) == 0, listen(descriptor, 8) == 0, lstat(path, &info) == 0 else {
            Darwin.close(descriptor)
            return false
        }
        inode = UInt64(info.st_ino)
        listener = descriptor
        let thread = Thread { [weak self] in
            while true {
                let client = accept(descriptor, nil, nil)
                guard client >= 0 else { if errno == EINTR { continue } else { return } }
                guard let self else { Darwin.close(client); return }
                self.slots.wait()
                DispatchQueue.global(qos: .userInitiated).async {
                    self.serve(client)
                    self.slots.signal()
                }
            }
        }
        thread.name = "orchestrator.app-socket"
        thread.start()
        return true
    }

    public func stop() {
        lock.lock()
        defer { lock.unlock() }
        guard listener >= 0 else { return }
        var info = stat()
        // Not one that another app has made since.
        if lstat(path, &info) == 0, UInt64(info.st_ino) == inode { unlink(path) }
        shutdown(listener, SHUT_RDWR)
        Darwin.close(listener)
        listener = -1
    }

    private func serve(_ client: Int32) {
        defer { Darwin.close(client) }
        var on: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var limit = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        // Before a byte is read, so a process that ends meanwhile can not be another.
        let caller = Self.caller(client)
        let end = Date().addingTimeInterval(2)
        var data = Data(), buffer = [UInt8](repeating: 0, count: 8192)
        while !data.contains(0x0A) {
            let count = Darwin.read(client, &buffer, buffer.count)
            guard count > 0, Date() < end else { return }
            data.append(contentsOf: buffer[0..<count])
            guard data.count <= Self.most else { return }
        }
        let line = data.prefix { $0 != 0x0A }
        let request = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
        let id = (request?["id"] as? String).flatMap { $0.utf8.count <= 256 ? $0 : nil } ?? ""
        let answer = answer(request, caller)
        var object: [String: Any] = ["id": id]
        switch answer {
        case let .shown(page, found): object["result"] = ["type": "ui_shown", "page": page, "found": found] as [String: Any]
        case let .refused(code, message): object["error"] = ["code": code, "message": message]
        }
        guard var out = try? JSONSerialization.data(withJSONObject: object) else { return }
        out.append(0x0A)
        _ = out.withUnsafeBytes { Darwin.write(client, $0.baseAddress, $0.count) }
    }

    private func answer(_ request: [String: Any]?, _ caller: Caller?) -> Answer {
        guard let caller, judge(caller.pid), caller == Caller(caller.pid) else {
            refused()
            return .refused(code: "not_master", message: "Only the orchestrator can show a page.")
        }
        guard let request, request["method"] as? String == "ui.show", let params = request["params"] as? [String: Any],
            params["view"] as? String == "settings"
        else { return .refused(code: "unsupported", message: "The app does not know this view.") }
        var words: [String: String] = [:]
        for name in ["page", "name"] {
            guard let value = params[name], !(value is NSNull) else { continue }
            guard let word = value as? String, Self.isPlain(word) else {
                return .refused(code: "unsupported", message: "A page and a name are 1 to 256 bytes without control characters.")
            }
            words[name] = word
        }
        let ask = Ask(page: words["page"], name: words["name"])
        let done = DispatchSemaphore(value: 0), box = Box()
        Task {
            box.answer = await show(ask)
            done.signal()
        }
        _ = done.wait(timeout: .now() + 2)
        return box.answer ?? .refused(code: "busy", message: "The app did not answer in time.")
    }

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Answer?
        var answer: Answer? {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
    }

    static func isPlain(_ word: String) -> Bool {
        !word.isEmpty && word.utf8.count <= 256
            && word.unicodeScalars.allSatisfy { $0.properties.generalCategory != .control }
    }

    /// A process, and since when, so another that got its number is not taken for it.
    struct Caller: Equatable {
        let pid: pid_t
        let seconds: UInt64
        let micros: UInt64

        init?(_ pid: pid_t) {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_uid == getuid() else { return nil }
            self.pid = pid
            seconds = info.pbi_start_tvsec
            micros = info.pbi_start_tvusec
        }
    }

    private static func caller(_ client: Int32) -> Caller? {
        var user: uid_t = 0, group: gid_t = 0
        guard getpeereid(client, &user, &group) == 0, user == getuid() else { return nil }
        var pid: pid_t = 0, size = socklen_t(MemoryLayout<pid_t>.size)
        // 0 is SOL_LOCAL, 2 is LOCAL_PEERPID.
        guard getsockopt(client, 0, 2, &pid, &size) == 0 else { return nil }
        return Caller(pid)
    }
}

extension ApiClient {
    /// Whether the runtime says this process is the orchestrator's. Blocks.
    public func isOrchestrator(_ pid: pid_t) -> Bool {
        struct Reply: Decodable { var role: String }
        guard let data = try? callBlocking("agent.role", ["pid": Int(pid)], timeout: 1.5) else { return false }
        return (try? JSONDecoder().decode(Reply.self, from: data))?.role == "orchestrator"
    }
}
