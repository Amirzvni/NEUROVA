import Foundation
import GRDB
import NeurovaDomain

public struct AgentTask: Sendable, Equatable, Identifiable {
    public var id: String
    public var kind: String
    public var title: String
    public var status: AgentTaskStatus
    public var priority: Int
    public var progress: Double
    public var payloadJSON: String
    public var nextAction: String?
    public var lastError: String?
    public var attempts: Int
    public var notBefore: Date?
    public var idempotencyKey: String
    public var createdAt: Date
    public var updatedAt: Date
    public var completedAt: Date?

    init(row: Row) {
        id = row["id"]; kind = row["kind"]; title = row["title"]
        status = AgentTaskStatus(rawValue: row["status"]) ?? .paused
        priority = row["priority"]; progress = row["progress"]; payloadJSON = row["payload_json"]
        nextAction = row["next_action"]; lastError = row["last_error"]; attempts = row["attempts"]
        notBefore = row["not_before"]; idempotencyKey = row["idempotency_key"]
        createdAt = row["created_at"]; updatedAt = row["updated_at"]; completedAt = row["completed_at"]
    }
}

/// Persistent, crash-safe work queue. A task is a sequence of named steps; a step's output must be
/// written in the same transaction that marks it completed (`completeStep(_:...)` takes the `Database`),
/// so after a crash a step either fully happened or will run again — never half, never twice.
public struct TaskRepository: Sendable {
    let db: AppDatabase
    public init(_ db: AppDatabase) { self.db = db }

    // MARK: Tasks

    /// Inserts a task inside an existing transaction. Returns the existing task id if the idempotency key exists.
    @discardableResult
    public static func insert(_ db: Database, kind: String, title: String, payloadJSON: String = "{}",
                              idempotencyKey: String, priority: Int = 0, now: Date = .now) throws -> String {
        if let existing = try String.fetchOne(db, sql: "SELECT id FROM agent_task WHERE idempotency_key = ?", arguments: [idempotencyKey]) {
            return existing
        }
        let id = UUID().uuidString
        try db.execute(sql: """
            INSERT INTO agent_task(id, kind, title, status, priority, payload_json, idempotency_key, created_at, updated_at)
            VALUES (?, ?, ?, 'pending', ?, ?, ?, ?, ?)
            """, arguments: [id, kind, title, priority, payloadJSON, idempotencyKey, now, now])
        return id
    }

    public func task(_ id: String) throws -> AgentTask? {
        try db.writer.read { try Row.fetchOne($0, sql: "SELECT * FROM agent_task WHERE id = ?", arguments: [id]).map(AgentTask.init) }
    }

    public func tasks() throws -> [AgentTask] {
        try db.writer.read { try Row.fetchAll($0, sql: "SELECT * FROM agent_task ORDER BY created_at").map(AgentTask.init) }
    }

    /// After a crash or quit: anything that was running is runnable again. Completed steps are untouched.
    @discardableResult
    public func recoverInterrupted(now: Date = .now) throws -> Int {
        try db.writer.write { db in
            try db.execute(sql: "UPDATE agent_task_step SET status = 'pending' WHERE status = 'in_progress'")
            try db.execute(sql: "UPDATE agent_task SET status = 'pending', updated_at = ? WHERE status = 'in_progress'", arguments: [now])
            return db.changesCount
        }
    }

    /// A task's title for work about one lesson: the lesson's own title, so the task list says what it is about.
    public static func lessonTitle(_ db: Database, _ lessonId: String) throws -> String {
        try String.fetchOne(db, sql: "SELECT title FROM lesson WHERE id = ?", arguments: [lessonId]) ?? "—"
    }

    /// Takes the next runnable task (pending, not delayed) and marks it in progress.
    /// `excluding`: tasks whose earlier run is still alive in this process (abandoned after a forced stop).
    /// `kinds` / `notKinds`: limit the claim to one lane of work (D71).
    public func claimNext(now: Date = .now, excluding: Set<String> = [], kinds: Set<String>? = nil,
                          notKinds: Set<String>? = nil) throws -> AgentTask? {
        try db.writer.write { db in
            var skip = excluding.isEmpty ? "" : " AND id NOT IN (\(databaseQuestionMarks(count: excluding.count)))"
            var extra: [String] = Array(excluding)
            if let kinds { skip += " AND kind IN (\(databaseQuestionMarks(count: kinds.count)))"; extra += kinds.sorted() }
            if let notKinds { skip += " AND kind NOT IN (\(databaseQuestionMarks(count: notKinds.count)))"; extra += notKinds.sorted() }
            guard let row = try Row.fetchOne(db, sql: """
                SELECT * FROM agent_task WHERE status = 'pending' AND (not_before IS NULL OR not_before <= ?)\(skip)
                ORDER BY priority DESC, created_at LIMIT 1
                """, arguments: StatementArguments([now] as [(any DatabaseValueConvertible)?]) + StatementArguments(extra)) else { return nil }
            var task = AgentTask(row: row)
            try db.execute(sql: "UPDATE agent_task SET status = 'in_progress', updated_at = ? WHERE id = ?", arguments: [now, task.id])
            task.status = .inProgress
            return task
        }
    }

