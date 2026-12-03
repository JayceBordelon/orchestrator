import Foundation

public struct TerminalSize: Equatable, Sendable {
    public var cols: UInt16
    public var rows: UInt16
    public var cellWidth: UInt32
    public var cellHeight: UInt32

    public init(cols: UInt16, rows: UInt16, cellWidth: UInt32, cellHeight: UInt32) {
        self.cols = cols
        self.rows = rows
        self.cellWidth = cellWidth
        self.cellHeight = cellHeight
    }
}

/// Which server is behind a socket. Its file is made anew by every server.
public struct ServerIdentity: Equatable, Sendable {
    let inode: UInt64
    let created: Int

    public static func of(socket path: String) -> ServerIdentity? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return ServerIdentity(inode: UInt64(info.st_ino), created: info.st_birthtimespec.tv_sec)
    }
}

/// One terminal of the server, connected for as long as the object is open.
///
/// Connection loss is normal here: the stream reconnects by itself and the
/// first frame after it is complete. Keys typed meanwhile wait, and are only
/// delivered to the server they were typed for. A restarted server has new
/// shells in its panes, and old keys in a new shell could run anything.
public final class TerminalStream: @unchecked Sendable {
    public enum Event: Sendable {
        case connected
        case disconnected
        /// The server said no, or the terminal is gone. No reconnect.
        case ended(String?)
        case frame(full: Bool, Data)
        case keyboard(flags: UInt16, modifyOtherKeys: UInt8)
        case mouse(Bool)
        case bell
        case clipboard(String)
        case notice(String)
        case versionMismatch(server: UInt32)
    }

    static let queuedInputLimit = 64 * 1024
    /// Older keys were typed for a screen nobody sees any more.
    static let queuedInputAge: TimeInterval = 1
    public static let dropped = "The connection was away, so what you typed into the terminal was not sent."

    private let path: String
    private let target: String
    private let onEvents: @Sendable ([Event]) -> Void
    private let condition = NSCondition()
    private var size: TerminalSize
    private var socket: UnixSocket?
    private var live = false
    private var closed = false
    private var queued = Data()
    private var queuedFor: ServerIdentity?
    private var queuedSince: Date?
    private let keepsInput: Bool
    /// Tests have servers nobody knows.
    var identify: (String) -> ServerIdentity? = ServerIdentity.of(socket:)
    private let isWatched: Bool
    private let writer = DispatchQueue(label: "orchestrator.terminal.write", qos: .userInteractive)

    public init(
        location: RuntimeLocation, target: String, size: TerminalSize, keepsInput: Bool,
        onEvents: @escaping @Sendable ([Event]) -> Void
    ) {
        path = location.clientSocket
        isWatched = location.isWatched
        self.target = target
        self.size = size
        self.keepsInput = keepsInput
        self.onEvents = onEvents
    }

