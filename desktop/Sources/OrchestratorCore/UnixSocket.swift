import Darwin
import Foundation

/// A blocking Unix stream socket. Reads and writes happen on the queues of
/// the owner, never on the main thread.
public final class UnixSocket: @unchecked Sendable {
    private let lock = NSLock()
    private var descriptor: Int32

    private init(descriptor: Int32) { self.descriptor = descriptor }

    public static let most = 256 * 1024
    private var buffer: UnsafeMutableRawPointer?

    deinit {
        close()
        buffer?.deallocate()
    }

    /// Whether anything listens there. Nothing is sent.
    public static func accepts(_ path: String) -> Bool { (try? connect(path: path)) != nil }

    /// Who has a socket. Nobody is only said when every process was looked at that could.
    public enum Holder: Equatable, Sendable { case process(Int32), nobody, unknown }

    /// The process that has that socket, whether it answers or not. A connection that
    /// is refused proves nothing, a listener that is busy refuses too. Another user's
    /// file, or a process of this user that the kernel does not show, is unknown.
    public static func holder(of path: String) -> Holder {
        var file = stat()
        if lstat(path, &file) == 0 {
            // A link leads to a place that this did not look at.
            guard file.st_uid == getuid(), file.st_mode & S_IFMT == S_IFSOCK else { return .unknown }
        } else if errno != ENOENT && errno != ENOTDIR {
            return .unknown
        }
        // The folder may be reached by a link, the kernel names the real one (132).
        let folder = (path as NSString).deletingLastPathComponent, name = (path as NSString).lastPathComponent
        var names: Set<String> = [path]
        if let real = realpath(folder, nil) {
            names.insert(String(cString: real) + "/" + name)
            free(real)
        }
        var pids = [pid_t](repeating: 0, count: max(0, Int(proc_listallpids(nil, 0))) + 256)
        let found = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard found > 0, Int(found) < pids.count else { return .unknown }
        var sawAll = true
        for pid in pids.prefix(Int(found)) where pid > 0 && pid != getpid() {
            var info = proc_bsdshortinfo()
            let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
            errno = 0
            guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else {
                // One that ended since is none.
                if errno != ESRCH { sawAll = false }
                continue
            }
            guard info.pbsi_uid == getuid() else { continue }
            switch holds(pid, names) {
            case true?: return .process(pid)
            case false?: break
            case nil: sawAll = false
            }
        }
        return sawAll ? .nobody : .unknown
    }

    /// Nil when the kernel does not say.
    private static func holds(_ pid: pid_t, _ names: Set<String>) -> Bool? {
        let stride = MemoryLayout<proc_fdinfo>.stride
        errno = 0
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return errno == ESRCH ? false : nil }
        var open = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / stride + 16)
        let read = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &open, Int32(open.count * stride))
        guard read > 0 else { return errno == ESRCH ? false : nil }
        for one in open.prefix(Int(read) / stride) where one.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let bytes = Int32(MemoryLayout<socket_fdinfo>.size)
            errno = 0
            guard proc_pidfdinfo(pid, one.proc_fd, PROC_PIDFDSOCKETINFO, &info, bytes) == bytes else {
                // Closed since, or the process ended.
                if errno == EBADF || errno == ESRCH || errno == ENOENT { continue }
                return nil
            }
            guard info.psi.soi_family == AF_UNIX else { continue }
            // The one that was bound there, not a client's end of it.
            let bound = withUnsafeBytes(of: &info.psi.soi_proto.pri_un.unsi_addr.ua_sun.sun_path) { bytes in
                String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
            }
            if names.contains(bound) || names.contains("/private" + bound) || names.contains { "/private" + $0 == bound } { return true }
        }
        return false
    }

    public static func connect(path: String) throws -> UnixSocket {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw WireError.io(errno) }
        // A server that dies while we write must not end the app.
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else {
            Darwin.close(descriptor)
            throw WireError.io(ENAMETOOLONG)
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            let code = errno
            Darwin.close(descriptor)
            throw WireError.io(code)
        }
        return UnixSocket(descriptor: descriptor)
    }

    private func current() throws -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        guard descriptor >= 0 else { throw WireError.closed }
        return descriptor
    }

    public func setTimeout(read: Double, write: Double) {
        guard let fd = try? current() else { return }
        func set(_ option: Int32, _ seconds: Double) {
            var value = timeval(
                tv_sec: Int(seconds),
                tv_usec: Int32((seconds - seconds.rounded(.down)) * 1_000_000))
            setsockopt(fd, SOL_SOCKET, option, &value, socklen_t(MemoryLayout<timeval>.size))
        }
        set(SO_RCVTIMEO, read)
        set(SO_SNDTIMEO, write)
    }

    public func write(_ data: Data) throws {
        let fd = try current()
        try data.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let count = Darwin.write(fd, raw.baseAddress! + sent, raw.count - sent)
                if count > 0 {
                    sent += count
                } else if count < 0 && errno == EINTR {
                    continue
                } else {
                    throw WireError.io(errno)
                }
            }
        }
    }

    /// Empty data never comes back: the end of the stream is `.closed`.
    public func read(upTo limit: Int = UnixSocket.most) throws -> Data {
        let fd = try current()
        // One buffer for the connection, not zeroed for each read. It has one reader.
        if buffer == nil { buffer = .allocate(byteCount: Self.most, alignment: 16) }
        while true {
            let count = Darwin.read(fd, buffer!, min(limit, Self.most))
            if count > 0 { return Data(bytes: buffer!, count: count) }
            if count == 0 { throw WireError.closed }
            if errno == EINTR { continue }
            throw WireError.io(errno)
        }
    }

    /// Wakes a blocked reader. The descriptor itself is closed at the end.
    public func shutdown() {
        lock.lock()
        defer { lock.unlock() }
        if descriptor >= 0 { Darwin.shutdown(descriptor, SHUT_RDWR) }
    }

    private func close() {
        lock.lock()
        defer { lock.unlock() }
        if descriptor >= 0 { Darwin.close(descriptor) }
        descriptor = -1
    }
}
