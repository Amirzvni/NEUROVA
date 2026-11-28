import Foundation
import GRDB
import Testing
import NeurovaDomain
@testable import NeurovaStore

private func tempPaths() -> AppPaths {
    AppPaths(root: FileManager.default.temporaryDirectory
        .appendingPathComponent("neurova-tests-\(UUID().uuidString)", isDirectory: true))
}

@Suite struct DatabaseOpenTests {
    @Test func freshDatabaseIsCreatedAndMigrated() throws {
        let paths = tempPaths()
        let (db, report) = try AppDatabase.open(paths: paths)
        #expect(report.createdNewDatabase)
        #expect(report.appliedMigrations == ["v1_hierarchy_settings", "v2_lessons_calendar", "v3_import_pipeline"])
        #expect(report.preMigrationBackup == nil)
        let tables = try db.writer.read { try String.fetchAll($0, sql: "SELECT name FROM sqlite_master WHERE type='table'") }
        for t in ["campus", "term", "subject", "setting"] { #expect(tables.contains(t)) }
        let perms = try FileManager.default.attributesOfItem(atPath: paths.root.path)[.posixPermissions] as? Int
        #expect(perms == 0o700)
    }

    @Test func reopeningAppliesNothingAndKeepsData() throws {
        let paths = tempPaths()
        do {
            let (db, _) = try AppDatabase.open(paths: paths)
            try LibraryRepository(db).save(Campus(name: "دانشگاه مهر البرز"))
            try db.close()
        }
        let (db, report) = try AppDatabase.open(paths: paths)
        #expect(!report.createdNewDatabase)
        #expect(report.appliedMigrations.isEmpty)
        #expect(report.preMigrationBackup == nil)
        #expect(try LibraryRepository(db).snapshot().campuses.map(\.campus.name) == ["دانشگاه مهر البرز"])
    }

    @Test func pendingMigrationOnExistingDatabaseBacksUpFirst() throws {
        let paths = tempPaths()
        try paths.ensureDirectories()
        let legacy = try DatabaseQueue(path: paths.database.path)
        try legacy.write { try $0.execute(sql: "CREATE TABLE legacy(x INTEGER); INSERT INTO legacy VALUES (42)") }
        try legacy.close()

        let (_, report) = try AppDatabase.open(paths: paths)
        let backup = try #require(report.preMigrationBackup)
        let preserved = try DatabaseQueue(path: backup.path).read { try Int.fetchOne($0, sql: "SELECT x FROM legacy") }
        #expect(preserved == 42)
        #expect(BackupManager(directory: paths.backups).list().first?.reason == .preMigration)
    }

    @Test func corruptDatabaseIsNotModified() throws {
        let paths = tempPaths()
        try paths.ensureDirectories()
        let garbage = Data(repeating: 0xAB, count: 8192)
        try garbage.write(to: paths.database)
        #expect(throws: (any Error).self) { _ = try AppDatabase.open(paths: paths) }
        #expect(try Data(contentsOf: paths.database) == garbage)
    }
}

@Suite struct BackupTests {
    @Test func backupAndRestoreRoundTrip() throws {
        let paths = tempPaths()
        let (db, _) = try AppDatabase.open(paths: paths)
        let repo = LibraryRepository(db)
        try repo.save(Campus(name: "Sharif"))
        let manager = BackupManager(directory: paths.backups)
        let backup = try manager.backup(from: db.writer, reason: .manual)
        try repo.save(Campus(name: "Added after backup"))
        try db.close()

        try BackupManager.restore(backup: backup, to: paths.database)
        let (restored, _) = try AppDatabase.open(paths: paths)
        #expect(try LibraryRepository(restored).snapshot().campuses.map(\.campus.name) == ["Sharif"])
        // The replaced database is kept, never deleted.
        let siblings = try FileManager.default.contentsOfDirectory(atPath: paths.root.path)
        #expect(siblings.contains { $0.hasPrefix("neurova.sqlite.replaced-") })
    }

