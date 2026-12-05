import Darwin
import Foundation

/// A program of the app's that runs long (a dev server, an install), in a process group
/// of its own so that it and every child it starts end together. It ends by itself when
/// the app goes away, even when the app crashed: a small shell beside it waits on a pipe
/// only the app holds, and ends the whole group when that pipe closes.
public final class ChildProcess: @unchecked Sendable {
    public let pid: pid_t
    /// The output of the program, stdout and stderr together, in chunks as they come.
    private let onOutput: @Sendable (Data) -> Void
    private let onExit: @Sendable (Int32) -> Void
    private let lifeline: Int32
    private var readSource: DispatchSourceRead?
    private var exitSource: DispatchSourceProcess?
    private let queue = DispatchQueue(label: "orchestrator.live.child")
    private var ended = false

    /// Nil where it did not start (`error` says why).
    public static func start(
        _ command: DevCommand, onOutput: @escaping @Sendable (Data) -> Void, onExit: @escaping @Sendable (Int32) -> Void
    ) -> Result<ChildProcess, ChildProcessError> {
        var output: [Int32] = [0, 0], life: [Int32] = [0, 0]
        guard pipe(&output) == 0 else { return .failure(.spawn(errno)) }
        guard pipe(&life) == 0 else {
            close(output[0])
            close(output[1])
            return .failure(.spawn(errno))
        }
        for fd in output + life { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, life[0], 0)
        posix_spawn_file_actions_adddup2(&actions, output[1], 1)
        posix_spawn_file_actions_adddup2(&actions, output[1], 2)
        posix_spawn_file_actions_addchdir_np(&actions, command.directory.path)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attributes, 0)
        // The program runs with no input. The reader is the lifeline: at the end of its
        // input (the app is gone or let it go) the whole group is ended.
        // A list in the background reads /dev/null unless told otherwise, so the lifeline
        // is kept as fd 3 and the reader is pointed at it.
        let script = "exec 3<&0; \"$@\" </dev/null 3<&- & c=$!; (read _ <&3; kill -TERM 0) & wait $c; s=$?; trap '' TERM; kill -TERM 0 2>/dev/null; exit $s"
        let words = ["/bin/sh", "-c", script, "sh", command.executable] + command.arguments
        var argv: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) } + [nil]
        var envp: [UnsafeMutablePointer<CChar>?] = command.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        let started = posix_spawn(&pid, "/bin/sh", &actions, &attributes, &argv, &envp)
        close(output[1])
        close(life[0])
        guard started == 0 else {
            close(output[0])
            close(life[1])
            return .failure(.spawn(started))
        }
        let child = ChildProcess(pid: pid, reading: output[0], lifeline: life[1], onOutput: onOutput, onExit: onExit)
        return .success(child)
    }

    private init(pid: pid_t, reading: Int32, lifeline: Int32, onOutput: @escaping @Sendable (Data) -> Void, onExit: @escaping @Sendable (Int32) -> Void) {
        self.pid = pid
        self.lifeline = lifeline
        self.onOutput = onOutput
        self.onExit = onExit
        let read = DispatchSource.makeReadSource(fileDescriptor: reading, queue: queue)
        read.setEventHandler { [weak self] in
            var buffer = [UInt8](repeating: 0, count: 65536)
            let count = Darwin.read(reading, &buffer, buffer.count)
            if count > 0 { self?.onOutput(Data(buffer[0..<count])) } else if count == 0 || errno != EINTR { read.cancel() }
        }
        read.setCancelHandler { close(reading) }
        readSource = read
        read.resume()
        let exit = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        exit.setEventHandler { [weak self] in self?.reap() }
        exitSource = exit
        exit.resume()
        // A program that ended before the source was there is reaped too.
        queue.async { [weak self] in
            guard let self else { return }
            var status: Int32 = 0
            if waitpid(pid, &status, WNOHANG) == pid { self.finish(status) }
        }
    }

    private func reap() {
        var status: Int32 = 0
        let result = waitpid(pid, &status, WNOHANG)
        if result == pid { finish(status) }
    }

    private func finish(_ status: Int32) {
        guard !ended else { return }
        ended = true
        exitSource?.cancel()
        // What is left in the pipe is read before the end is said.
        queue.asyncAfter(deadline: .now() + 0.05) { [self] in
            readSource?.cancel()
            close(lifeline)
            let code = (status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
            onExit(code)
        }
    }

    /// Ends the whole group: politely, then for good after `grace` seconds.
    public func stop(grace: Double = 3) {
        let group = pid
        kill(-group, SIGTERM)
        queue.asyncAfter(deadline: .now() + grace) { [weak self] in
            guard let self, !self.ended else { return }
            kill(-group, SIGKILL)
        }
    }

    deinit {
        kill(-pid, SIGTERM)
        close(lifeline)
    }
}

public enum ChildProcessError: Error, Equatable, Sendable {
    case spawn(Int32)
}

/// A port of 127.0.0.1 that nobody has now, asked of the kernel.
public enum FreePort {
    public static func pick() -> Int? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0 else { return nil }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
        guard named == 0 else { return nil }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    /// Whether something takes a connection on 127.0.0.1 at `port` now.
    public static func answers(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = in_port_t(UInt16(port).bigEndian)
        return withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0
    }
}
