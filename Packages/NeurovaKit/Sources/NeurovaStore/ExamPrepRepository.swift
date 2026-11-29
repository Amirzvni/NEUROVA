import Foundation
import GRDB
import NeurovaDomain
import NeurovaLearning

public enum ExamPrepError: Error, Equatable { case notFound }

public enum RevisionStatus: String, Codable, Sendable { case generating, ready, failed }

public struct RevisionVersion: Sendable, Equatable, Identifiable {
    public var id: String
    public var taskId: String?
    public var status: RevisionStatus
    public var doc: RevisionDoc?
    public var report: RevisionReport?
    public var createdAt: Date
}

public struct ExamPrep: Sendable, Equatable, Identifiable {
    public var id: String
    public var subjectId: String
    public var subjectName: String
    public var exam: CalendarItem?
    public var title: String
    public var lessonIds: [String]
    public var createdAt: Date
    /// Newest document version (whatever its status) and the newest ready one.
    public var latest: RevisionVersion?
    public var ready: RevisionVersion?
}

/// Everything the priority view needs, read in one go from real activity.
public struct PracticeData: Sendable, Equatable {
    public var events: [BlockEvent]
    public var cardsPerBlock: [String: Int]
}

/// Exam preparation: a scope (lessons), revision documents (immutable versions) and practice exams.
public struct ExamPrepRepository: Sendable {
    let db: AppDatabase
    public init(_ db: AppDatabase) { self.db = db }

    /// Creates a preparation for these lessons and queues its revision document. Returns the prep id.
    @discardableResult
    public func create(subjectId: String, examId: String?, title: String, lessonIds: [String], now: Date = .now) throws -> String {
        guard !lessonIds.isEmpty else { throw LearningError.noLessons }
        return try db.writer.write { db in
            let id = UUID().uuidString
            try db.execute(sql: """
                INSERT INTO exam_prep(id, subject_id, calendar_item_id, title, lesson_ids_json, created_at) VALUES (?, ?, ?, ?, ?, ?)
                """, arguments: [id, subjectId, examId, title, try Self.json(lessonIds), now])
            try Self.queueRevision(db, prepId: id, subjectId: subjectId, lessonIds: lessonIds, title: title, now: now)
            return id
        }
    }

    /// A new revision document version (e.g. after the lessons changed). Older versions are kept.
    public func regenerate(prepId: String, now: Date = .now) throws {
        try db.writer.write { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM exam_prep WHERE id = ?", arguments: [prepId]) else { throw ExamPrepError.notFound }
            let lessons = (try? JSONDecoder().decode([String].self, from: Data((row["lesson_ids_json"] as String).utf8))) ?? []
            try Self.queueRevision(db, prepId: prepId, subjectId: row["subject_id"], lessonIds: lessons, title: row["title"], now: now)
        }
    }

    static func queueRevision(_ db: Database, prepId: String, subjectId: String, lessonIds: [String], title: String, now: Date) throws {
        let docId = UUID().uuidString
        let payload = try json(StudyPayload(subjectId: subjectId, lessonIds: lessonIds, prepId: prepId, docId: docId))
        let taskId = try TaskRepository.insert(db, kind: "revision", title: title, payloadJSON: payload,
                                               idempotencyKey: "revision:\(docId)", priority: 1, now: now)
        try db.execute(sql: "INSERT INTO exam_prep_doc(id, prep_id, task_id, status, created_at) VALUES (?, ?, ?, 'generating', ?)",
                       arguments: [docId, prepId, taskId, now])
    }

    public static func saveDoc(_ db: Database, docId: String, _ doc: RevisionDoc, report: RevisionReport) throws {
        try db.execute(sql: "UPDATE exam_prep_doc SET status = 'ready', doc_json = ?, report_json = ? WHERE id = ?",
                       arguments: [try json(doc), try json(report), docId])
    }

    public static func failDoc(_ db: Database, docId: String) throws {
        try db.execute(sql: "UPDATE exam_prep_doc SET status = 'failed' WHERE id = ? AND status = 'generating'", arguments: [docId])
    }

    /// Retry a failed document: it becomes "generating" again and its task runnable.
    public func retry(docId: String, now: Date = .now) throws {
        try db.writer.write { db in
            guard let taskId = try String.fetchOne(db, sql: "SELECT task_id FROM exam_prep_doc WHERE id = ?", arguments: [docId]) else { return }
            try db.execute(sql: "UPDATE exam_prep_doc SET status = 'generating' WHERE id = ?", arguments: [docId])
            try db.execute(sql: "UPDATE agent_task_step SET status = 'pending', attempts = 0 WHERE task_id = ? AND status = 'failed'", arguments: [taskId])
            try TaskRepository.update(db, taskId, status: .pending, now: now)
        }
    }

    public func preps(subjectId: String) throws -> [ExamPrep] {
        try db.writer.read { db in
            try String.fetchAll(db, sql: "SELECT id FROM exam_prep WHERE subject_id = ? AND deleted_at IS NULL ORDER BY created_at DESC",
                                arguments: [subjectId]).compactMap { try Self.fetch(db, $0) }
        }
    }

    public func observePreps(subjectId: String) -> AsyncValueObservation<[ExamPrep]> {
        ValueObservation.tracking { db in
            try String.fetchAll(db, sql: "SELECT id FROM exam_prep WHERE subject_id = ? AND deleted_at IS NULL ORDER BY created_at DESC",
                                arguments: [subjectId]).compactMap { try Self.fetch(db, $0) }
        }.values(in: db.writer)
    }

