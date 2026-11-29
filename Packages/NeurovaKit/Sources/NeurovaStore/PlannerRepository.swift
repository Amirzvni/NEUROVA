import Foundation
import GRDB
import NeurovaDomain
import NeurovaLearning

public enum PlannerError: Error, Equatable {
    case notFound
    /// Moving deadline work onto or past its deadline.
    case afterDeadline
    case invalidMinutes
}

public struct PlanItemRecord: Sendable, Equatable, Identifiable {
    public var id: String
    public var day: String
    public var kind: PlanItemKind
    public var subjectId: String?
    public var subjectName: String?
    public var refId: String?
    public var title: String
    public var minutes: Int
    public var deadlineDay: String?
    public var done: Bool
    public var externalRef: String?
}

public struct StoredPlan: Sendable, Equatable {
    public var id: String
    public var createdAt: Date
    public var firstDay: String
    public var days: Int
    public var items: [PlanItemRecord]
    public var shortfalls: [PlanShortfall]
}

public struct Assignment: Sendable, Equatable, Identifiable {
    public var item: CalendarItem
    public var subjectName: String?
    public var estimateMinutes: Int?
    public var completed: Bool
    public var externalRef: String?
    public var id: String { item.id }
}

/// Availability, deadlines (exams and assignments) and the study plan.
public struct PlannerRepository: Sendable {
    let db: AppDatabase
    public init(_ db: AppDatabase) { self.db = db }

    public static let reviewSecondsPerCard = 30
    public static let examMinutesPerLesson = 30

    public static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    // MARK: Availability

    public func availability() throws -> Availability {
        try db.writer.read { db in
            var m: [Int: Int] = [:]
            for r in try Row.fetchAll(db, sql: "SELECT weekday, minutes FROM availability") { m[r["weekday"]] = r["minutes"] }
            return Availability(minutes: m)
        }
    }

    public func setAvailability(_ a: Availability) throws {
        try db.writer.write { db in
            try db.execute(sql: "DELETE FROM availability")
            for (day, minutes) in a.minutes where (1...7).contains(day) && minutes > 0 {
                try db.execute(sql: "INSERT INTO availability(weekday, minutes) VALUES (?, ?)", arguments: [day, min(minutes, 16 * 60)])
            }
        }
    }

    // MARK: Assignments

