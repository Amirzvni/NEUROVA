import Darwin
import Foundation
import Synchronization

enum SpawnError: Error, Equatable {
    case pipe(Int32)
    case spawn(Int32)
}

/// A child process in its own process group, with raw pipes.
/// All blocking I/O happens on GCD threads, never on Swift's cooperative pool.
final class Subprocess: Sendable {
    let pid: pid_t
    private let stdinFD: Int32
    private let stdoutFD: Int32
    private let stderrFD: Int32
    private let exited = Mutex<Bool>(false)

    private init(pid: pid_t, stdin: Int32, stdout: Int32, stderr: Int32) {
        self.pid = pid; self.stdinFD = stdin; self.stdoutFD = stdout; self.stderrFD = stderr
    }

    static func spawn(executable: String, arguments: [String], environment: [String: String],
                      workingDirectory: String) throws -> Subprocess {
        var inP: [Int32] = [-1, -1], outP: [Int32] = [-1, -1], errP: [Int32] = [-1, -1]
        guard pipe(&inP) == 0 else { throw SpawnError.pipe(errno) }
        guard pipe(&outP) == 0 else { close(inP[0]); close(inP[1]); throw SpawnError.pipe(errno) }
        guard pipe(&errP) == 0 else {
            [inP[0], inP[1], outP[0], outP[1]].forEach { close($0) }; throw SpawnError.pipe(errno)
        }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, inP[0], 0)
        posix_spawn_file_actions_adddup2(&actions, outP[1], 1)
        posix_spawn_file_actions_adddup2(&actions, errP[1], 2)
        if #available(macOS 26, *) {
            posix_spawn_file_actions_addchdir(&actions, workingDirectory)
        } else {
            posix_spawn_file_actions_addchdir_np(&actions, workingDirectory)
        }

        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // Own process group (so we can signal the whole tree), close all other fds, reset signals.
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        posix_spawnattr_setflags(&attr, Int16(flags))
        posix_spawnattr_setpgroup(&attr, 0)
        var defaults = sigset_t(); sigemptyset(&defaults)
        for sig in [SIGPIPE, SIGINT, SIGTERM, SIGHUP, SIGQUIT, SIGCHLD] { sigaddset(&defaults, sig) }
        posix_spawnattr_setsigdefault(&attr, &defaults)
        var mask = sigset_t(); sigemptyset(&mask)
        posix_spawnattr_setsigmask(&attr, &mask)

        let argv = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, executable, &actions, &attr, argv, envp)
        close(inP[0]); close(outP[1]); close(errP[1])
        guard rc == 0 else {
            close(inP[1]); close(outP[0]); close(errP[0])
            throw SpawnError.spawn(rc)
        }
        // Writing to a closed pipe must return EPIPE, not kill the app.
        _ = fcntl(inP[1], F_SETNOSIGPIPE, 1)
        liveGroups.withLock { _ = $0.insert(pid) }
        return Subprocess(pid: pid, stdin: inP[1], stdout: outP[0], stderr: errP[0])
    }

    /// Process groups of children not yet reaped, so the app can shut them down when it quits.
    static let liveGroups = Mutex<Set<pid_t>>([])

    /// Ends every live child process group now. Used on app quit: no `claude` process may outlive NEUROVA.
    @discardableResult
    static func terminateAll() -> Int {
        let groups = liveGroups.withLock { $0 }
        for pid in groups { kill(-pid, SIGTERM) }
        if !groups.isEmpty { usleep(200_000) }
        for pid in groups { kill(-pid, SIGKILL) }
        return groups.count
    }

    var hasExited: Bool { exited.withLock { $0 } }

    /// Writes all bytes to stdin, then closes it. Stops quietly if the child closed its end.
    func writeStdinAndClose(_ data: Data) {
        let fd = stdinFD
        DispatchQueue.global(qos: .userInitiated).async {
            data.withUnsafeBytes { raw in
                guard var p = raw.baseAddress else { return }
                var remaining = raw.count
                while remaining > 0 {
                    let n = Darwin.write(fd, p, remaining)
                    if n < 0 { if errno == EINTR { continue }; break }
                    remaining -= n; p = p.advanced(by: n)
                }
            }
            close(fd)
        }
    }

    /// Streams stdout as newline-delimited lines. Finishes at EOF.
    func stdoutLines(maxLineBytes: Int = 64 * 1024 * 1024) -> AsyncStream<String> {
        let fd = stdoutFD
        return AsyncStream { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var buffer = Data()
                var chunk = [UInt8](repeating: 0, count: 65536)
                while true {
                    let n = read(fd, &chunk, chunk.count)
                    if n < 0 { if errno == EINTR { continue }; break }
                    if n == 0 { break }
                    buffer.append(contentsOf: chunk[0..<n])
                    while let nl = buffer.firstIndex(of: 0x0A) {
                        let line = buffer[buffer.startIndex..<nl]
                        continuation.yield(String(decoding: line, as: UTF8.self))
                        buffer.removeSubrange(buffer.startIndex...nl)
                    }
                    if buffer.count > maxLineBytes { buffer.removeAll(); continuation.yield("") }
                }
                if !buffer.isEmpty { continuation.yield(String(decoding: buffer, as: UTF8.self)) }
                close(fd)
                continuation.finish()
            }
        }
    }

    /// Collects stderr, keeping only the last `limit` bytes.
    func stderrTail(limit: Int = 64 * 1024) async -> String {
        let fd = stderrFD
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                var tail = Data()
                var chunk = [UInt8](repeating: 0, count: 8192)
                while true {
                    let n = read(fd, &chunk, chunk.count)
                    if n < 0 { if errno == EINTR { continue }; break }
                    if n == 0 { break }
                    tail.append(contentsOf: chunk[0..<n])
                    if tail.count > limit { tail.removeFirst(tail.count - limit) }
                }
                close(fd)
                cont.resume(returning: String(decoding: tail, as: UTF8.self))
            }
        }
    }

    /// Waits for the child to exit. Afterwards kills any leftover processes in its group.
    func waitForExit() async -> ExitStatus {
        let pid = self.pid
        let status: ExitStatus = await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                var raw: Int32 = 0
                while waitpid(pid, &raw, 0) < 0 {
                    if errno != EINTR { cont.resume(returning: .exited(-1)); return }
                }
                let sig = raw & 0x7f
                cont.resume(returning: sig == 0 ? .exited((raw >> 8) & 0xff) : .signaled(sig))
            }
        }
        exited.withLock { $0 = true }
        Self.liveGroups.withLock { _ = $0.remove(pid) }
        // The group id cannot be reused while any member is alive, so this only reaches our orphans.
        kill(-pid, SIGKILL)
        return status
    }

    /// SIGTERM to the whole group, then SIGKILL after `grace` if still running.
    func terminate(grace: TimeInterval) {
        guard !hasExited else { return }
        kill(-pid, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + grace) { [self] in
            if !hasExited { kill(-pid, SIGKILL) }
        }
    }
}

public enum ExitStatus: Sendable, Equatable {
    case exited(Int32)
    case signaled(Int32)
    var isSuccess: Bool { self == .exited(0) }
}
