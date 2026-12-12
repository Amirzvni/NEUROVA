import Foundation
import GRDB
import NeurovaDomain
import NeurovaLearning

public enum LearningError: Error, Equatable {
    case cardNotFound
    case cardNotReviewable
    case emptyCard
    case quizNotFound
    case alreadyAnswered
    case attemptFinished
    case noLessons
}

/// A card proposed by generation, before validation against the lesson.
public struct NewCard: Sendable, Equatable {
    public var source: StudySource
    public var front: String
    public var back: String
    public var topic: String?
    public init(source: StudySource, front: String, back: String, topic: String?) {
        self.source = source; self.front = front; self.back = back; self.topic = topic
    }
}

public struct NewQuestion: Sendable, Equatable {
    public var kind: QuestionKind
    public var prompt: String
    public var options: [String]
    public var answerIndex: Int?
    public var answerBool: Bool?
    public var answerText: String?
    public var explanation: String
    public var source: StudySource
    public var topic: String?
    public var skill: QuestionSkill? = nil
    public init(kind: QuestionKind, prompt: String, options: [String] = [], answerIndex: Int? = nil, answerBool: Bool? = nil,
                answerText: String? = nil, explanation: String, source: StudySource, topic: String?) {
        self.kind = kind; self.prompt = prompt; self.options = options; self.answerIndex = answerIndex; self.answerBool = answerBool
        self.answerText = answerText; self.explanation = explanation; self.source = source; self.topic = topic
    }
}

public struct GenerationStatus: Sendable, Equatable, Identifiable {
    public var id: String { taskId }
    public var taskId: String
    public var kind: String
    public var subjectId: String
    public var report: GenerationReport
    public var createdAt: Date
    public var finishedAt: Date?
    public var taskStatus: AgentTaskStatus
    public var lastError: String?
}

/// Cards, reviews, quizzes and progress. The review log, quiz answers and activity events are append-only facts;
/// a card's memory state is a cache that can be rebuilt from its review log.
public struct LearningRepository: Sendable {
    let db: AppDatabase
    public init(_ db: AppDatabase) { self.db = db }

    // MARK: Requests (queued as CORTANA tasks)

    /// Queues card generation for some lessons of a subject. Returns the task id.
    @discardableResult
    public func requestCards(subjectId: String, lessonIds: [String], now: Date = .now) throws -> String {
        guard !lessonIds.isEmpty else { throw LearningError.noLessons }
        return try db.writer.write { db in
            let payload = try Self.json(StudyPayload(subjectId: subjectId, lessonIds: lessonIds))
            let taskId = try TaskRepository.insert(db, kind: "cards", title: try Self.subjectName(db, subjectId),
                                                   payloadJSON: payload, idempotencyKey: "cards:\(UUID().uuidString)", priority: 1, now: now)
            try db.execute(sql: "INSERT INTO study_generation(task_id, kind, subject_id, created_at) VALUES (?, 'cards', ?, ?)",
                           arguments: [taskId, subjectId, now])
            return taskId
        }
    }

    /// Creates a quiz (status "generating") and queues its generation. Returns the quiz id.
    @discardableResult
    public func requestQuiz(subjectId: String, lessonIds: [String], title: String, questionCount: Int = 8,
                            kind: QuizKind = .quiz, examPrepId: String? = nil, focus: [String] = [], now: Date = .now) throws -> String {
        guard !lessonIds.isEmpty else { throw LearningError.noLessons }
        let maxCount = kind == .practiceExam ? 30 : 20
        return try db.writer.write { db in
            let quizId = UUID().uuidString
            let payload = try Self.json(StudyPayload(subjectId: subjectId, lessonIds: lessonIds, quizId: quizId,
                                                     count: min(max(questionCount, 3), maxCount),
                                                     practice: kind == .practiceExam ? true : nil, focus: focus.isEmpty ? nil : focus))
            let taskId = try TaskRepository.insert(db, kind: "quiz", title: title, payloadJSON: payload,
                                                   idempotencyKey: "quiz:\(quizId)", priority: 1, now: now)
            try db.execute(sql: """
                INSERT INTO quiz(id, subject_id, title, lesson_ids_json, status, task_id, created_at, kind, exam_prep_id)
                VALUES (?, ?, ?, ?, 'generating', ?, ?, ?, ?)
                """, arguments: [quizId, subjectId, title, try Self.json(lessonIds), taskId, now, kind.rawValue, examPrepId])
            try db.execute(sql: "INSERT INTO study_generation(task_id, kind, subject_id, created_at) VALUES (?, 'quiz', ?, ?)",
                           arguments: [taskId, subjectId, now])
            return quizId
        }
    }

