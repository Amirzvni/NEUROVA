import Darwin
import Foundation

public enum LibraryLockError: Error, Equatable {
    /// Another NEUROVA process has this library open.
    case alreadyInUse
    case unavailable(Int32)
}

/// One process per library. Two app instances on the same library would each run launch recovery and could
/// re-run a step the other is still executing. The lock is an `flock` on a file in the library: the OS releases it
/// when the process exits or crashes, so a stale lock can never block the student.
public final class LibraryLock: Sendable {
    private let fd: Int32

    private init(fd: Int32) { self.fd = fd }

    public static func acquire(_ paths: AppPaths) throws -> LibraryLock {
        try paths.ensureDirectories()
        let path = paths.root.appendingPathComponent(".neurova.lock").path
        let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw LibraryLockError.unavailable(errno) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(fd)
            throw code == EWOULDBLOCK ? LibraryLockError.alreadyInUse : LibraryLockError.unavailable(code)
        }
        return LibraryLock(fd: fd)
    }

    deinit {
        flock(fd, LOCK_UN)
        close(fd)
    }
}