    @Test func restoreRejectsDamagedBackup() throws {
        let paths = tempPaths()
        let (db, _) = try AppDatabase.open(paths: paths)
        try db.close()
        let bad = paths.backups.appendingPathComponent("neurova-20260101-000000-manual.sqlite")
        try Data(repeating: 0x00, count: 4096).write(to: bad)
        let before = try Data(contentsOf: paths.database)
        #expect(throws: (any Error).self) { try BackupManager.restore(backup: bad, to: paths.database) }
        #expect(try Data(contentsOf: paths.database) == before)
    }

    @Test func dailyBackupHappensOncePerDay() throws {
        let paths = tempPaths()
        let (db, _) = try AppDatabase.open(paths: paths)
        let manager = BackupManager(directory: paths.backups)
        let day = Date(timeIntervalSince1970: 1_795_000_000)
        #expect(try manager.backupIfNeeded(from: db.writer, now: day) != nil)
        #expect(try manager.backupIfNeeded(from: db.writer, now: day.addingTimeInterval(3600)) == nil)
        #expect(try manager.backupIfNeeded(from: db.writer, now: day.addingTimeInterval(86_400)) != nil)
        #expect(manager.list().count == 2)
        let stray = try FileManager.default.contentsOfDirectory(atPath: paths.backups.path).filter { $0.hasPrefix(".") }
        #expect(stray.isEmpty, "temporary files left behind: \(stray)")
    }

    @Test func pruneKeepsRecentDailyAndWeekly() throws {
        let paths = tempPaths()
        let (db, _) = try AppDatabase.open(paths: paths)
        var manager = BackupManager(directory: paths.backups)
        manager.keepDaily = 3; manager.keepWeekly = 2
        let start = Date(timeIntervalSince1970: 1_795_000_000)
        for d in 0..<20 { try manager.backup(from: db.writer, reason: .daily, now: start.addingTimeInterval(Double(d) * 86_400)) }
        try manager.backup(from: db.writer, reason: .preMigration, now: start)
        manager.prune()
        let left = manager.list()
        #expect(left.filter { $0.reason == .daily }.count <= 3 + 2)
        #expect(left.filter { $0.reason == .daily }.count >= 3)
        #expect(left.contains { $0.reason == .preMigration })
        #expect(left.first?.createdAt == start.addingTimeInterval(19 * 86_400).roundedToSecond)
    }
}

@Suite struct RepositoryTests {
    @Test func settingsRoundTrip() throws {
        let db = try AppDatabase.inMemory()
        let settings = SettingsRepository(db)
        #expect(try settings.value(.language, as: AppLanguage.self) == nil)
        try settings.set(.language, AppLanguage.persian)
        try settings.set(.language, AppLanguage.english)
        #expect(try settings.value(.language, as: AppLanguage.self) == .english)
        let validation = ModelValidation(modelId: "claude-opus-5-5", available: true, message: nil, checkedAt: .now)
        try settings.set(.modelValidations, ["claude-opus-5-5": validation])
        #expect(try settings.value(.modelValidations, as: [String: ModelValidation].self)?["claude-opus-5-5"]?.available == true)
    }

    @Test func countsIgnoreTrashedAndCascadeDeletes() throws {
        let db = try AppDatabase.inMemory()
        let repo = LibraryRepository(db)
        let campus = Campus(name: "Economics University")
        try repo.save(campus)
        try repo.save(Campus(name: "Old", trashedAt: .now))
        let term = Term(campusId: campus.id, name: "Fall 1405")
        try repo.save(term)
        try repo.save(Subject(termId: term.id, name: "اقتصاد کلان", primaryLanguage: .persian))
        #expect(try repo.snapshot().counts == HierarchyCounts(campuses: 1, terms: 1, subjects: 1))

        _ = try db.writer.write { try Campus.deleteOne($0, key: campus.id) }
        #expect(try repo.snapshot().counts == HierarchyCounts(campuses: 0, terms: 0, subjects: 0))
    }

    @Test func foreignKeysAreEnforced() throws {
        let db = try AppDatabase.inMemory()
        #expect(throws: (any Error).self) {
            try LibraryRepository(db).save(Term(campusId: "missing", name: "x"))
        }
    }
}

private extension Date {
    var roundedToSecond: Date { Date(timeIntervalSince1970: timeIntervalSince1970.rounded(.down)) }
}