    public func observeGenerations(subjectId: String) -> AsyncValueObservation<[GenerationStatus]> {
        ValueObservation.tracking { db in
            try Row.fetchAll(db, sql: """
                SELECT g.*, t.status AS task_status, t.last_error FROM study_generation g JOIN agent_task t ON t.id = g.task_id
                WHERE g.subject_id = ? ORDER BY g.created_at DESC LIMIT 10
                """, arguments: [subjectId]).map(Self.generation)
        }.values(in: db.writer)
    }

    public func generation(_ taskId: String) throws -> GenerationStatus? {
        try db.writer.read { db in
            try Row.fetchOne(db, sql: """
                SELECT g.*, t.status AS task_status, t.last_error FROM study_generation g JOIN agent_task t ON t.id = g.task_id WHERE g.task_id = ?
                """, arguments: [taskId]).map(Self.generation)
        }
    }

    static func generation(_ row: Row) -> GenerationStatus {
        GenerationStatus(taskId: row["task_id"], kind: row["kind"], subjectId: row["subject_id"],
                         report: (try? JSONDecoder.neurova.decode(GenerationReport.self, from: Data((row["report_json"] as String).utf8))) ?? GenerationReport(),
                         createdAt: row["created_at"], finishedAt: row["finished_at"],
                         taskStatus: AgentTaskStatus(rawValue: row["task_status"]) ?? .pending, lastError: row["last_error"])
    }

    /// Adds one step's counts to a generation report (inside the step's transaction).
    public static func addToReport(_ db: Database, taskId: String, _ add: GenerationReport, finished: Bool, now: Date) throws {
        let current = try String.fetchOne(db, sql: "SELECT report_json FROM study_generation WHERE task_id = ?", arguments: [taskId])
            .flatMap { try? JSONDecoder.neurova.decode(GenerationReport.self, from: Data($0.utf8)) } ?? GenerationReport()
        var r = current
        r.made += add.made; r.rejectedSource += add.rejectedSource; r.rejectedDuplicate += add.rejectedDuplicate
        r.rejectedUngrounded += add.rejectedUngrounded; r.rejectedInvalid += add.rejectedInvalid
        try db.execute(sql: "UPDATE study_generation SET report_json = ?, finished_at = CASE WHEN ? THEN ? ELSE finished_at END WHERE task_id = ?",
                       arguments: [try json(r), finished, now, taskId])
    }

    // MARK: Cards

    /// Inserts validated cards. Cards whose front duplicates an existing card of the subject are skipped.
    /// Returns how many were inserted and how many were duplicates.
    public static func insertCards(_ db: Database, subjectId: String, _ cards: [NewCard], origin: CardOrigin, taskId: String?,
                                   now: Date) throws -> (inserted: Int, duplicates: Int) {
        var inserted = 0, duplicates = 0
        for c in cards {
            let front = PersianText.normalize(c.front.trimmingCharacters(in: .whitespacesAndNewlines))
            let back = PersianText.normalize(c.back.trimmingCharacters(in: .whitespacesAndNewlines))
            guard !front.isEmpty, !back.isEmpty else { continue }
            let key = PersianText.searchKey(front)
            if try Bool.fetchOne(db, sql: "SELECT 1 FROM card WHERE subject_id = ? AND front_key = ? AND deleted_at IS NULL",
                                 arguments: [subjectId, key]) == true {
                duplicates += 1; continue
            }
            let topicId = try c.topic.flatMap { try topicId(db, subjectId: subjectId, name: $0) }
            try db.execute(sql: """
                INSERT INTO card(id, subject_id, lesson_id, block_id, front, back, front_key, topic_id, origin, task_id,
                  created_at, updated_at, state, step, due_at, reps, lapses) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, 0, ?, 0, 0)
                """, arguments: [UUID().uuidString, subjectId, c.source.lessonId, c.source.blockId, front, back, key, topicId,
                                 origin.rawValue, taskId, now, now, now])
            inserted += 1
        }
        return (inserted, duplicates)
    }

    /// The topic id for a name within a subject, created on first use ("Inflation" and "inflation" are one topic).
    static func topicId(_ db: Database, subjectId: String, name raw: String) throws -> String? {
        let name = PersianText.normalize(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !name.isEmpty, name.count <= 80 else { return nil }
        let key = PersianText.searchKey(name)
        if let id = try String.fetchOne(db, sql: "SELECT id FROM topic WHERE subject_id = ? AND key = ?", arguments: [subjectId, key]) {
            return id
        }
        let id = UUID().uuidString
        try db.execute(sql: "INSERT INTO topic(id, subject_id, name, key) VALUES (?, ?, ?, ?)", arguments: [id, subjectId, name, key])
        return id
    }

    /// The student writes a card by hand.
    @discardableResult
    public func addCard(subjectId: String, _ card: NewCard, now: Date = .now) throws -> Bool {
        guard !card.front.trimmingCharacters(in: .whitespaces).isEmpty, !card.back.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw LearningError.emptyCard
        }
        return try db.writer.write { try Self.insertCards($0, subjectId: subjectId, [card], origin: .user, taskId: nil, now: now).inserted == 1 }
    }