    public func start() {
        let thread = Thread { [self] in run() }
        thread.name = "orchestrator.terminal.\(target)"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    public func close() {
        condition.lock()
        closed = true
        let socket = self.socket
        let wasLive = live
        condition.broadcast()
        condition.unlock()
        writer.async {
            if wasLive { try? socket?.write(ClientMessage.detach.framed()) }
            socket?.shutdown()
        }
    }

    /// Keys wait for a connection that is away for a moment, unless they mean
    /// something only on the screen that is there now.
    public func input(_ data: Data, waits: Bool = true) {
        if isWatched { return }
        condition.lock()
        if !live {
            if queuedFor == nil { queuedFor = lastIdentity ?? identify(path) }
            let isFirst = queuedSince == nil
            if isFirst { queuedSince = Date() }
            let kept = keepsInput && waits && queued.count + data.count <= Self.queuedInputLimit
            if kept { queued.append(data) }
            condition.unlock()
            if !kept { onEvents([.notice(Self.dropped)]) }
            if isFirst { writer.asyncAfter(deadline: .now() + Self.queuedInputAge) { [weak self] in self?.dropOld() } }
            return
        }
        condition.unlock()
        var offset = data.startIndex
        // The server closes the connection over one megabyte in one message.
        while offset < data.endIndex {
            let end = min(offset + 512 * 1024, data.endIndex)
            send(.input(data.subdata(in: offset..<end)))
            offset = end
        }
    }

    /// What was typed a second ago was typed for another screen.
    private func dropOld() {
        condition.lock()
        let old = !live && queuedSince.map { Date().timeIntervalSince($0) >= Self.queuedInputAge - 0.01 } ?? false
        let had = old && !queued.isEmpty
        if old {
            queued = Data()
            queuedSince = nil
            queuedFor = nil
        }
        condition.unlock()
        if had { onEvents([.notice(Self.dropped)]) }
    }

    public func resize(_ new: TerminalSize) {
        condition.lock()
        let changed = new != size
        size = new
        let isLive = live
        condition.unlock()
        if changed && isLive {
            send(.resize(
                cols: new.cols, rows: new.rows, cellWidth: new.cellWidth, cellHeight: new.cellHeight))
        }
    }

    public func send(_ message: ClientMessage) {
        // Its own size is all a watcher says. The program's stays as it is.
        if isWatched { guard case .resize = message else { return } }
        // A picture does not wait, so it is said when it went nowhere.
        if case .clipboardImage = message {
            condition.lock()
            let isAway = !live
            condition.unlock()
            if isAway { return onEvents([.notice(Self.dropped)]) }
        }
        writer.async { [self] in
            condition.lock()
            let socket = live ? self.socket : nil
            condition.unlock()
            do {
                try socket?.write(message.framed())
            } catch {
                socket?.shutdown()
            }
        }
    }

    private var isClosed: Bool {
        condition.lock()
        defer { condition.unlock() }
        return closed
    }

    private func run() {
        var delay = 0.05
        // A runtime that is gone is tried again for as long as the host lives: each
        // failure is said once, not every second of the day, and the tries slow down.
        var told: String?
        while !isClosed {
            do {
                let again = try session()
                if !again {
                    // Nothing more goes there, and whoever has it says so.
                    condition.lock()
                    live = false
                    let socket = self.socket
                    self.socket = nil
                    condition.unlock()
                    socket?.shutdown()
                    return
                }
                delay = 0.05
                told = nil
            } catch {
                let said = "\(error)"
                if said != told { Log.shared.info("terminal \(target): \(said)") }
                told = said
            }
            condition.lock()
            let wasLive = live
            live = false
            socket = nil
            if !closed { condition.wait(until: Date().addingTimeInterval(delay)) }
            condition.unlock()
            if wasLive { onEvents([.disconnected]) }
            delay = min(delay * 2, told == nil ? 1 : 5)
        }
    }

    private var lastIdentity: ServerIdentity?

    /// One connection. False when there is no point in another.
    private func session() throws -> Bool {
        let socket = try UnixSocket.connect(path: path)
        let identity = identify(path)
        socket.setTimeout(read: 5, write: 5)
        condition.lock()
        if closed {
            condition.unlock()
            return false
        }
        self.socket = socket
        let size = self.size
        condition.unlock()
        try socket.write(ClientMessage.hello(
            version: Identity.clientProtocol, cols: size.cols, rows: size.rows,
            cellWidth: size.cellWidth, cellHeight: size.cellHeight).framed())

        var splitter = FrameSplitter()
        var welcomed = false
        while true {
            let frames = try splitter.push(try socket.read())
            var events: [Event] = []
            for frame in frames {
                switch try ServerMessage.decode(frame) {
                case let .welcome(version, error):
                    if version != Identity.clientProtocol {
                        onEvents([.versionMismatch(server: version)])
                        return false
                    }
                    if let error {
                        onEvents([.ended(error)])
                        return false
                    }
                    welcomed = true
                    socket.setTimeout(read: 0, write: 5)
                    let ask: ClientMessage = isWatched ? .observe(target: target) : .control(target: target, takeover: true)
                    try socket.write(ask.framed())
                    events.append(.connected)
                    becomeLive(socket, identity: identity, sent: size)
                case let .terminal(_, _, _, full, bytes):
                    events.append(.frame(full: full, bytes))
                case let .graphics(bytes):
                    events.append(.frame(full: false, bytes))
                case let .shutdown(reason):
                    if !events.isEmpty { onEvents(events) }
                    // The server going away is not the end of the terminal.
                    let ended = reason.map {
                        $0.contains("not found") || $0.contains("taken over") || $0 == "detached"
                            || $0.contains("terminal exited") || $0.contains("closed")
                    } ?? false
                    if ended {
                        onEvents([.ended(reason)])
                        return false
                    }
                    throw WireError.closed
                case let .notify(message, body):
                    events.append(.notice([message, body].compactMap { $0 }.joined(separator: ": ")))
                case let .clipboard(data): events.append(.clipboard(data))
                case let .mouseCapture(enabled): events.append(.mouse(enabled))
                case .bell: events.append(.bell)
                case let .keyboard(flags, level):
                    events.append(.keyboard(flags: flags, modifyOtherKeys: level))
                case .other: break
                }
            }
            if !welcomed && frames.isEmpty { continue }
            if !events.isEmpty { onEvents(events) }
        }
    }

    private func becomeLive(_ socket: UnixSocket, identity: ServerIdentity?, sent: TerminalSize) {
        condition.lock()
        live = true
        lastIdentity = identity
        let fresh = queuedSince.map { Date().timeIntervalSince($0) < Self.queuedInputAge } ?? false
        let pending = fresh && queuedFor != nil && queuedFor == identity ? queued : Data()
        let isLost = pending.isEmpty && !queued.isEmpty
        queued = Data()
        queuedSince = nil
        queuedFor = nil
        let now = size
        // In line before the lock is free, so no key typed now is before them.
        if now != sent {
            send(.resize(
                cols: now.cols, rows: now.rows, cellWidth: now.cellWidth, cellHeight: now.cellHeight))
        }
        if !pending.isEmpty { send(.input(pending)) }
        condition.unlock()
        // Typed for another server, so it goes nowhere and is not swallowed in silence.
        if isLost { onEvents([.notice(Self.dropped)]) }
    }
}
