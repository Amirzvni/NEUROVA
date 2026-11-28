import Foundation
import GRDB
import NeurovaDomain

/// Typed key/value settings stored as JSON. Never store secrets here (use Keychain).
public struct SettingsRepository: Sendable {
    let db: AppDatabase
    public init(_ db: AppDatabase) { self.db = db }

    public func value<T: Codable & Sendable>(_ key: SettingKey, as: T.Type) throws -> T? {
        try db.writer.read { db in
            guard let json = try String.fetchOne(db, sql: "SELECT value_json FROM setting WHERE key = ?",
                                                 arguments: [key.rawValue]) else { return nil }
            return try? JSONDecoder.neurova.decode(T.self, from: Data(json.utf8))
        }
    }

    public func set<T: Codable & Sendable>(_ key: SettingKey, _ value: T, now: Date = .now) throws {
        let json = String(decoding: try JSONEncoder.neurova.encode(value), as: UTF8.self)
        try db.writer.write { db in
            try db.execute(sql: """
                INSERT INTO setting(key, value_json, updated_at) VALUES (?, ?, ?)
                ON CONFLICT(key) DO UPDATE SET value_json = excluded.value_json, updated_at = excluded.updated_at
                """, arguments: [key.rawValue, json, now])
        }
    }

    public func remove(_ key: SettingKey) throws {
        _ = try db.writer.write { db in try db.execute(sql: "DELETE FROM setting WHERE key = ?", arguments: [key.rawValue]) }
    }
}

public struct HierarchyCounts: Sendable, Equatable {
    public var campuses = 0, terms = 0, subjects = 0
    public init(campuses: Int = 0, terms: Int = 0, subjects: Int = 0) {
        self.campuses = campuses; self.terms = terms; self.subjects = subjects
    }
}

/// Phase 1 subset of hierarchy access. Full CRUD lands in Phase 2.
public struct HierarchyRepository: Sendable {
    let db: AppDatabase
    public init(_ db: AppDatabase) { self.db = db }

    public func counts() throws -> HierarchyCounts {
        try db.writer.read(Self.fetchCounts)
    }

    /// Live counts for the dashboard.
    public func observeCounts() -> AsyncValueObservation<HierarchyCounts> {
        ValueObservation.tracking(Self.fetchCounts).values(in: db.writer)
    }

    static func fetchCounts(_ db: Database) throws -> HierarchyCounts {
        HierarchyCounts(
            campuses: try Campus.filter(Column("trashed_at") == nil).fetchCount(db),
            terms: try Term.filter(Column("trashed_at") == nil).fetchCount(db),
            subjects: try Subject.filter(Column("trashed_at") == nil).fetchCount(db))
    }

    public func insert(_ campus: Campus) throws { try db.writer.write { try campus.insert($0) } }
    public func insert(_ term: Term) throws { try db.writer.write { try term.insert($0) } }
    public func insert(_ subject: Subject) throws { try db.writer.write { try subject.insert($0) } }
    public func campuses() throws -> [Campus] {
        try db.writer.read { try Campus.order(Column("sort_order"), Column("created_at")).fetchAll($0) }
    }
}

extension JSONEncoder {
    static var neurova: JSONEncoder {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]; return e
    }
}

extension JSONDecoder {
    static var neurova: JSONDecoder {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
    }
}
