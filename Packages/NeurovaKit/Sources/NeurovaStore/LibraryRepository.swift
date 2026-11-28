import Foundation
import GRDB
import NeurovaDomain

/// The kinds of items in the campus → term → subject → lesson hierarchy.
public enum LibraryKind: String, Sendable, CaseIterable, Codable {
    case campus, term, subject, lesson

    /// Table name (constant, never user input).
    var table: String { rawValue }
    var parent: LibraryKind? {
        switch self {
        case .campus: nil; case .term: .campus; case .subject: .term; case .lesson: .subject
        }
    }
    var parentColumn: String? { parent.map { "\($0.rawValue)_id" } }
}

public enum LibraryError: Error, Equatable, Sendable {
    case notFound
    /// Permanent deletion is only allowed from the Trash.
    case notInTrash
}

// MARK: - Snapshot types (what the UI observes)

public struct HierarchyCounts: Sendable, Equatable {
    public var campuses = 0, terms = 0, subjects = 0, lessons = 0
    public init(campuses: Int = 0, terms: Int = 0, subjects: Int = 0, lessons: Int = 0) {
        self.campuses = campuses; self.terms = terms; self.subjects = subjects; self.lessons = lessons
    }
}

public struct SubjectSummary: Sendable, Equatable, Identifiable {
    public var id: String { subject.id }
    public var subject: Subject
    public var lessonCount: Int
    public var nextExam: CalendarItem?
}

public struct TermNode: Sendable, Equatable, Identifiable {
    public var id: String { term.id }
    public var term: Term
    public var subjects: [SubjectSummary]
}

public struct CampusNode: Sendable, Equatable, Identifiable {
    public var id: String { campus.id }
    public var campus: Campus
    public var terms: [TermNode]
}

public struct UpcomingItem: Sendable, Equatable, Identifiable {
    public var id: String { item.id }
    public var item: CalendarItem
    public var subjectName: String?
    public var campusName: String?
}

/// Everything visible (not trashed, and no trashed ancestor), in display order.
public struct LibrarySnapshot: Sendable, Equatable {
    public var campuses: [CampusNode] = []
    public var upcoming: [UpcomingItem] = []
    public var trashCount = 0
    public init() {}

    public var counts: HierarchyCounts {
        let terms = campuses.flatMap(\.terms)
        let subjects = terms.flatMap(\.subjects)
        return HierarchyCounts(campuses: campuses.count, terms: terms.count, subjects: subjects.count,
                               lessons: subjects.reduce(0) { $0 + $1.lessonCount })
    }

    public func campus(_ id: String) -> CampusNode? { campuses.first { $0.id == id } }
}

public struct SubjectDetail: Sendable, Equatable {
    public var subject: Subject
    public var term: Term
    public var campus: Campus
    /// Chronological order (see `LessonNumbering.sorted`).
    public var lessons: [Lesson]
    public var calendarItems: [CalendarItem]
    public var suggestedNextNumber: Int { LessonNumbering.suggestNext(existing: lessons.map(\.number)) }
    public var duplicateNumbers: Set<Int> { LessonNumbering.duplicates(in: lessons.map(\.number)) }
}

public struct TrashedItem: Sendable, Equatable, Identifiable {
    public var id: String
    public var kind: LibraryKind
    public var name: String
    public var trashedAt: Date
    /// Ancestor names, outermost first (empty for campuses).
    public var pathComponents: [String]
    /// Plain joined path, e.g. "Sharif › Fall 1405". UI should isolate components (see Strings.path).
    public var path: String { pathComponents.joined(separator: " › ") }
}

// MARK: - Repository

/// All reads and writes for campuses, terms, subjects, lessons and calendar items.
/// Deletion is two-step: `trash` (recoverable) then `deletePermanently` (only from Trash).
public struct LibraryRepository: Sendable {
    let db: AppDatabase
    public init(_ db: AppDatabase) { self.db = db }

    // MARK: Observation

    public func snapshot(now: Date = .now) throws -> LibrarySnapshot {
        try db.writer.read { try Self.fetchSnapshot($0, now: now) }
    }

    public func observeSnapshot() -> AsyncValueObservation<LibrarySnapshot> {
        ValueObservation.tracking { try Self.fetchSnapshot($0, now: .now) }.values(in: db.writer)
    }

    public func observeSubject(_ subjectId: String) -> AsyncValueObservation<SubjectDetail?> {
        ValueObservation.tracking { try Self.fetchSubjectDetail($0, subjectId: subjectId) }.values(in: db.writer)
    }