    static let cardSelect = """
        SELECT c.*, t.name AS topic_name, l.number AS lesson_number, l.title AS lesson_title FROM card c
        JOIN lesson l ON l.id = c.lesson_id JOIN subject su ON su.id = c.subject_id JOIN term te ON te.id = su.term_id
        JOIN campus ca ON ca.id = te.campus_id LEFT JOIN topic t ON t.id = c.topic_id
        """

    public func cards(subjectId: String) throws -> [StudyCard] {
        try db.writer.read { try Self.fetchCards($0, subjectId: subjectId) }
    }

    public func observeCards(subjectId: String) -> AsyncValueObservation<[StudyCard]> {
        ValueObservation.tracking { try Self.fetchCards($0, subjectId: subjectId) }.values(in: db.writer)
    }

    static func fetchCards(_ db: Database, subjectId: String) throws -> [StudyCard] {
        try Row.fetchAll(db, sql: cardSelect + " WHERE c.subject_id = ? AND c.deleted_at IS NULL ORDER BY l.number, c.created_at",
                         arguments: [subjectId]).map(card)
    }

    public func card(_ id: String) throws -> StudyCard? {
        try db.writer.read { try Row.fetchOne($0, sql: Self.cardSelect + " WHERE c.id = ?", arguments: [id]).map(Self.card) }
    }

    /// Cards to study now: due (re)learning and review cards first, then up to `newLimit` new cards. Read-only.
    public func dueCards(subjectIds: [String]? = nil, now: Date = .now, newLimit: Int = 20, limit: Int = 200) throws -> [StudyCard] {
        try db.writer.read { db in
            let (scope, args) = Self.scope(subjectIds, column: "c.subject_id")
            let live = Self.studyable
            let due = try Row.fetchAll(db, sql: Self.cardSelect + " WHERE\(live) AND c.reps > 0 AND c.due_at <= ?\(scope) ORDER BY c.due_at LIMIT ?",
                                       arguments: StatementArguments([now] + args + [limit])).map(Self.card)
            let fresh = try Row.fetchAll(db, sql: Self.cardSelect + " WHERE\(live) AND c.reps = 0\(scope) ORDER BY l.number, c.created_at LIMIT ?",
                                         arguments: StatementArguments(args + [max(0, newLimit)])).map(Self.card)
            return Array((due + fresh).prefix(limit))
        }
    }

    public func dueCount(subjectIds: [String]? = nil, now: Date = .now, newLimit: Int = 20) throws -> Int {
        try dueCards(subjectIds: subjectIds, now: now, newLimit: newLimit).count
    }

    /// A card can be studied only if neither it nor anything above it (lesson, subject, term, campus) is hidden or in the Trash.
    static let studyable = """
         c.deleted_at IS NULL AND c.suspended_at IS NULL AND l.trashed_at IS NULL AND su.trashed_at IS NULL
         AND te.trashed_at IS NULL AND ca.trashed_at IS NULL
        """

