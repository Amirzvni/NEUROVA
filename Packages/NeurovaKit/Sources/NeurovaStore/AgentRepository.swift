import Foundation
import GRDB
import NeurovaDomain

public enum AgentRepositoryError: Error, Equatable {
    case shiftAlreadyActive
    case noActiveShift
    case emptyMemory
    case memoryTooLong
}

/// Things that need the student, collected for the Start Shift overview.
public struct AttentionItems: Sendable, Equatable {
    public struct ImportLine: Sendable, Equatable, Identifiable {
        public var id: String, name: String, status: ImportStatus, openFlags: Int
    }
    public struct LessonLine: Sendable, Equatable, Identifiable {
        public var id: String, number: Int, title: String, subjectName: String
    }
    public struct ExamLine: Sendable, Equatable, Identifiable {
        public var id: String, title: String, subjectName: String?, dueAt: Date
    }
    public var imports: [ImportLine] = []
    public var lessonsToPublish: [LessonLine] = []
    public var upcomingExams: [ExamLine] = []
    public init() {}
}

/// CORTANA's persistent state: shifts, memory and the task views shown in the task manager.
public struct AgentRepository: Sendable {
    let db: AppDatabase
    public init(_ db: AppDatabase) { self.db = db }

    // MARK: Shifts

    public func activeShift() throws -> Shift? {
        try db.writer.read { try Self.fetchShift($0, where: "status IN ('active', 'ending')") }
    }

    public func shift(_ id: String) throws -> Shift? {
        try db.writer.read { try Self.fetchShift($0, where: "id = ?", [id]) }
    }

