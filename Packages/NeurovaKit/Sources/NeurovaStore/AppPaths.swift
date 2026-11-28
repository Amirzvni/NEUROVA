import Foundation

/// All on-disk locations used by NEUROVA. Injected so tests can use temporary directories.
public struct AppPaths: Sendable, Hashable {
    public let root: URL

    public init(root: URL) { self.root = root }

    /// `~/Library/Application Support/NEUROVA`, or `NEUROVA_DATA_ROOT` when set
    /// (used for development and UI testing so a real library is never touched).
    public static func standard() throws -> AppPaths {
        if let override = ProcessInfo.processInfo.environment["NEUROVA_DATA_ROOT"], override.hasPrefix("/") {
            return AppPaths(root: URL(fileURLWithPath: override, isDirectory: true))
        }
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return AppPaths(root: base.appendingPathComponent("NEUROVA", isDirectory: true))
    }

    public var database: URL { root.appendingPathComponent("neurova.sqlite") }
    public var backups: URL { root.appendingPathComponent("backups", isDirectory: true) }
    public var originals: URL { root.appendingPathComponent("originals", isDirectory: true) }
    public var renders: URL { root.appendingPathComponent("renders", isDirectory: true) }
    public var jobs: URL { root.appendingPathComponent("jobs", isDirectory: true) }

    /// Creates every directory with owner-only permissions (0700).
    public func ensureDirectories() throws {
        let fm = FileManager.default
        for dir in [root, backups, originals, renders, jobs] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        }
    }
}
