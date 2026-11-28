import Foundation
import GRDB

public enum BackupReason: String, Sendable, CaseIterable {
    case daily, preMigration = "premigration", manual
}

public struct BackupInfo: Sendable, Hashable, Identifiable {
    public var id: URL { url }
    public let url: URL
    public let createdAt: Date
    public let reason: BackupReason
    public let byteSize: Int64
}

/// Consistent SQLite snapshots via the online backup API.
/// Files are written to a temporary name and atomically renamed, so a crash never leaves a half-written backup.
public struct BackupManager: Sendable {
    public let directory: URL
    public var keepDaily = 14
    public var keepWeekly = 8
    public var keepPreMigration = 5
    public var keepManual = 10

    public init(directory: URL) { self.directory = directory }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    @discardableResult
    public func backup(from source: any DatabaseReader, reason: BackupReason, now: Date = .now) throws -> URL {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            var name = "neurova-\(Self.formatter.string(from: now))-\(reason.rawValue)"
            var final = directory.appendingPathComponent(name + ".sqlite")
            var n = 1
            while FileManager.default.fileExists(atPath: final.path) {
                n += 1
                name = "neurova-\(Self.formatter.string(from: now))-\(reason.rawValue)"
                final = directory.appendingPathComponent("\(name)-\(n).sqlite")
            }
            let temp = directory.appendingPathComponent(".tmp-\(UUID().uuidString).sqlite")
            defer {
                for suffix in ["", "-wal", "-shm", "-journal"] {
                    try? FileManager.default.removeItem(atPath: temp.path + suffix)
                }
            }
            let dest = try DatabaseQueue(path: temp.path)
            try source.backup(to: dest)
            // Standalone single-file snapshot: no -wal/-shm needed to open it later (even read-only).
            try dest.writeWithoutTransaction { try $0.execute(sql: "PRAGMA journal_mode=DELETE") }
            try dest.close()
            let ok = try DatabaseQueue(path: temp.path).read { db in try String.fetchAll(db, sql: "PRAGMA quick_check") }
            guard ok == ["ok"] else { throw StoreError.backupFailed("backup failed integrity check") }
            try FileManager.default.moveItem(at: temp, to: final)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: final.path)
            return final
        } catch let e as StoreError {
            throw e
        } catch {
            throw StoreError.backupFailed(String(describing: error))
        }
    }

    public func list() -> [BackupInfo] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles])) ?? []
        return urls.compactMap(Self.parse).sorted { $0.createdAt > $1.createdAt }
    }

    static func parse(_ url: URL) -> BackupInfo? {
        guard url.pathExtension == "sqlite" else { return nil }
        let parts = url.deletingPathExtension().lastPathComponent.split(separator: "-")
        guard parts.count >= 4, parts[0] == "neurova",
              let date = formatter.date(from: "\(parts[1])-\(parts[2])"),
              let reason = BackupReason(rawValue: String(parts[3])) else { return nil }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { Int64($0) } ?? 0
        return BackupInfo(url: url, createdAt: date, reason: reason, byteSize: size)
    }

    /// Makes a daily backup unless one already exists for the current (UTC) day.
    @discardableResult
    public func backupIfNeeded(from source: any DatabaseReader, now: Date = .now) throws -> URL? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let hasToday = list().contains { $0.reason == .daily && cal.isDate($0.createdAt, inSameDayAs: now) }
        guard !hasToday else { return nil }
        let url = try backup(from: source, reason: .daily, now: now)
        prune()
        return url
    }

    /// Retention: newest N daily, plus the newest daily of each of the last M ISO weeks, plus newest pre-migration/manual.
    public func prune() {
        let all = list()
        var keep = Set<URL>()
        let daily = all.filter { $0.reason == .daily }
        daily.prefix(keepDaily).forEach { keep.insert($0.url) }
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = TimeZone(identifier: "UTC")!
        var weeks = Set<String>()
        for b in daily {
            let c = cal.dateComponents([.yearForWeekOfYear, .weekOfYear], from: b.createdAt)
            let key = "\(c.yearForWeekOfYear ?? 0)-\(c.weekOfYear ?? 0)"
            if weeks.count < keepWeekly, !weeks.contains(key) { weeks.insert(key); keep.insert(b.url) }
        }
        all.filter { $0.reason == .preMigration }.prefix(keepPreMigration).forEach { keep.insert($0.url) }
        all.filter { $0.reason == .manual }.prefix(keepManual).forEach { keep.insert($0.url) }
        for b in all where !keep.contains(b.url) { try? FileManager.default.removeItem(at: b.url) }
    }

    /// Restores a backup over the database file. The database must be closed.
    /// The current file is kept beside it as `neurova.sqlite.replaced-<timestamp>`, never deleted.
    public static func restore(backup: URL, to databaseURL: URL, now: Date = .now) throws {
        let fm = FileManager.default
        do {
            let ok = try DatabaseQueue(path: backup.path, configuration: readOnlyConfig())
                .read { db in try String.fetchAll(db, sql: "PRAGMA quick_check") }
            guard ok == ["ok"] else { throw StoreError.restoreFailed("backup is damaged") }
            let stamp = formatter.string(from: now)
            if fm.fileExists(atPath: databaseURL.path) {
                let aside = databaseURL.deletingLastPathComponent()
                    .appendingPathComponent("\(databaseURL.lastPathComponent).replaced-\(stamp)")
                try fm.moveItem(at: databaseURL, to: aside)
                for suffix in ["-wal", "-shm"] {
                    let side = URL(fileURLWithPath: databaseURL.path + suffix)
                    if fm.fileExists(atPath: side.path) {
                        try fm.moveItem(at: side, to: URL(fileURLWithPath: aside.path + suffix))
                    }
                }
            }
            let temp = databaseURL.deletingLastPathComponent().appendingPathComponent(".restore-\(UUID().uuidString)")
            try fm.copyItem(at: backup, to: temp)
            try fm.moveItem(at: temp, to: databaseURL)
        } catch let e as StoreError {
            throw e
        } catch {
            throw StoreError.restoreFailed(String(describing: error))
        }
    }

    private static func readOnlyConfig() -> Configuration {
        var c = Configuration(); c.readonly = true; return c
    }
}