    public func assignments() throws -> [Assignment] {
        try db.writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT ci.*, s.name AS subject_name FROM calendar_item ci LEFT JOIN subject s ON s.id = ci.subject_id
                WHERE ci.kind IN ('assignment', 'exam') AND (s.id IS NULL OR s.trashed_at IS NULL) ORDER BY ci.due_at
                """).map { r in
                Assignment(item: try CalendarItem(row: r), subjectName: r["subject_name"], estimateMinutes: r["estimate_minutes"],
                           completed: (r["completed_at"] as Date?) != nil, externalRef: r["external_ref"])
            }
        }
    }

    public func setEstimate(_ itemId: String, minutes: Int?) throws {
        if let m = minutes, !(5...6000).contains(m) { throw PlannerError.invalidMinutes }
        try db.writer.write { try $0.execute(sql: "UPDATE calendar_item SET estimate_minutes = ? WHERE id = ?", arguments: [minutes, itemId]) }
    }

    public func setCompleted(_ itemId: String, _ done: Bool, now: Date = .now) throws {
        try db.writer.write { try $0.execute(sql: "UPDATE calendar_item SET completed_at = ? WHERE id = ?", arguments: [done ? now : nil, itemId]) }
    }

    // MARK: Plan

    /// Everything the planner needs, from the database: deadlines in range, review forecast, unread lessons.
    public func input(today: Date, days: Int, calendar: Calendar) throws -> PlanInput {
        let start = calendar.startOfDay(for: today)
        guard let end = calendar.date(byAdding: .day, value: days, to: start) else { throw PlannerError.notFound }
        return try db.writer.read { db in
            let availability = try Self.readAvailability(db)
            var deadlines: [PlanDeadline] = []
            for r in try Row.fetchAll(db, sql: """
                SELECT ci.id, ci.kind, ci.subject_id, ci.title, ci.due_at, ci.estimate_minutes FROM calendar_item ci
                LEFT JOIN subject s ON s.id = ci.subject_id
                WHERE ci.kind IN ('exam', 'assignment') AND ci.completed_at IS NULL AND ci.due_at >= ? AND ci.due_at < ?
                  AND (s.id IS NULL OR s.trashed_at IS NULL)
                """, arguments: [start, end]) {
                let kind: PlanDeadline.Kind = (r["kind"] as String) == "exam" ? .exam : .assignment
                let estimate: Int? = r["estimate_minutes"]
                var minutes = estimate ?? 60
                if kind == .exam, estimate == nil, let sid = r["subject_id"] as String? {
                    // Lessons in the exam's preparation if there is one, else every lesson with notes in the subject.
                    let prepLessons = try String.fetchOne(db, sql: """
                        SELECT lesson_ids_json FROM exam_prep WHERE calendar_item_id = ? AND deleted_at IS NULL ORDER BY created_at DESC LIMIT 1
                        """, arguments: [r["id"] as String])
                        .flatMap { try? JSONDecoder().decode([String].self, from: Data($0.utf8)) }?.count
                    let lessons = try prepLessons ?? Int.fetchOne(db, sql: """
                        SELECT COUNT(*) FROM lesson WHERE subject_id = ? AND trashed_at IS NULL AND current_version_id IS NOT NULL
                        """, arguments: [sid]) ?? 1
                    minutes = max(1, lessons) * Self.examMinutesPerLesson + StudyPlanner.practiceExamMinutes
                }
                deadlines.append(PlanDeadline(id: r["id"], kind: kind, subjectId: r["subject_id"], title: r["title"], due: r["due_at"], minutes: minutes))
            }
            // Review forecast: cards due by the end of each day (overdue ones count today).
            var reviews: [Int: [String: Int]] = [:]
            for r in try Row.fetchAll(db, sql: """
                SELECT c.subject_id, c.due_at FROM card c JOIN lesson l ON l.id = c.lesson_id JOIN subject s ON s.id = c.subject_id
                WHERE c.deleted_at IS NULL AND c.suspended_at IS NULL AND c.reps > 0 AND l.trashed_at IS NULL AND s.trashed_at IS NULL AND c.due_at < ?
                """, arguments: [end]) {
                let due: Date = r["due_at"]
                let d = max(0, calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: due)).day ?? 0)
                reviews[d, default: [:]][r["subject_id"], default: 0] += 1
            }
            let minutes = reviews.mapValues { $0.mapValues { max(5, Int((Double($0 * Self.reviewSecondsPerCard) / 60).rounded(.up))) } }
            let unread = try Row.fetchAll(db, sql: """
                SELECT l.id, l.subject_id, l.title FROM lesson l JOIN subject s ON s.id = l.subject_id
                WHERE l.trashed_at IS NULL AND s.trashed_at IS NULL AND l.current_version_id IS NOT NULL
                  AND NOT EXISTS (SELECT 1 FROM activity_event e WHERE e.kind = 'lesson_read' AND e.lesson_id = l.id)
                ORDER BY s.sort_order, l.number
                """).map { (subjectId: $0["subject_id"] as String, lessonId: $0["id"] as String, title: $0["title"] as String) }
            return PlanInput(today: today, days: days, availability: availability, deadlines: deadlines, reviews: minutes, unread: unread)
        }
    }

    /// Makes a new plan (the previous one is archived, never deleted) and returns it.
    @discardableResult
    public func generate(today: Date = .now, days: Int = 14, calendar: Calendar) throws -> StoredPlan {
        let input = try input(today: today, days: days, calendar: calendar)
        let result = StudyPlanner.plan(input, calendar: calendar)
        let start = calendar.startOfDay(for: today)
        let planId = UUID().uuidString
        try db.writer.write { db in
            try db.execute(sql: "UPDATE study_plan SET status = 'archived' WHERE status = 'active'")
            try db.execute(sql: "INSERT INTO study_plan(id, created_at, status, first_day, days, report_json) VALUES (?, ?, 'active', ?, ?, ?)",
                           arguments: [planId, today, Self.dayKey(start, calendar: calendar), days, try Self.json(result.shortfalls)])
            for (i, item) in result.items.enumerated() {
                let day = calendar.date(byAdding: .day, value: item.day, to: start) ?? start
                let last = item.lastDay.flatMap { calendar.date(byAdding: .day, value: $0, to: start) }
                try db.execute(sql: """
                    INSERT INTO study_plan_item(id, plan_id, day, subject_id, kind, ref_id, title, minutes, sort, deadline_day)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [UUID().uuidString, planId, Self.dayKey(day, calendar: calendar), item.subjectId, item.kind.rawValue,
                                     item.refId, item.title, item.minutes, i, last.map { Self.dayKey($0, calendar: calendar) }])
            }
        }
        guard let plan = try activePlan() else { throw PlannerError.notFound }
        return plan
    }

    public func activePlan() throws -> StoredPlan? { try db.writer.read(Self.fetchActive) }

    public func observeActivePlan() -> AsyncValueObservation<StoredPlan?> {
        ValueObservation.tracking(Self.fetchActive).values(in: db.writer)
    }

    static func fetchActive(_ db: Database) throws -> StoredPlan? {
        guard let p = try Row.fetchOne(db, sql: "SELECT * FROM study_plan WHERE status = 'active' ORDER BY created_at DESC LIMIT 1") else { return nil }
        let items = try Row.fetchAll(db, sql: """
            SELECT i.*, s.name AS subject_name FROM study_plan_item i LEFT JOIN subject s ON s.id = i.subject_id
            WHERE i.plan_id = ? ORDER BY i.day, i.sort
            """, arguments: [p["id"] as String]).map { r in
            PlanItemRecord(id: r["id"], day: r["day"], kind: PlanItemKind(rawValue: r["kind"]) ?? .readLesson, subjectId: r["subject_id"],
                           subjectName: r["subject_name"], refId: r["ref_id"], title: r["title"], minutes: r["minutes"],
                           deadlineDay: r["deadline_day"], done: (r["done_at"] as Date?) != nil, externalRef: r["external_ref"])
        }
        let shortfalls = (try? JSONDecoder.neurova.decode([PlanShortfall].self, from: Data((p["report_json"] as String).utf8))) ?? []
        return StoredPlan(id: p["id"], createdAt: p["created_at"], firstDay: p["first_day"], days: p["days"], items: items, shortfalls: shortfalls)
    }

    // MARK: Adjusting

    /// Moves an item to another day. Deadline work can't move onto a day after its last allowed day.
    /// Returns the minutes planned on the target day afterwards (the UI warns when that exceeds availability).
    @discardableResult
    public func move(_ itemId: String, toDay day: String) throws -> Int {
        try db.writer.write { db in
            guard let r = try Row.fetchOne(db, sql: "SELECT plan_id, deadline_day FROM study_plan_item WHERE id = ?", arguments: [itemId]) else {
                throw PlannerError.notFound
            }
            if let last = r["deadline_day"] as String?, day > last { throw PlannerError.afterDeadline }
            try db.execute(sql: "UPDATE study_plan_item SET day = ? WHERE id = ?", arguments: [day, itemId])
            return try Int.fetchOne(db, sql: "SELECT SUM(minutes) FROM study_plan_item WHERE plan_id = ? AND day = ?",
                                    arguments: [r["plan_id"] as String, day]) ?? 0
        }
    }

    public func setMinutes(_ itemId: String, _ minutes: Int) throws {
        guard (5...600).contains(minutes) else { throw PlannerError.invalidMinutes }
        try db.writer.write { try $0.execute(sql: "UPDATE study_plan_item SET minutes = ? WHERE id = ?", arguments: [minutes, itemId]) }
    }

    public func setDone(_ itemId: String, _ done: Bool, now: Date = .now) throws {
        try db.writer.write { try $0.execute(sql: "UPDATE study_plan_item SET done_at = ? WHERE id = ?", arguments: [done ? now : nil, itemId]) }
    }

    public func removeItem(_ itemId: String) throws {
        try db.writer.write { try $0.execute(sql: "DELETE FROM study_plan_item WHERE id = ?", arguments: [itemId]) }
    }

    // MARK: Helpers

    static func readAvailability(_ db: Database) throws -> Availability {
        var m: [Int: Int] = [:]
        for r in try Row.fetchAll(db, sql: "SELECT weekday, minutes FROM availability") { m[r["weekday"]] = r["minutes"] }
        return Availability(minutes: m)
    }

    static func json<T: Encodable>(_ v: T) throws -> String { String(decoding: try JSONEncoder.neurova.encode(v), as: UTF8.self) }
}
