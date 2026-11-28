import Foundation
import GRDB
import NeurovaDomain

public enum StoreError: Error, Equatable, Sendable {
    /// `PRAGMA quick_check` failed. The database was not migrated or modified.
    case integrityCheckFailed(details: String)
    case backupFailed(String)
    case restoreFailed(String)
}

/// What happened while opening the database. The UI shows this to the user when something noteworthy occurred.
public struct OpenReport: Sendable, Equatable {
    public var createdNewDatabase: Bool
    public var appliedMigrations: [String]
    public var preMigrationBackup: URL?
}

/// Owns the SQLite connection pool and the schema.
public final class AppDatabase: Sendable {
    public let writer: any DatabaseWriter

    private init(writer: any DatabaseWriter) { self.writer = writer }

    // MARK: Opening

    /// Opens (or creates) the on-disk database: verifies integrity, backs up before pending migrations, then migrates.
    public static func open(paths: AppPaths, now: Date = .now) throws -> (AppDatabase, OpenReport) {
        try paths.ensureDirectories()
        let existed = FileManager.default.fileExists(atPath: paths.database.path)

        var config = Configuration()
        config.foreignKeysEnabled = true
        config.label = "neurova"
        let pool = try DatabasePool(path: paths.database.path, configuration: config)

        if existed {
            let result = try pool.read { db in try String.fetchAll(db, sql: "PRAGMA quick_check") }
            if result != ["ok"] {
                throw StoreError.integrityCheckFailed(details: result.prefix(5).joined(separator: "; "))
            }
        }

        let migrator = Self.migrator
        let pending = try pool.read { db in try migrator.appliedIdentifiers(db) }
            .symmetricDifference(Set(migrator.migrations))
        var backupURL: URL?
        if existed, !pending.isEmpty {
            backupURL = try BackupManager(directory: paths.backups).backup(from: pool, reason: .preMigration, now: now)
        }
        try migrator.migrate(pool)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: paths.database.path)

        let ordered = migrator.migrations.filter { pending.contains($0) }
        return (AppDatabase(writer: pool),
                OpenReport(createdNewDatabase: !existed, appliedMigrations: existed ? ordered : migrator.migrations,
                           preMigrationBackup: backupURL))
    }

    /// Closes all connections (required before restoring a backup over the file).
    public func close() throws {
        if let pool = writer as? DatabasePool { try pool.close() }
        if let queue = writer as? DatabaseQueue { try queue.close() }
    }

    /// An in-memory database for tests and previews.
    public static func inMemory() throws -> AppDatabase {
        var config = Configuration()
        config.foreignKeysEnabled = true
        let queue = try DatabaseQueue(configuration: config)
        try migrator.migrate(queue)
        return AppDatabase(writer: queue)
    }

    // MARK: Schema

    /// Migrations are append-only. Never edit a migration that has shipped; add a new one.
    public static var migrator: DatabaseMigrator {
        var m = DatabaseMigrator()
        m.registerMigration("v1_hierarchy_settings") { db in
            try db.create(table: "campus") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("icon", .text).notNull()
                t.column("color", .text).notNull()
                t.column("sort_order", .integer).notNull().defaults(to: 0)
                t.column("created_at", .datetime).notNull()
                t.column("updated_at", .datetime).notNull()
                t.column("trashed_at", .datetime)
            }
            try db.create(table: "term") { t in
                t.primaryKey("id", .text)
                t.column("campus_id", .text).notNull().indexed().references("campus", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("starts_on", .date)
                t.column("ends_on", .date)
                t.column("sort_order", .integer).notNull().defaults(to: 0)
                t.column("archived", .boolean).notNull().defaults(to: false)
                t.column("created_at", .datetime).notNull()
                t.column("updated_at", .datetime).notNull()
                t.column("trashed_at", .datetime)
            }
            try db.create(table: "subject") { t in
                t.primaryKey("id", .text)
                t.column("term_id", .text).notNull().indexed().references("term", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("primary_language", .text).notNull()
                t.column("color", .text).notNull()
                t.column("icon", .text).notNull()
                t.column("sort_order", .integer).notNull().defaults(to: 0)
                t.column("created_at", .datetime).notNull()
                t.column("updated_at", .datetime).notNull()
                t.column("trashed_at", .datetime)
            }
            try db.create(table: "setting") { t in
                t.primaryKey("key", .text)
                t.column("value_json", .text).notNull()
                t.column("updated_at", .datetime).notNull()
            }
        }
        m.registerMigration("v2_lessons_calendar") { db in
            try db.create(table: "lesson") { t in
                t.primaryKey("id", .text)
                t.column("subject_id", .text).notNull().indexed().references("subject", onDelete: .cascade)
                t.column("number", .integer).notNull()
                t.column("title", .text).notNull()
                t.column("lecture_date", .date)
                t.column("status", .text).notNull().defaults(to: "draft")
                t.column("created_at", .datetime).notNull()
                t.column("updated_at", .datetime).notNull()
                t.column("trashed_at", .datetime)
            }
            try db.create(index: "lesson_subject_number", on: "lesson", columns: ["subject_id", "number"])
            try db.create(table: "calendar_item") { t in
                t.primaryKey("id", .text)
                t.column("subject_id", .text).indexed().references("subject", onDelete: .cascade)
                t.column("kind", .text).notNull()
                t.column("title", .text).notNull()
                t.column("due_at", .datetime).notNull()
                t.column("notes", .text).notNull().defaults(to: "")
                t.column("created_at", .datetime).notNull()
                t.column("updated_at", .datetime).notNull()
            }
            try db.create(index: "calendar_item_due", on: "calendar_item", columns: ["due_at"])
        }
        return m
    }
}

// MARK: Record conformances (snake_case columns)

extension Campus: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "campus"
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
}

extension Term: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "term"
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
}

extension Subject: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "subject"
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
}

extension Lesson: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "lesson"
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
}

extension CalendarItem: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "calendar_item"
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
}