    /// Records a rating. This is the only way a card's schedule changes: the review log row, the new memory state
    /// and the activity event are written in one transaction.
    @discardableResult
    public func rate(cardId: String, rating: Rating, at date: Date = .now, durationMs: Int? = nil, fsrs: FSRS = FSRS()) throws -> StudyCard {
        try db.writer.write { db in
            guard let row = try Row.fetchOne(db, sql: Self.cardSelect + " WHERE c.id = ?", arguments: [cardId]) else { throw LearningError.cardNotFound }
            let card = Self.card(row)
            guard row["deleted_at"] as Date? == nil, !card.suspended else { throw LearningError.cardNotReviewable }
            let before = card.memory
            var after = fsrs.review(before, rating: rating, at: date, fuzz: FSRS.fuzzValue(cardId: cardId, reps: before.reps))
            if before.state == .review && rating == .again { after.lapses = before.lapses + 1 } else { after.lapses = before.lapses }
            try db.execute(sql: """
                UPDATE card SET state = ?, step = ?, stability = ?, difficulty = ?, due_at = ?, last_review_at = ?, reps = ?, lapses = ?
                WHERE id = ?
                """, arguments: [after.state.rawValue, after.step, after.stability, after.difficulty, after.due, after.lastReview,
                                 after.reps, after.lapses, cardId])
            try db.execute(sql: """
                INSERT INTO review_log(id, card_id, rating, reviewed_at, state_before, state_after, stability_after, difficulty_after, due_after, duration_ms)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [UUID().uuidString, cardId, rating.rawValue, date, before.state.rawValue, after.state.rawValue,
                                 after.stability ?? 0, after.difficulty ?? 0, after.due, durationMs])
            try Self.event(db, kind: "card_review", subjectId: card.subjectId, lessonId: card.source.lessonId, ref: cardId, at: date)
            var updated = card
            updated.memory = after
            return updated
        }
    }

    /// The memory state replayed from the review log alone (proves the stored state is reproducible).
    public func replayedMemory(cardId: String, fsrs: FSRS = FSRS()) throws -> MemoryState? {
        try db.writer.read { db in
            guard let created = try Date.fetchOne(db, sql: "SELECT created_at FROM card WHERE id = ?", arguments: [cardId]) else { return nil }
            var m = MemoryState.new(at: created)
            for row in try Row.fetchAll(db, sql: "SELECT rating, reviewed_at FROM review_log WHERE card_id = ? ORDER BY reviewed_at, rowid", arguments: [cardId]) {
                guard let r = Rating(rawValue: row["rating"]) else { continue }
                let lapse = m.state == .review && r == .again
                let before = m
                m = fsrs.review(m, rating: r, at: row["reviewed_at"], fuzz: FSRS.fuzzValue(cardId: cardId, reps: before.reps))
                m.lapses = before.lapses + (lapse ? 1 : 0)
            }
            return m
        }
    }

    public func editCard(_ id: String, front: String, back: String, now: Date = .now) throws {
        let f = PersianText.normalize(front.trimmingCharacters(in: .whitespacesAndNewlines))
        let b = PersianText.normalize(back.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !f.isEmpty, !b.isEmpty else { throw LearningError.emptyCard }
        try db.writer.write { db in
            try db.execute(sql: "UPDATE card SET front = ?, back = ?, front_key = ?, updated_at = ? WHERE id = ?",
                           arguments: [f, b, PersianText.searchKey(f), now, id])
        }
    }

    public func setSuspended(_ id: String, _ suspended: Bool, now: Date = .now) throws {
        try db.writer.write { try $0.execute(sql: "UPDATE card SET suspended_at = ? WHERE id = ?", arguments: [suspended ? now : nil, id]) }
    }

    /// Hides a card (after the student confirms). Its review history is kept, so progress numbers don't change.
    public func deleteCard(_ id: String, now: Date = .now) throws {
        try db.writer.write { try $0.execute(sql: "UPDATE card SET deleted_at = ? WHERE id = ?", arguments: [now, id]) }
    }

    /// Cards whose source block no longer exists in the lesson's current version (the lesson was edited).
    public func cardsWithMissingSource(subjectId: String) throws -> Set<String> {
        try db.writer.read { db in
            let cards = try Row.fetchAll(db, sql: "SELECT id, lesson_id, block_id FROM card WHERE subject_id = ? AND deleted_at IS NULL",
                                         arguments: [subjectId])
            var blocks: [String: Set<String>] = [:]
            var missing = Set<String>()
            for c in cards {
                let lessonId: String = c["lesson_id"]
                if blocks[lessonId] == nil {
                    blocks[lessonId] = Set(try LessonContentRepository.currentVersion(db, lessonId: lessonId)?.lecture.blocks.map(\.id) ?? [])
                }
                if blocks[lessonId]?.contains(c["block_id"]) != true { missing.insert(c["id"]) }
            }
            return missing
        }
    }

    // MARK: Quizzes

    public static func saveQuestions(_ db: Database, quizId: String, subjectId: String, _ questions: [NewQuestion]) throws {
        try db.execute(sql: "DELETE FROM quiz_question WHERE quiz_id = ?", arguments: [quizId])   // step re-run: replace, never duplicate
        for (i, q) in questions.enumerated() {
            let topicId = try q.topic.flatMap { try topicId(db, subjectId: subjectId, name: $0) }
            try db.execute(sql: """
                INSERT INTO quiz_question(id, quiz_id, ordinal, kind, prompt, options_json, answer_index, answer_bool, answer_text,
                  explanation, lesson_id, block_id, topic_id, skill) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [UUID().uuidString, quizId, i, q.kind.rawValue, q.prompt, try json(q.options), q.answerIndex, q.answerBool,
                                 q.answerText, q.explanation, q.source.lessonId, q.source.blockId, topicId, q.skill?.rawValue])
        }
    }

    public static func setQuizStatus(_ db: Database, quizId: String, _ status: QuizStatus) throws {
        try db.execute(sql: "UPDATE quiz SET status = ? WHERE id = ?", arguments: [status.rawValue, quizId])
    }