    public func prep(_ id: String) throws -> ExamPrep? { try db.writer.read { try Self.fetch($0, id) } }

    public func observePrep(_ id: String) -> AsyncValueObservation<ExamPrep?> {
        ValueObservation.tracking { try Self.fetch($0, id) }.values(in: db.writer)
    }

    public func versions(prepId: String) throws -> [RevisionVersion] {
        try db.writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM exam_prep_doc WHERE prep_id = ? ORDER BY created_at DESC, rowid DESC",
                             arguments: [prepId]).map(Self.version)
        }
    }

    /// Hidden after the student confirms; its practice exams' answers still count in progress.
    public func delete(_ id: String, now: Date = .now) throws {
        try db.writer.write { try $0.execute(sql: "UPDATE exam_prep SET deleted_at = ? WHERE id = ?", arguments: [now, id]) }
    }

    public func practiceExams(prepId: String) throws -> [Quiz] {
        try db.writer.read { db in
            try Row.fetchAll(db, sql: LearningRepository.quizSelect + " WHERE q.exam_prep_id = ? AND q.deleted_at IS NULL ORDER BY q.created_at DESC",
                             arguments: [prepId]).map(LearningRepository.quiz)
        }
    }

    public func observePracticeExams(prepId: String) -> AsyncValueObservation<[Quiz]> {
        ValueObservation.tracking { db in
            try Row.fetchAll(db, sql: LearningRepository.quizSelect + " WHERE q.exam_prep_id = ? AND q.deleted_at IS NULL ORDER BY q.created_at DESC",
                             arguments: [prepId]).map(LearningRepository.quiz)
        }.values(in: db.writer)
    }

    /// Card ratings and quiz answers on these lines (any quiz or practice exam), and how many live cards cover each line.
    public func practiceData(subjectId: String, blockIds: Set<String>) throws -> PracticeData {
        guard !blockIds.isEmpty else { return PracticeData(events: [], cardsPerBlock: [:]) }
        return try db.writer.read { db in
            let marks = databaseQuestionMarks(count: blockIds.count)
            let ids = Array(blockIds)
            let reviews = try Row.fetchAll(db, sql: """
                SELECT c.block_id, r.reviewed_at, r.rating FROM review_log r JOIN card c ON c.id = r.card_id
                WHERE c.subject_id = ? AND c.block_id IN (\(marks))
                """, arguments: StatementArguments([subjectId] + ids)).map { row -> BlockEvent in
                let rating: Int = row["rating"]
                return BlockEvent(blockId: row["block_id"], at: row["reviewed_at"], score: rating == 1 ? 0 : rating == 2 ? 0.5 : 1)
            }
            let answers = try Row.fetchAll(db, sql: """
                SELECT x.block_id, a.answered_at, a.score FROM quiz_answer a JOIN quiz_question x ON x.id = a.question_id
                JOIN quiz q ON q.id = x.quiz_id WHERE q.subject_id = ? AND x.block_id IN (\(marks))
                """, arguments: StatementArguments([subjectId] + ids)).map {
                BlockEvent(blockId: $0["block_id"], at: $0["answered_at"], score: $0["score"])
            }
            var cards: [String: Int] = [:]
            for row in try Row.fetchAll(db, sql: """
                SELECT block_id, COUNT(*) AS n FROM card WHERE subject_id = ? AND deleted_at IS NULL AND block_id IN (\(marks)) GROUP BY block_id
                """, arguments: StatementArguments([subjectId] + ids)) {
                cards[row["block_id"]] = row["n"]
            }
            return PracticeData(events: reviews + answers, cardsPerBlock: cards)
        }
    }

    // MARK: Mapping

    static func fetch(_ db: Database, _ id: String) throws -> ExamPrep? {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT p.*, s.name AS subject_name FROM exam_prep p JOIN subject s ON s.id = p.subject_id WHERE p.id = ?
            """, arguments: [id]) else { return nil }
        let exam = try (row["calendar_item_id"] as String?).flatMap { try CalendarItem.fetchOne(db, key: $0) }
        let versions = try Row.fetchAll(db, sql: "SELECT * FROM exam_prep_doc WHERE prep_id = ? ORDER BY created_at DESC, rowid DESC",
                                        arguments: [id]).map(version)
        return ExamPrep(id: row["id"], subjectId: row["subject_id"], subjectName: row["subject_name"], exam: exam, title: row["title"],
                        lessonIds: (try? JSONDecoder().decode([String].self, from: Data((row["lesson_ids_json"] as String).utf8))) ?? [],
                        createdAt: row["created_at"], latest: versions.first, ready: versions.first { $0.status == .ready })
    }

    static func version(_ row: Row) -> RevisionVersion {
        RevisionVersion(id: row["id"], taskId: row["task_id"], status: RevisionStatus(rawValue: row["status"]) ?? .failed,
                        doc: (row["doc_json"] as String?).flatMap { try? JSONDecoder.neurova.decode(RevisionDoc.self, from: Data($0.utf8)) },
                        report: (row["report_json"] as String?).flatMap { try? JSONDecoder.neurova.decode(RevisionReport.self, from: Data($0.utf8)) },
                        createdAt: row["created_at"])
    }

    static func json<T: Encodable>(_ v: T) throws -> String { String(decoding: try JSONEncoder.neurova.encode(v), as: UTF8.self) }
}
