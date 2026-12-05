import Darwin
import Foundation

/// One runner's program, run in a session of its own so that it ends with everything
/// it started (servers of Playwright included). Its output goes to a log, its results
/// come as `RunEvent`s while it runs.
final class TestProcess: @unchecked Sendable {
    let command: TestCommand
    let events: URL
    let log: URL
    let reader: RunReader
    private let lock = NSLock()
    private var pid: pid_t = 0
    private var ended = false

    init(command: TestCommand, events: URL, log: URL, reader: RunReader) {
        self.command = command
        self.events = events
        self.log = log
        self.reader = reader
    }

    /// Runs to its end, blocks. `onEvent` hears each result, `onOutput` each line of output.
    /// Nil when it could not start, with why.
    func run(environment base: [String: String], onEvent: (RunEvent) -> Void, onOutput: (String) -> Void) -> (status: Int32?, why: String?) {
        FileManager.default.createFile(atPath: events.path, contents: nil)
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let logHandle = try? FileHandle(forWritingTo: log)
        defer { try? logHandle?.close() }
        var pipes: [Int32] = [0, 0]
        guard pipe(&pipes) == 0 else { return (nil, "No pipe for its output.") }
        let (reading, writing) = (pipes[0], pipes[1])
        defer { close(reading) }
        _ = fcntl(reading, F_SETFD, FD_CLOEXEC)
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addchdir_np(&actions, command.directory)
        posix_spawn_file_actions_adddup2(&actions, writing, 1)
        posix_spawn_file_actions_adddup2(&actions, writing, 2)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var environment = base.merging(command.environment) { _, new in new }
        if !command.pathFirst.isEmpty {
            environment["PATH"] = (command.pathFirst + [environment["PATH"] ?? "/usr/bin:/bin"]).joined(separator: ":")
        }
        var words: [UnsafeMutablePointer<CChar>?] = ([command.executable] + command.arguments).map { strdup($0) } + [nil]
        var values: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (words + values).forEach { free($0) } }
        var child: pid_t = 0
        let started = posix_spawn(&child, command.executable, &actions, &attributes, &words, &values)
        close(writing)
        guard started == 0 else { return (nil, "\(command.executable) did not start: \(String(cString: strerror(started))).") }
        lock.withLock { pid = child }
        if lock.withLock({ ended }) { kill(-child, SIGTERM) }

        var go = GoTestLines(reader: reader)
        var cargo = CargoLines(reader: reader)
        var pending = Data(), eventsRead: UInt64 = 0, eventsPending = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        func readEvents() {
            guard command.reading == .events, let handle = try? FileHandle(forReadingFrom: events) else { return }
            defer { try? handle.close() }
            try? handle.seek(toOffset: eventsRead)
            let data = handle.readDataToEndOfFile()
            eventsRead += UInt64(data.count)
            eventsPending.append(data)
            while let newline = eventsPending.firstIndex(of: 0x0A) {
                let line = eventsPending[eventsPending.startIndex..<newline]
                eventsPending.removeSubrange(eventsPending.startIndex...newline)
                if let event = reader.event(Data(line)) { onEvent(event) }
            }
        }
        func lines(_ data: Data) {
            pending.append(data)
            while let newline = pending.firstIndex(of: 0x0A) {
                let line = Data(pending[pending.startIndex..<newline])
                pending.removeSubrange(pending.startIndex...newline)
                handle(line)
            }
        }
        func handle(_ line: Data) {
            switch command.reading {
            case .events: onOutput(String(decoding: line, as: UTF8.self))
            case .goJSON:
                let found = go.read(line)
                if found.isEmpty, line.first != UInt8(ascii: "{") { onOutput(String(decoding: line, as: UTF8.self)) }
                found.forEach(onEvent)
                if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any], object["Action"] as? String == "output", let text = object["Output"] as? String {
                    onOutput(text.trimmingCharacters(in: .newlines))
                }
            case .cargoLines:
                let text = String(decoding: line, as: UTF8.self)
                onOutput(text)
                cargo.read(text).forEach(onEvent)
            }
        }
        var status: Int32 = 0
        var reaped = false
        var exitedAt: Date?
        while true {
            // A child it left holding the output does not keep the run open.
            if !reaped, waitpid(child, &status, WNOHANG) == child {
                reaped = true
                exitedAt = Date()
            }
            if let exitedAt, Date().timeIntervalSince(exitedAt) > 1.5 {
                kill(-child, SIGKILL)
                break
            }
            var wait = pollfd(fd: reading, events: Int16(POLLIN), revents: 0)
            let ready = poll(&wait, 1, 150)
            if ready < 0, errno == EINTR { continue }
            if ready > 0 {
                let count = Darwin.read(reading, &buffer, buffer.count)
                if count > 0 {
                    let data = Data(buffer[0..<count])
                    logHandle?.write(data)
                    lines(data)
                } else if count == 0 || errno != EINTR {
                    break
                }
            }
            readEvents()
        }
        if !pending.isEmpty { handle(pending) }
        readEvents()
        if command.reading == .cargoLines { cargo.close().forEach(onEvent) }
        if !reaped { while waitpid(child, &status, 0) < 0, errno == EINTR {} }
        // What it started and left behind goes with it.
        kill(-child, SIGKILL)
        lock.withLock { pid = 0 }
        let exited = (status & 0x7F) == 0 ? (status >> 8) & 0xFF : 128 + (status & 0x7F)
        return (exited, nil)
    }

    /// Ends it and all it started: politely, then for good a moment later.
    func stop() {
        let child: pid_t = lock.withLock {
            ended = true
            return pid
        }
        guard child > 0 else { return }
        kill(-child, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.lock.withLock({ self.pid }) == child else { return }
            kill(-child, SIGKILL)
        }
    }
}