    static let quizSelect = """
        SELECT q.*, (SELECT COUNT(*) FROM quiz_question x WHERE x.quiz_id = q.id) AS n,
          (SELECT COUNT(*) FROM quiz_attempt a WHERE a.quiz_id = q.id AND a.finished_at IS NOT NULL) AS attempts,
          (SELECT MAX(s) FROM (SELECT a.id, SUM(qa.score) * 1.0 / MAX(1, (SELECT COUNT(*) FROM quiz_question x WHERE x.quiz_id = q.id)) AS s
             FROM quiz_attempt a JOIN quiz_answer qa ON qa.attempt_id = a.id WHERE a.quiz_id = q.id AND a.finished_at IS NOT NULL
             GROUP BY a.id)) AS best
        FROM quiz q
        """

    public func quizzes(subjectId: String) throws -> [Quiz] {
        try db.writer.read { try Self.fetchQuizzes($0, subjectId: subjectId) }
    }

    public func observeQuizzes(subjectId: String) -> AsyncValueObservation<[Quiz]> {
        ValueObservation.tracking { try Self.fetchQuizzes($0, subjectId: subjectId) }.values(in: db.writer)
    }

    static func fetchQuizzes(_ db: Database, subjectId: String) throws -> [Quiz] {
        try Row.fetchAll(db, sql: quizSelect + " WHERE q.subject_id = ? AND q.kind = 'quiz' AND q.deleted_at IS NULL ORDER BY q.created_at DESC",
                         arguments: [subjectId]).map(quiz)
    }

    public func quiz(_ id: String) throws -> Quiz? {
        try db.writer.read { try Row.fetchOne($0, sql: Self.quizSelect + " WHERE q.id = ?", arguments: [id]).map(Self.quiz) }
    }