    /// Earliest time a delayed pending task becomes runnable.
    public func nextWakeUp() throws -> Date? {
        try db.writer.read {
            try Date.fetchOne($0, sql: "SELECT MIN(not_before) FROM agent_task WHERE status = 'pending' AND not_before IS NOT NULL")
        }
    }

    public func update(_ id: String, status: AgentTaskStatus, nextAction: String? = nil, lastError: String? = nil,
                       notBefore: Date? = nil, progress: Double? = nil, incrementAttempts: Bool = false, now: Date = .now) throws {
        try db.writer.write { db in
            try Self.update(db, id, status: status, nextAction: nextAction, lastError: lastError, notBefore: notBefore,
                            progress: progress, incrementAttempts: incrementAttempts, now: now)
        }
    }

    public static func update(_ db: Database, _ id: String, status: AgentTaskStatus, nextAction: String? = nil, lastError: String? = nil,
                              notBefore: Date? = nil, progress: Double? = nil, incrementAttempts: Bool = false, now: Date = .now) throws {
        try db.execute(sql: """
            UPDATE agent_task SET status = ?, next_action = ?, last_error = ?, not_before = ?,
              progress = COALESCE(?, progress), attempts = attempts + ?, updated_at = ?,
              completed_at = CASE WHEN ? = 'completed' THEN ? ELSE completed_at END
            WHERE id = ?
            """, arguments: [status.rawValue, nextAction, lastError, notBefore, progress, incrementAttempts ? 1 : 0, now,
                             status.rawValue, now, id])
    }

    // MARK: Steps

    public func stepStatus(_ taskId: String, _ key: String) throws -> StepStatus? {
        try db.writer.read { db in
            try String.fetchOne(db, sql: "SELECT status FROM agent_task_step WHERE task_id = ? AND key = ?", arguments: [taskId, key])
                .flatMap(StepStatus.init(rawValue:))
        }
    }

    public func completedSteps(_ taskId: String) throws -> Set<String> {
        try db.writer.read { db in
            Set(try String.fetchAll(db, sql: "SELECT key FROM agent_task_step WHERE task_id = ? AND status = 'completed'", arguments: [taskId]))
        }
    }

    public func beginStep(_ taskId: String, _ key: String, now: Date = .now) throws {
        try db.writer.write { db in
            try db.execute(sql: """
                INSERT INTO agent_task_step(id, task_id, key, status, attempts, started_at) VALUES (?, ?, ?, 'in_progress', 1, ?)
                ON CONFLICT(task_id, key) DO UPDATE SET status = 'in_progress', attempts = attempts + 1, started_at = excluded.started_at
                """, arguments: [UUID().uuidString, taskId, key, now])
        }
    }

    /// Marks a step completed. Call inside the same `write` that stores the step's output.
    public static func completeStep(_ db: Database, _ taskId: String, _ key: String, now: Date = .now) throws {
        try db.execute(sql: """
            INSERT INTO agent_task_step(id, task_id, key, status, attempts, started_at, completed_at) VALUES (?, ?, ?, 'completed', 1, ?, ?)
            ON CONFLICT(task_id, key) DO UPDATE SET status = 'completed', completed_at = excluded.completed_at, error = NULL
            """, arguments: [UUID().uuidString, taskId, key, now, now])
    }

    public func failStep(_ taskId: String, _ key: String, error: String) throws {
        try db.writer.write { db in
            try db.execute(sql: "UPDATE agent_task_step SET status = 'failed', error = ? WHERE task_id = ? AND key = ?",
                           arguments: [String(error.prefix(500)), taskId, key])
        }
    }

    /// Clears a step so it runs again (e.g. user asked to redo a segment).
    public func resetStep(_ taskId: String, _ key: String) throws {
        try db.writer.write { db in
            try db.execute(sql: "DELETE FROM agent_task_step WHERE task_id = ? AND key = ?", arguments: [taskId, key])
        }
    }
}
