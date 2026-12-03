import Darwin
import Foundation

/// A program whose output is waited for so long and no longer. An interactive shell
/// ignores the polite signal, so its whole group is ended the hard way.
enum Shell {
    /// Nil when it did not start or was not done in time. `isDone` ends the wait early,
    /// for a shell whose own children keep its output open.
    static func output(
        _ path: String, _ arguments: [String], environment: [String: String], timeout: Double, isDone: (Data) -> Bool = { _ in false },
        directory: String? = nil
    ) -> Data? {
        var pipes: [Int32] = [0, 0]
        guard pipe(&pipes) == 0 else { return nil }
        let (reading, writing) = (pipes[0], pipes[1])
        defer { close(reading) }
        _ = fcntl(reading, F_SETFD, FD_CLOEXEC)
        _ = fcntl(writing, F_SETFD, FD_CLOEXEC)
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        // In a folder of its own where it is asked for, as a search that names files from there.
        if let directory { posix_spawn_file_actions_addchdir_np(&actions, directory) }
        posix_spawn_file_actions_adddup2(&actions, writing, 1)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // A session of its own: it has no terminal to wait on, and one group to end.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var pid: pid_t = 0
        var words: [UnsafeMutablePointer<CChar>?] = ([path] + arguments).map { strdup($0) } + [nil]
        var values: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (words + values).forEach { free($0) } }
        let started = posix_spawn(&pid, path, &actions, &attributes, &words, &values)
        close(writing)
        guard started == 0 else { return nil }
        let end = Date().addingTimeInterval(timeout)
        var data = Data(), buffer = [UInt8](repeating: 0, count: 32768), isWhole = false
        while !isWhole {
            let left = end.timeIntervalSinceNow
            guard left > 0 else { break }
            var wait = pollfd(fd: reading, events: Int16(POLLIN), revents: 0)
            let ready = poll(&wait, 1, Int32(min(left * 1000 + 1, 60_000)))
            if ready < 0, errno == EINTR { continue }
            guard ready > 0 else { continue }
            let count = Darwin.read(reading, &buffer, buffer.count)
            if count > 0 {
                data.append(contentsOf: buffer[0..<count])
                isWhole = isDone(data) || data.count > 16 << 20
            } else {
                isWhole = count == 0 || errno != EINTR
            }
        }
        guard isWhole else {
            kill(-pid, SIGKILL)
            var status: Int32 = 0
            waitpid(pid, &status, 0)
            return nil
        }
        // Ends by itself, and is not waited for here.
        let child = pid
        DispatchQueue.global().async {
            var status: Int32 = 0
            for _ in 0..<50 {
                if waitpid(child, &status, WNOHANG) != 0 { return }
                usleep(100_000)
            }
            kill(-child, SIGKILL)
            waitpid(child, &status, 0)
        }
        return data
    }
}