    public func questions(quizId: String) throws -> [QuizQuestion] {
        try db.writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT x.*, t.name AS topic_name FROM quiz_question x LEFT JOIN topic t ON t.id = x.topic_id WHERE x.quiz_id = ? ORDER BY x.ordinal
                """, arguments: [quizId]).map(Self.question)
        }
    }

    public func deleteQuiz(_ id: String, now: Date = .now) throws {
        try db.writer.write { try $0.execute(sql: "UPDATE quiz SET deleted_at = ? WHERE id = ?", arguments: [now, id]) }
    }

    public func startAttempt(quizId: String, now: Date = .now) throws -> String {
        try db.writer.write { db in
            guard try Bool.fetchOne(db, sql: "SELECT 1 FROM quiz WHERE id = ? AND status = 'ready'", arguments: [quizId]) == true else {
                throw LearningError.quizNotFound
            }
            let id = UUID().uuidString
            try db.execute(sql: "INSERT INTO quiz_attempt(id, quiz_id, started_at) VALUES (?, ?, ?)", arguments: [id, quizId, now])
            return id
        }
    }

    /// Saves an answer (once per question per attempt) together with its activity event.
    @discardableResult
    public func answer(attemptId: String, questionId: String, response: String, score: Double, feedback: String?,
                       evaluatedBy: AnswerEvaluator, at date: Date = .now) throws -> QuizAnswer {
        try db.writer.write { db in
            guard let attempt = try Row.fetchOne(db, sql: """
                SELECT a.finished_at, q.subject_id, x.lesson_id FROM quiz_attempt a JOIN quiz q ON q.id = a.quiz_id
                JOIN quiz_question x ON x.quiz_id = q.id AND x.id = ? WHERE a.id = ?
                """, arguments: [questionId, attemptId]) else { throw LearningError.quizNotFound }
            guard attempt["finished_at"] as Date? == nil else { throw LearningError.attemptFinished }
            if try Bool.fetchOne(db, sql: "SELECT 1 FROM quiz_answer WHERE attempt_id = ? AND question_id = ?",
                                 arguments: [attemptId, questionId]) == true { throw LearningError.alreadyAnswered }
            let a = QuizAnswer(id: UUID().uuidString, attemptId: attemptId, questionId: questionId, response: String(response.prefix(2000)),
                               score: min(max(score, 0), 1), feedback: feedback.map { String($0.prefix(1000)) }, evaluatedBy: evaluatedBy, answeredAt: date)
            try db.execute(sql: """
                INSERT INTO quiz_answer(id, attempt_id, question_id, response, score, feedback, evaluated_by, answered_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [a.id, attemptId, questionId, a.response, a.score, a.feedback, evaluatedBy.rawValue, date])
            try Self.event(db, kind: "quiz_answer", subjectId: attempt["subject_id"], lessonId: attempt["lesson_id"], ref: a.id, at: date)
            return a
        }
    }

    public func finishAttempt(_ attemptId: String, now: Date = .now) throws {
        try db.writer.write { try $0.execute(sql: "UPDATE quiz_attempt SET finished_at = ? WHERE id = ? AND finished_at IS NULL", arguments: [now, attemptId]) }
    }

    public func answers(attemptId: String) throws -> [QuizAnswer] {
        try db.writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM quiz_answer WHERE attempt_id = ? ORDER BY answered_at", arguments: [attemptId]).map { r in
                QuizAnswer(id: r["id"], attemptId: r["attempt_id"], questionId: r["question_id"], response: r["response"], score: r["score"],
                           feedback: r["feedback"], evaluatedBy: AnswerEvaluator(rawValue: r["evaluated_by"]) ?? .auto, answeredAt: r["answered_at"])
            }
        }
    }

    // MARK: Activity & progress

    /// The student read a lesson to the end. Repeated reads within 6 hours count once.
    public func recordLessonRead(lessonId: String, at date: Date = .now) throws {
        try db.writer.write { db in
            guard let subjectId = try String.fetchOne(db, sql: "SELECT subject_id FROM lesson WHERE id = ?", arguments: [lessonId]) else { return }
            let recent = try Bool.fetchOne(db, sql: "SELECT 1 FROM activity_event WHERE kind = 'lesson_read' AND lesson_id = ? AND at > ?",
                                           arguments: [lessonId, date.addingTimeInterval(-6 * 3600)]) == true
            if !recent { try Self.event(db, kind: "lesson_read", subjectId: subjectId, lessonId: lessonId, ref: nil, at: date) }
        }
    }

    // MARK: In-lesson game (levels, checkpoints, completion)

    public enum LessonGameEvent: Sendable, Equatable {
        case level(sectionId: String)
        case checkpoint(id: String, correct: Bool)
        case finished
    }

    /// What the student already achieved inside a lesson's reader.
    public struct LessonGameRecord: Sendable, Equatable {
        public var answered: [String: Bool] = [:]
        public var levels: Set<String> = []
        public var finished = false
        public init() {}
    }

    /// Records a lesson game event once: the first answer to a checkpoint counts, a level or the finish only once.
    public func recordGame(_ event: LessonGameEvent, lessonId: String, at date: Date = .now) throws {
        let (kind, ref): (String, String?) = switch event {
        case .level(let id): ("lesson_level", String(id.prefix(64)))
        case .checkpoint(let id, let correct): (correct ? "checkpoint_right" : "checkpoint_wrong", String(id.prefix(64)))
        case .finished: ("lesson_finished", nil)
        }
        try db.writer.write { db in
            guard let subjectId = try String.fetchOne(db, sql: "SELECT subject_id FROM lesson WHERE id = ?", arguments: [lessonId]) else { return }
            let kinds = kind.hasPrefix("checkpoint_") ? ["checkpoint_right", "checkpoint_wrong"] : [kind]
            let exists = try Bool.fetchOne(db, sql: """
                SELECT 1 FROM activity_event WHERE lesson_id = ? AND kind IN (\(kinds.map { _ in "?" }.joined(separator: ",")))
                  AND ref_id IS ?
                """, arguments: StatementArguments([lessonId] + kinds + [ref])) == true
            if !exists { try Self.event(db, kind: kind, subjectId: subjectId, lessonId: lessonId, ref: ref, at: date) }
        }
    }

    public func gameRecord(lessonId: String) throws -> LessonGameRecord {
        try db.writer.read { db in
            var r = LessonGameRecord()
            for row in try Row.fetchAll(db, sql: """
                SELECT kind, ref_id FROM activity_event WHERE lesson_id = ?
                  AND kind IN ('lesson_level', 'checkpoint_right', 'checkpoint_wrong', 'lesson_finished')
                """, arguments: [lessonId]) {
                let kind: String = row["kind"], ref: String? = row["ref_id"]
                switch kind {
                case "lesson_level": if let ref { r.levels.insert(ref) }
                case "lesson_finished": r.finished = true
                default: if let ref { r.answered[ref] = kind == "checkpoint_right" }
                }
            }
            return r
        }
    }

    static func event(_ db: Database, kind: String, subjectId: String, lessonId: String?, ref: String?, at: Date) throws {
        try db.execute(sql: "INSERT INTO activity_event(id, kind, subject_id, lesson_id, ref_id, at) VALUES (?, ?, ?, ?, ?, ?)",
                       arguments: [UUID().uuidString, kind, subjectId, lessonId, ref, at])
    }

    /// Progress for a set of subjects (one subject, or all subjects of a campus), computed from stored facts only.
    public func progress(subjectIds: [String], now: Date = .now, calendar: Calendar = .current) throws -> ProgressStats {
        guard !subjectIds.isEmpty else { return ProgressStats() }
        return try db.writer.read { db in
            var p = ProgressStats()
            let marks = databaseQuestionMarks(count: subjectIds.count)
            let ids = StatementArguments(subjectIds)
            p.lessons = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM lesson WHERE trashed_at IS NULL AND subject_id IN (\(marks))", arguments: ids) ?? 0
            p.lessonsRead = try Int.fetchOne(db, sql: """
                SELECT COUNT(DISTINCT e.lesson_id) FROM activity_event e JOIN lesson l ON l.id = e.lesson_id
                WHERE e.kind = 'lesson_read' AND l.trashed_at IS NULL AND e.subject_id IN (\(marks))
                """, arguments: ids) ?? 0
            let liveCards = "FROM card c JOIN lesson l ON l.id = c.lesson_id WHERE c.deleted_at IS NULL AND l.trashed_at IS NULL AND c.subject_id IN (\(marks))"
            p.cards = try Int.fetchOne(db, sql: "SELECT COUNT(*) \(liveCards)", arguments: ids) ?? 0
            p.cardsNew = try Int.fetchOne(db, sql: "SELECT COUNT(*) \(liveCards) AND c.reps = 0", arguments: ids) ?? 0
            p.cardsDue = try Int.fetchOne(db, sql: "SELECT COUNT(*) \(liveCards) AND c.suspended_at IS NULL AND c.reps > 0 AND c.due_at <= ?",
                                          arguments: ids + [now]) ?? 0
            p.cardsMature = try Int.fetchOne(db, sql: "SELECT COUNT(*) \(liveCards) AND c.state = 2 AND c.stability >= 21", arguments: ids) ?? 0

            // Reviews and answers count even if the card or quiz was later deleted: they happened.
            let d7 = now.addingTimeInterval(-7 * 86_400), d30 = now.addingTimeInterval(-30 * 86_400)
            let reviews = "FROM review_log r JOIN card c ON c.id = r.card_id WHERE c.subject_id IN (\(marks))"
            p.reviews7d = try Int.fetchOne(db, sql: "SELECT COUNT(*) \(reviews) AND r.reviewed_at > ? AND r.reviewed_at <= ?", arguments: ids + [d7, now]) ?? 0
            p.reviews30d = try Int.fetchOne(db, sql: "SELECT COUNT(*) \(reviews) AND r.reviewed_at > ? AND r.reviewed_at <= ?", arguments: ids + [d30, now]) ?? 0
            if let row = try Row.fetchOne(db, sql: """
                SELECT COUNT(*) AS n, SUM(CASE WHEN r.rating > 1 THEN 1 ELSE 0 END) AS ok \(reviews)
                AND r.state_before = 2 AND r.reviewed_at > ? AND r.reviewed_at <= ?
                """, arguments: ids + [d30, now]), let n = row["n"] as Int?, n > 0 {
                p.retention30d = Double(row["ok"] as Int? ?? 0) / Double(n)
            }
            let answers = """
                FROM quiz_answer a JOIN quiz_attempt t ON t.id = a.attempt_id JOIN quiz q ON q.id = t.quiz_id
                WHERE q.subject_id IN (\(marks)) AND a.answered_at > ? AND a.answered_at <= ?
                """
            if let row = try Row.fetchOne(db, sql: "SELECT COUNT(*) AS n, SUM(a.score) AS s \(answers)", arguments: ids + [d30, now]),
               let n = row["n"] as Int?, n > 0 {
                p.quizAnswers30d = n
                p.quizAccuracy30d = (row["s"] as Double? ?? 0) / Double(n)
            }

            // Days with any activity (local calendar) → streak and the 30-day strip.
            let times = try Date.fetchAll(db, sql: "SELECT at FROM activity_event WHERE subject_id IN (\(marks)) AND at <= ?", arguments: ids + [now])
            var perDay: [Date: Int] = [:]
            for t in times { perDay[calendar.startOfDay(for: t), default: 0] += 1 }
            p.streakDays = ProgressStats.streak(activeDays: Set(perDay.keys), today: now, calendar: calendar)
            let today = calendar.startOfDay(for: now)
            p.daily = (0..<30).reversed().map { back in
                calendar.date(byAdding: .day, value: -back, to: today).map { perDay[$0] ?? 0 } ?? 0
            }
            p.weakTopics = WeakTopics.compute(try Self.topicEvents(db, marks: marks, ids: ids), now: now)
            return p
        }
    }

    /// Card ratings (Again 0, Hard 0.5, Good/Easy 1) and quiz scores per topic.
    static func topicEvents(_ db: Database, marks: String, ids: StatementArguments) throws -> [TopicEvent] {
        let cardEvents = try Row.fetchAll(db, sql: """
            SELECT t.name, r.reviewed_at AS at, r.rating FROM review_log r JOIN card c ON c.id = r.card_id JOIN topic t ON t.id = c.topic_id
            WHERE c.subject_id IN (\(marks))
            """, arguments: ids).map { row -> TopicEvent in
            let rating: Int = row["rating"]
            return TopicEvent(topic: row["name"], at: row["at"], score: rating == 1 ? 0 : rating == 2 ? 0.5 : 1)
        }
        let quizEvents = try Row.fetchAll(db, sql: """
            SELECT t.name, a.answered_at AS at, a.score FROM quiz_answer a JOIN quiz_question x ON x.id = a.question_id
            JOIN topic t ON t.id = x.topic_id WHERE t.subject_id IN (\(marks))
            """, arguments: ids).map { TopicEvent(topic: $0["name"], at: $0["at"], score: $0["score"]) }
        return cardEvents + quizEvents
    }

    // MARK: Mapping

    static func scope(_ subjectIds: [String]?, column: String) -> (String, [DatabaseValueConvertible?]) {
        guard let ids = subjectIds else { return ("", []) }
        if ids.isEmpty { return (" AND 0", []) }
        return (" AND \(column) IN (\(databaseQuestionMarks(count: ids.count)))", ids)
    }

    static func card(_ row: Row) -> StudyCard {
        let memory = MemoryState(state: CardState(rawValue: row["state"]) ?? .learning, step: row["step"], stability: row["stability"],
                                 difficulty: row["difficulty"], due: row["due_at"], lastReview: row["last_review_at"],
                                 reps: row["reps"], lapses: row["lapses"])
        return StudyCard(id: row["id"], subjectId: row["subject_id"], source: StudySource(lessonId: row["lesson_id"], blockId: row["block_id"]),
                         front: row["front"], back: row["back"], topic: row["topic_name"], origin: CardOrigin(rawValue: row["origin"]) ?? .user,
                         createdAt: row["created_at"], updatedAt: row["updated_at"], suspended: (row["suspended_at"] as Date?) != nil,
                         memory: memory, lessonNumber: row["lesson_number"] ?? 0, lessonTitle: row["lesson_title"] ?? "")
    }

    static func quiz(_ row: Row) -> Quiz {
        let lessons = (try? JSONDecoder().decode([String].self, from: Data((row["lesson_ids_json"] as String).utf8))) ?? []
        return Quiz(id: row["id"], subjectId: row["subject_id"], title: row["title"], lessonIds: lessons, createdAt: row["created_at"],
                    status: QuizStatus(rawValue: row["status"]) ?? .failed, questionCount: row["n"], attempts: row["attempts"], bestScore: row["best"],
                    kind: QuizKind(rawValue: row["kind"] ?? "quiz") ?? .quiz, examPrepId: row["exam_prep_id"])
    }

    static func question(_ row: Row) -> QuizQuestion {
        QuizQuestion(id: row["id"], quizId: row["quiz_id"], ordinal: row["ordinal"], kind: QuestionKind(rawValue: row["kind"]) ?? .shortAnswer,
                     prompt: row["prompt"], options: (try? JSONDecoder().decode([String].self, from: Data((row["options_json"] as String).utf8))) ?? [],
                     answerIndex: row["answer_index"], answerBool: row["answer_bool"], answerText: row["answer_text"],
                     explanation: row["explanation"], source: StudySource(lessonId: row["lesson_id"], blockId: row["block_id"]),
                     topic: row["topic_name"], skill: (row["skill"] as String?).flatMap(QuestionSkill.init(rawValue:)))
    }

    static func subjectName(_ db: Database, _ id: String) throws -> String {
        try String.fetchOne(db, sql: "SELECT name FROM subject WHERE id = ?", arguments: [id]) ?? "?"
    }

    static func json<T: Encodable>(_ v: T) throws -> String { String(decoding: try JSONEncoder.neurova.encode(v), as: UTF8.self) }
}