    public func shifts(limit: Int = 30) throws -> [Shift] {
        try db.writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM shift ORDER BY started_at DESC LIMIT ?", arguments: [limit]).map(Self.shift)
        }
    }

    public func observeShifts(limit: Int = 30) -> AsyncValueObservation<[Shift]> {
        ValueObservation.tracking { db in
            try Row.fetchAll(db, sql: "SELECT * FROM shift ORDER BY started_at DESC LIMIT ?", arguments: [limit]).map(Self.shift)
        }.values(in: db.writer)
    }

    /// The most recent finished shift's report ("previous checkpoint").
    public func lastReport() throws -> ShiftReport? {
        try db.writer.read { db in
            try Self.fetchShift(db, where: "status NOT IN ('active', 'ending') AND report_json IS NOT NULL ORDER BY ended_at DESC LIMIT 1")?.report
        }
    }

    public func beginShift(now: Date = .now) throws -> Shift {
        try db.writer.write { db in
            if try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM shift WHERE status IN ('active', 'ending')") ?? 0 > 0 {
                throw AgentRepositoryError.shiftAlreadyActive
            }
            let id = UUID().uuidString
            try db.execute(sql: "INSERT INTO shift(id, started_at, status) VALUES (?, ?, 'active')", arguments: [id, now])
            return Shift(id: id, startedAt: now, endedAt: nil, status: .active, report: nil)
        }
    }

    public func markEnding(_ id: String) throws {
        try db.writer.write { try $0.execute(sql: "UPDATE shift SET status = 'ending' WHERE id = ? AND status = 'active'", arguments: [id]) }
    }

    /// Closes a shift with a report built from what the database says actually happened.
    @discardableResult
    public func closeShift(_ id: String, status: ShiftStatus, forcedStop: Bool = false, now: Date = .now) throws -> ShiftReport {
        try db.writer.write { db in
            guard let shift = try Self.fetchShift(db, where: "id = ?", [id]) else { throw AgentRepositoryError.noActiveShift }
            let interrupted = status == .interrupted
            // An interrupted shift ends when its last recorded work happened, not when the app was reopened.
            let end = interrupted ? (try Self.lastActivity(db, since: shift.startedAt) ?? shift.startedAt) : now
            var report = try Self.buildReport(db, from: shift.startedAt, to: end)
            report.forcedStop = forcedStop
            report.interrupted = interrupted
            let final: ShiftStatus = status == .ended && report.hadErrors ? .endedWithErrors : status
            try db.execute(sql: "UPDATE shift SET status = ?, ended_at = ?, report_json = ? WHERE id = ?",
                           arguments: [final.rawValue, end, try Self.json(report), id])
            return report
        }
    }

    /// App quit (synchronous; the app can't wait): running work is paused for the next shift and an open shift
    /// is closed with an honest report. Call after the `claude` processes were stopped.
    @discardableResult
    public func closeOnQuit(now: Date = .now) throws -> ShiftReport? {
        let paused = try pauseRunning(now: now)
        guard let s = try activeShift() else { return nil }
        return try closeShift(s.id, status: .interrupted, forcedStop: paused > 0, now: now)
    }

    static func lastActivity(_ db: Database, since: Date) throws -> Date? {
        let candidates = [
            try Date.fetchOne(db, sql: "SELECT MAX(updated_at) FROM agent_task WHERE updated_at >= ?", arguments: [since]),
            try Date.fetchOne(db, sql: "SELECT MAX(COALESCE(completed_at, started_at)) FROM agent_task_step WHERE started_at >= ?", arguments: [since]),
        ].compactMap { $0 }
        return candidates.max()
    }

    /// Facts only: completed means `completed_at` inside the shift; everything else not completed is unfinished.
    static func buildReport(_ db: Database, from start: Date, to end: Date) throws -> ShiftReport {
        let lines = try taskLines(db)
        let completedIds = Set(try String.fetchAll(db, sql: """
            SELECT id FROM agent_task WHERE status = 'completed' AND completed_at >= ? AND completed_at <= ?
            """, arguments: [start, end]))
        let steps = try Int.fetchOne(db, sql: """
            SELECT COUNT(*) FROM agent_task_step WHERE status = 'completed' AND completed_at >= ? AND completed_at <= ?
            """, arguments: [start, end]) ?? 0
        let errors = try Row.fetchAll(db, sql: """
            SELECT t.title, s.key FROM agent_task_step s JOIN agent_task t ON t.id = s.task_id
            WHERE s.status = 'failed' AND s.started_at >= ? AND s.started_at <= ? ORDER BY s.started_at
            """, arguments: [start, end]).map { "\($0["title"] as String) — \($0["key"] as String)" }
        let approved = try String.fetchAll(db, sql: """
            SELECT display_name FROM import_item WHERE status = 'approved' AND updated_at >= ? AND updated_at <= ? ORDER BY updated_at
            """, arguments: [start, end])
        let versions = try Int.fetchOne(db, sql: """
            SELECT COUNT(*) FROM lesson_version WHERE created_by IN ('user', 'restore') AND created_at >= ? AND created_at <= ?
            """, arguments: [start, end]) ?? 0
        let flags = try Int.fetchOne(db, sql: """
            SELECT COUNT(*) FROM review_flag WHERE status != 'open' AND resolved_at >= ? AND resolved_at <= ?
            """, arguments: [start, end]) ?? 0
        let memories = try String.fetchAll(db, sql: """
            SELECT content FROM agent_memory WHERE created_at >= ? AND created_at <= ? ORDER BY created_at
            """, arguments: [start, end])
        let unfinished = lines.filter { $0.status != .completed }
        return ShiftReport(
            startedAt: start, endedAt: end,
            completed: lines.filter { completedIds.contains($0.id) },
            stepsCompleted: steps,
            unfinished: unfinished,
            blockers: unfinished.filter { $0.status == .blocked },
            errors: errors, approvedImports: approved, versionsSaved: versions, flagsResolved: flags, memoriesAdded: memories)
    }

    // MARK: Tasks

    /// All tasks as task-manager lines (newest activity first within status groups is left to the UI).
    public func taskLines() throws -> [TaskLine] { try db.writer.read(Self.taskLines) }

    public func observeTaskLines() -> AsyncValueObservation<[TaskLine]> {
        ValueObservation.tracking(Self.taskLines).values(in: db.writer)
    }

    static func taskLines(_ db: Database) throws -> [TaskLine] {
        try Row.fetchAll(db, sql: """
            SELECT t.*, (SELECT COUNT(*) FROM agent_task_step s WHERE s.task_id = t.id AND s.status = 'completed') AS steps_done
            FROM agent_task t ORDER BY t.priority DESC, t.created_at
            """).map { row in
            TaskLine(id: row["id"], kind: row["kind"], title: row["title"],
                     status: AgentTaskStatus(rawValue: row["status"]) ?? .paused, progress: row["progress"],
                     nextAction: row["next_action"], lastError: row["last_error"], stepsDone: row["steps_done"])
        }
    }

    /// Completed step keys of a task (its checkpoints).
    public func completedStepKeys(_ taskId: String) throws -> [String] {
        try db.writer.read { db in
            try String.fetchAll(db, sql: "SELECT key FROM agent_task_step WHERE task_id = ? AND status = 'completed' ORDER BY completed_at",
                                arguments: [taskId])
        }
    }

    /// Manual pause of a task that is not running. Running tasks are paused by the shift manager.
    public func pause(_ taskId: String, now: Date = .now) throws {
        try db.writer.write { db in
            try db.execute(sql: """
                UPDATE agent_task SET status = 'paused', next_action = ?, not_before = NULL, updated_at = ?
                WHERE id = ? AND status IN ('pending', 'blocked', 'in_progress')
                """, arguments: [NextAction.pausedByUser.rawValue, now, taskId])
        }
    }

    /// Manual resume: a paused task becomes runnable again (it continues after its last completed step).
    public func resume(_ taskId: String, now: Date = .now) throws {
        try db.writer.write { db in
            try db.execute(sql: """
                UPDATE agent_task SET status = 'pending', next_action = NULL, not_before = NULL, updated_at = ?
                WHERE id = ? AND status = 'paused'
                """, arguments: [now, taskId])
        }
    }

    /// Start Shift: makes eligible tasks runnable. Tasks waiting for a student decision stay where they are.
    /// Returns the ids that were resumed.
    @discardableResult
    public func resumeEligible(now: Date = .now) throws -> [String] {
        try db.writer.write { db in
            let rows = try Row.fetchAll(db, sql: "SELECT id, status, next_action, not_before FROM agent_task WHERE status IN ('paused', 'blocked', 'pending')")
            var resumed: [String] = []
            for row in rows {
                let id: String = row["id"]
                let status = AgentTaskStatus(rawValue: row["status"]) ?? .paused
                let next = (row["next_action"] as String?).flatMap(NextAction.init(rawValue:))
                switch status {
                case .pending:
                    // Already runnable; retry waits (backoff) are cut short because the student asked CORTANA to work now.
                    if next == .retryLater || (row["not_before"] as Date?) != nil {
                        try db.execute(sql: "UPDATE agent_task SET not_before = NULL, updated_at = ? WHERE id = ?", arguments: [now, id])
                    }
                    resumed.append(id)
                case .paused, .blocked:
                    guard let next, next.resumesOnShiftStart else { continue }
                    try db.execute(sql: "UPDATE agent_task SET status = 'pending', next_action = NULL, not_before = NULL, updated_at = ? WHERE id = ?",
                                   arguments: [now, id])
                    resumed.append(id)
                default: continue
                }
            }
            return resumed
        }
    }

    /// End Shift: anything still marked running is paused for the next shift (never completed).
    @discardableResult
    public func pauseRunning(except running: Set<String> = [], now: Date = .now) throws -> Int {
        try db.writer.write { db in
            let ids = try String.fetchAll(db, sql: "SELECT id FROM agent_task WHERE status = 'in_progress'")
            var count = 0
            for id in ids where !running.contains(id) {
                try db.execute(sql: "UPDATE agent_task_step SET status = 'pending' WHERE task_id = ? AND status = 'in_progress'", arguments: [id])
                try db.execute(sql: "UPDATE agent_task SET status = 'paused', next_action = ?, updated_at = ? WHERE id = ?",
                               arguments: [NextAction.resumeNextShift.rawValue, now, id])
                count += 1
            }
            return count
        }
    }

    /// Pauses one task for the next shift (used when its step was stopped at End Shift).
    public func pauseForNextShift(_ taskId: String, now: Date = .now) throws {
        try db.writer.write { db in
            try db.execute(sql: "UPDATE agent_task_step SET status = 'pending' WHERE task_id = ? AND status = 'in_progress'", arguments: [taskId])
            try db.execute(sql: """
                UPDATE agent_task SET status = 'paused', next_action = ?, updated_at = ? WHERE id = ? AND status IN ('pending', 'in_progress')
                """, arguments: [NextAction.resumeNextShift.rawValue, now, taskId])
        }
    }

    // MARK: Attention

    public func attention(now: Date = .now, examHorizonDays: Int = 14) throws -> AttentionItems {
        try db.writer.read { db in
            var a = AttentionItems()
            a.imports = try Row.fetchAll(db, sql: """
                SELECT i.id, i.display_name, i.status,
                  (SELECT COUNT(*) FROM review_flag f WHERE f.import_item_id = i.id AND f.status = 'open') AS open_flags
                FROM import_item i WHERE i.status IN ('duplicate', 'awaiting_destination', 'awaiting_review', 'failed')
                ORDER BY i.created_at
                """).map { .init(id: $0["id"], name: $0["display_name"], status: ImportStatus(rawValue: $0["status"]) ?? .failed, openFlags: $0["open_flags"]) }
            a.lessonsToPublish = try Row.fetchAll(db, sql: """
                SELECT l.id, l.number, l.title, s.name AS subject FROM lesson l JOIN subject s ON s.id = l.subject_id
                JOIN term t ON t.id = s.term_id JOIN campus c ON c.id = t.campus_id
                WHERE l.status = 'in_review' AND l.current_version_id IS NOT NULL
                  AND l.trashed_at IS NULL AND s.trashed_at IS NULL AND t.trashed_at IS NULL AND c.trashed_at IS NULL
                  AND NOT EXISTS (SELECT 1 FROM agent_task k WHERE k.kind = 'compose' AND k.status != 'completed'
                                  AND json_extract(k.payload_json, '$.lessonId') = l.id)
                ORDER BY l.updated_at
                """).map { .init(id: $0["id"], number: $0["number"], title: $0["title"], subjectName: $0["subject"]) }
            let horizon = now.addingTimeInterval(TimeInterval(examHorizonDays) * 86_400)
            a.upcomingExams = try Row.fetchAll(db, sql: """
                SELECT ci.id, ci.title, ci.due_at, s.name AS subject FROM calendar_item ci LEFT JOIN subject s ON s.id = ci.subject_id
                WHERE ci.kind = 'exam' AND ci.due_at >= ? AND ci.due_at <= ? AND (s.id IS NULL OR s.trashed_at IS NULL)
                ORDER BY ci.due_at
                """, arguments: [Calendar.current.startOfDay(for: now), horizon])
                .map { .init(id: $0["id"], title: $0["title"], subjectName: $0["subject"], dueAt: $0["due_at"]) }
            return a
        }
    }

    // MARK: Memory

    public func memories() throws -> [MemoryItem] {
        try db.writer.read { try Row.fetchAll($0, sql: "SELECT * FROM agent_memory ORDER BY kind, created_at").map(Self.memory) }
    }

    public func observeMemories() -> AsyncValueObservation<[MemoryItem]> {
        ValueObservation.tracking { try Row.fetchAll($0, sql: "SELECT * FROM agent_memory ORDER BY kind, created_at").map(Self.memory) }
            .values(in: db.writer)
    }

    /// Adds or updates a memory. Content is trimmed and length-limited; empty content is refused.
    @discardableResult
    public func saveMemory(_ item: MemoryItem, now: Date = .now) throws -> MemoryItem {
        var item = item
        item.content = item.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !item.content.isEmpty else { throw AgentRepositoryError.emptyMemory }
        guard item.content.count <= MemoryItem.maxLength else { throw AgentRepositoryError.memoryTooLong }
        item.content = PersianText.normalize(item.content)
        let saved = item
        try db.writer.write { db in
            try db.execute(sql: """
                INSERT INTO agent_memory(id, kind, content, source, subject_id, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET kind = excluded.kind, content = excluded.content, subject_id = excluded.subject_id,
                  updated_at = excluded.updated_at
                """, arguments: [saved.id, saved.kind.rawValue, saved.content, saved.source.rawValue, saved.subjectId, now, now])
        }
        item.updatedAt = now
        return item
    }

    /// "Forget": the student confirmed in the UI. Memory is CORTANA's notebook, not lesson content.
    public func forget(_ id: String) throws {
        try db.writer.write { try $0.execute(sql: "DELETE FROM agent_memory WHERE id = ?", arguments: [id]) }
    }

    // MARK: Row mapping

    static func fetchShift(_ db: Database, where clause: String, _ args: StatementArguments = []) throws -> Shift? {
        try Row.fetchOne(db, sql: "SELECT * FROM shift WHERE \(clause)", arguments: args).map(shift)
    }

    static func shift(_ row: Row) -> Shift {
        let report = (row["report_json"] as String?).flatMap { try? JSONDecoder.neurova.decode(ShiftReport.self, from: Data($0.utf8)) }
        return Shift(id: row["id"], startedAt: row["started_at"], endedAt: row["ended_at"],
                     status: ShiftStatus(rawValue: row["status"]) ?? .interrupted, report: report)
    }

    static func memory(_ row: Row) -> MemoryItem {
        MemoryItem(id: row["id"], kind: MemoryKind(rawValue: row["kind"]) ?? .fact, content: row["content"],
                   source: MemorySource(rawValue: row["source"]) ?? .user, subjectId: row["subject_id"],
                   createdAt: row["created_at"], updatedAt: row["updated_at"])
    }

    static func json<T: Encodable>(_ v: T) throws -> String { String(decoding: try JSONEncoder.neurova.encode(v), as: UTF8.self) }
}