    public func subjectDetail(_ subjectId: String) throws -> SubjectDetail? {
        try db.writer.read { try Self.fetchSubjectDetail($0, subjectId: subjectId) }
    }

    static func fetchSnapshot(_ db: Database, now: Date) throws -> LibrarySnapshot {
        let notTrashed = Column("trashed_at") == nil
        let order = [Column("sort_order"), Column("created_at")]
        let campuses = try Campus.filter(notTrashed).order(order).fetchAll(db)
        let terms = Dictionary(grouping: try Term.filter(notTrashed).order(order).fetchAll(db), by: \.campusId)
        let subjects = Dictionary(grouping: try Subject.filter(notTrashed).order(order).fetchAll(db), by: \.termId)
        let lessonCounts = try Row.fetchAll(db, sql: """
            SELECT subject_id, COUNT(*) AS n FROM lesson WHERE trashed_at IS NULL GROUP BY subject_id
            """).reduce(into: [String: Int]()) { $0[$1["subject_id"]] = $1["n"] }
        let startOfToday = Calendar.current.startOfDay(for: now)
        let upcomingItems = try CalendarItem.filter(Column("due_at") >= startOfToday)
            .order(Column("due_at")).fetchAll(db)
        let nextExamBySubject = upcomingItems.filter { $0.kind == .exam }
            .reduce(into: [String: CalendarItem]()) { acc, item in
                if let s = item.subjectId, acc[s] == nil { acc[s] = item }
            }

        var snapshot = LibrarySnapshot()
        var subjectInfo: [String: (name: String, campus: String)] = [:]
        snapshot.campuses = campuses.map { campus in
            CampusNode(campus: campus, terms: (terms[campus.id] ?? []).map { term in
                TermNode(term: term, subjects: (subjects[term.id] ?? []).map { subject in
                    subjectInfo[subject.id] = (subject.name, campus.name)
                    return SubjectSummary(subject: subject, lessonCount: lessonCounts[subject.id] ?? 0,
                                          nextExam: nextExamBySubject[subject.id])
                })
            })
        }
        // Only show items whose subject is visible (or that have no subject).
        snapshot.upcoming = upcomingItems.compactMap { item in
            guard let sid = item.subjectId else { return UpcomingItem(item: item, subjectName: nil, campusName: nil) }
            guard let info = subjectInfo[sid] else { return nil }
            return UpcomingItem(item: item, subjectName: info.name, campusName: info.campus)
        }
        snapshot.trashCount = try LibraryKind.allCases.reduce(0) { sum, kind in
            sum + (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(kind.table) WHERE trashed_at IS NOT NULL") ?? 0)
        }
        return snapshot
    }

    static func fetchSubjectDetail(_ db: Database, subjectId: String) throws -> SubjectDetail? {
        guard let subject = try Subject.fetchOne(db, key: subjectId), subject.trashedAt == nil,
              let term = try Term.fetchOne(db, key: subject.termId), term.trashedAt == nil,
              let campus = try Campus.fetchOne(db, key: term.campusId), campus.trashedAt == nil else { return nil }
        let lessons = try Lesson.filter(Column("subject_id") == subjectId && Column("trashed_at") == nil).fetchAll(db)
        let items = try CalendarItem.filter(Column("subject_id") == subjectId).order(Column("due_at")).fetchAll(db)
        return SubjectDetail(subject: subject, term: term, campus: campus,
                             lessons: LessonNumbering.sorted(lessons), calendarItems: items)
    }

    // MARK: Create / update

    @discardableResult
    public func save(_ campus: Campus, now: Date = .now) throws -> Campus {
        var c = campus
        c.name = try Validation.name(c.name)
        c.updatedAt = now
        return try db.writer.write { db in
            if try !Campus.exists(db, key: c.id) {
                c.sortOrder = try Self.nextSortOrder(db, table: "campus", parentColumn: nil, parentId: nil)
                c.createdAt = now
            }
            try c.save(db)
            return c
        }
    }

    @discardableResult
    public func save(_ term: Term, now: Date = .now) throws -> Term {
        var t = term
        t.name = try Validation.name(t.name)
        try Validation.dateRange(t.startsOn, t.endsOn)
        t.updatedAt = now
        return try db.writer.write { db in
            if try !Term.exists(db, key: t.id) {
                t.sortOrder = try Self.nextSortOrder(db, table: "term", parentColumn: "campus_id", parentId: t.campusId)
                t.createdAt = now
            }
            try t.save(db)
            return t
        }
    }

    @discardableResult
    public func save(_ subject: Subject, now: Date = .now) throws -> Subject {
        var s = subject
        s.name = try Validation.name(s.name)
        s.updatedAt = now
        return try db.writer.write { db in
            if try !Subject.exists(db, key: s.id) {
                s.sortOrder = try Self.nextSortOrder(db, table: "subject", parentColumn: "term_id", parentId: s.termId)
                s.createdAt = now
            }
            try s.save(db)
            return s
        }
    }

    @discardableResult
    public func save(_ lesson: Lesson, now: Date = .now) throws -> Lesson {
        var l = lesson
        l.title = try Validation.name(l.title)
        try Validation.lessonNumber(l.number)
        l.updatedAt = now
        return try db.writer.write { db in
            if try !Lesson.exists(db, key: l.id) { l.createdAt = now }
            try l.save(db)
            return l
        }
    }

    @discardableResult
    public func save(_ item: CalendarItem, now: Date = .now) throws -> CalendarItem {
        var i = item
        i.title = try Validation.name(i.title)
        i.updatedAt = now
        return try db.writer.write { db in
            if try !CalendarItem.exists(db, key: i.id) { i.createdAt = now }
            try i.save(db)
            return i
        }
    }

    /// Calendar items have no trash: they're small and the UI confirms before deleting.
    public func deleteCalendarItem(id: String) throws {
        _ = try db.writer.write { try CalendarItem.deleteOne($0, key: id) }
    }

    public func nextLessonNumber(subjectId: String) throws -> Int {
        try db.writer.read { db in
            let numbers = try Int.fetchAll(db, sql: "SELECT number FROM lesson WHERE subject_id = ? AND trashed_at IS NULL",
                                           arguments: [subjectId])
            return LessonNumbering.suggestNext(existing: numbers)
        }
    }

    // MARK: Ordering

    /// Sets `sort_order` to match the given order (campuses, terms or subjects).
    public func move(_ kind: LibraryKind, orderedIds: [String]) throws {
        precondition(kind != .lesson, "lessons are ordered by number; use reorderLessons")
        try db.writer.write { db in
            for (i, id) in orderedIds.enumerated() {
                try db.execute(sql: "UPDATE \(kind.table) SET sort_order = ? WHERE id = ?", arguments: [i, id])
            }
        }
    }

    /// Explicit user reorder of a subject's lessons: renumbers them 1...n in the given order.
    public func reorderLessons(subjectId: String, orderedIds: [String], now: Date = .now) throws {
        try db.writer.write { db in
            for (i, id) in orderedIds.enumerated() {
                try db.execute(sql: "UPDATE lesson SET number = ?, updated_at = ? WHERE id = ? AND subject_id = ?",
                               arguments: [i + 1, now, id, subjectId])
            }
        }
    }

    // MARK: Trash

    public func trash(_ kind: LibraryKind, id: String, now: Date = .now) throws {
        try db.writer.write { db in
            try db.execute(sql: "UPDATE \(kind.table) SET trashed_at = ? WHERE id = ? AND trashed_at IS NULL",
                           arguments: [now, id])
            if db.changesCount == 0, try !Self.exists(db, kind, id) { throw LibraryError.notFound }
        }
    }

    /// Restores an item and any trashed ancestors, so it becomes visible again.
    public func restore(_ kind: LibraryKind, id: String) throws {
        try db.writer.write { db in
            guard try Self.exists(db, kind, id) else { throw LibraryError.notFound }
            var current: (LibraryKind, String)? = (kind, id)
            while let (k, i) = current {
                try db.execute(sql: "UPDATE \(k.table) SET trashed_at = NULL WHERE id = ?", arguments: [i])
                if let parent = k.parent, let column = k.parentColumn,
                   let parentId = try String.fetchOne(db, sql: "SELECT \(column) FROM \(k.table) WHERE id = ?", arguments: [i]) {
                    current = (parent, parentId)
                } else {
                    current = nil
                }
            }
        }
    }

    /// Permanently deletes a trashed item and everything inside it. Refuses items that are not in the Trash.
    public func deletePermanently(_ kind: LibraryKind, id: String) throws {
        try db.writer.write { db in
            let trashed = try Bool.fetchOne(db, sql: "SELECT trashed_at IS NOT NULL FROM \(kind.table) WHERE id = ?", arguments: [id])
            guard let trashed else { throw LibraryError.notFound }
            guard trashed else { throw LibraryError.notInTrash }
            try db.execute(sql: "DELETE FROM \(kind.table) WHERE id = ?", arguments: [id])
        }
    }

    /// Permanently deletes everything in the Trash. Returns the number of trashed items removed.
    @discardableResult
    public func emptyTrash() throws -> Int {
        try db.writer.write { db in
            var removed = 0
            for kind in LibraryKind.allCases {
                try db.execute(sql: "DELETE FROM \(kind.table) WHERE trashed_at IS NOT NULL")
                removed += db.changesCount
            }
            return removed
        }
    }

    public func trashedItems() throws -> [TrashedItem] {
        try db.writer.read(Self.fetchTrash)
    }

    public func observeTrash() -> AsyncValueObservation<[TrashedItem]> {
        ValueObservation.tracking(Self.fetchTrash).values(in: db.writer)
    }

    static func fetchTrash(_ db: Database) throws -> [TrashedItem] {
        var items: [TrashedItem] = []
        for kind in LibraryKind.allCases {
            let ids = try String.fetchAll(db, sql: "SELECT id FROM \(kind.table) WHERE trashed_at IS NOT NULL")
            items.append(contentsOf: try ids.compactMap { try trashedItem(db, kind, $0) })
        }
        return items.sorted { $0.trashedAt > $1.trashedAt }
    }

    static func trashedItem(_ db: Database, _ kind: LibraryKind, _ id: String) throws -> TrashedItem? {
        var names: [String] = []
        var current: (LibraryKind, String)? = (kind, id)
        var own: (String, Date)?
        while let (k, i) = current {
            let nameColumn = k == .lesson ? "title" : "name"
            let parentSelect = k.parentColumn.map { ", \($0) AS parent" } ?? ""
            guard let row = try Row.fetchOne(db, sql: "SELECT \(nameColumn) AS name, trashed_at\(parentSelect) FROM \(k.table) WHERE id = ?",
                                             arguments: [i]) else { return nil }
            if own == nil {
                guard let at: Date = row["trashed_at"] else { return nil }
                own = (row["name"], at)
            } else {
                names.insert(row["name"], at: 0)
            }
            current = k.parent.flatMap { p in (row["parent"] as String?).map { (p, $0) } }
        }
        guard let own else { return nil }
        return TrashedItem(id: id, kind: kind, name: own.0, trashedAt: own.1, pathComponents: names)
    }

    /// How many items live inside a campus/term/subject (for delete confirmations).
    public func contents(of kind: LibraryKind, id: String) throws -> HierarchyCounts {
        try db.writer.read { db in
            switch kind {
            case .campus:
                return HierarchyCounts(
                    terms: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM term WHERE campus_id = ?", arguments: [id]) ?? 0,
                    subjects: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM subject s JOIN term t ON t.id = s.term_id WHERE t.campus_id = ?", arguments: [id]) ?? 0,
                    lessons: try Int.fetchOne(db, sql: """
                        SELECT COUNT(*) FROM lesson l JOIN subject s ON s.id = l.subject_id JOIN term t ON t.id = s.term_id
                        WHERE t.campus_id = ?
                        """, arguments: [id]) ?? 0)
            case .term:
                return HierarchyCounts(
                    subjects: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM subject WHERE term_id = ?", arguments: [id]) ?? 0,
                    lessons: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM lesson l JOIN subject s ON s.id = l.subject_id WHERE s.term_id = ?", arguments: [id]) ?? 0)
            case .subject:
                return HierarchyCounts(lessons: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM lesson WHERE subject_id = ?", arguments: [id]) ?? 0)
            case .lesson:
                return HierarchyCounts()
            }
        }
    }

    /// Campus and subject that contain a lesson (for navigation).
    public func location(ofLesson lessonId: String) throws -> (campusId: String, subjectId: String)? {
        try db.writer.read { db in
            try Row.fetchOne(db, sql: """
                SELECT t.campus_id, l.subject_id FROM lesson l JOIN subject s ON s.id = l.subject_id
                JOIN term t ON t.id = s.term_id WHERE l.id = ?
                """, arguments: [lessonId]).map { ($0["campus_id"], $0["subject_id"]) }
        }
    }

    // MARK: Helpers

    static func exists(_ db: Database, _ kind: LibraryKind, _ id: String) throws -> Bool {
        try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM \(kind.table) WHERE id = ?)", arguments: [id]) ?? false
    }

    static func nextSortOrder(_ db: Database, table: String, parentColumn: String?, parentId: String?) throws -> Int {
        if let parentColumn, let parentId {
            return (try Int.fetchOne(db, sql: "SELECT MAX(sort_order) FROM \(table) WHERE \(parentColumn) = ?", arguments: [parentId]) ?? -1) + 1
        }
        return (try Int.fetchOne(db, sql: "SELECT MAX(sort_order) FROM \(table)") ?? -1) + 1
    }
}