extension NewQuestion {
    /// Options in random order with the answer index remapped (models tend to put the right answer first).
    public func shuffled<G: RandomNumberGenerator>(using rng: inout G) -> NewQuestion {
        guard kind == .multipleChoice, let answer = answerIndex, options.indices.contains(answer) else { return self }
        var q = self
        let order = Array(options.indices).shuffled(using: &rng)
        q.options = order.map { options[$0] }
        q.answerIndex = order.firstIndex(of: answer)
        return q
    }
}

/// Payload of "cards" and "quiz" tasks.
public struct StudyPayload: Codable, Sendable, Equatable {
    public var subjectId: String
    public var lessonIds: [String]
    public var quizId: String?
    public var count: Int?
    /// Practice exam: priority topics to weigh more (from the student's real results).
    public var practice: Bool?
    public var focus: [String]?
    /// Revision document generation.
    public var prepId: String?
    public var docId: String?
    public init(subjectId: String, lessonIds: [String], quizId: String? = nil, count: Int? = nil, practice: Bool? = nil,
                focus: [String]? = nil, prepId: String? = nil, docId: String? = nil) {
        self.subjectId = subjectId; self.lessonIds = lessonIds; self.quizId = quizId; self.count = count
        self.practice = practice; self.focus = focus; self.prepId = prepId; self.docId = docId
    }
}
