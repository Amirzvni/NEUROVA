import Foundation
import GRDB
import NeurovaDomain
import NeurovaLearning
import Testing
@testable import NeurovaStore

/// A library with one subject, two lessons with content, and helpers to add cards.
struct StudyEnv {
    let db: AppDatabase
    let paths: AppPaths
    let subject: Subject
    let lessons: [Lesson]
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15

    init() throws {
        paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("learn-\(UUID().uuidString)"))
        (db, _) = try AppDatabase.open(paths: paths)
        let lib = LibraryRepository(db)
        let c = try lib.save(Campus(name: "Uni"))
        let t = try lib.save(Term(campusId: c.id, name: "Fall"))
        subject = try lib.save(Subject(termId: t.id, name: "Macro"))
        var made: [Lesson] = []
        for n in 1...2 {
            let l = try lib.save(Lesson(subjectId: subject.id, number: n, title: "L\(n)"))
            let blocks = (0..<3).map { LectureBlock(id: "b\(n)-\($0)", type: .paragraph, lang: .en, text: "Fact \($0) of lesson \(n)",
                                                    sources: [SourceRef(importId: "i", segmentId: "g", blockId: "s\($0)")]) }
            try db.writer.write { d in
                try LessonContentRepository.addVersion(d, lessonId: l.id, lecture: LectureLayer(sections: [LessonSection(id: "s", title: nil, blocks: blocks)]),
                                                       enrichment: EnrichmentLayer(), by: .import)
            }
            made.append(l)
        }
        lessons = made
    }

    var repo: LearningRepository { LearningRepository(db) }

    @discardableResult
    func addCards(_ fronts: [String], lesson: Int = 0, topic: String? = "GDP", at: Date? = nil) throws -> [String] {
        try db.writer.write { d in
            _ = try LearningRepository.insertCards(d, subjectId: subject.id, fronts.enumerated().map { i, f in
                NewCard(source: StudySource(lessonId: lessons[lesson].id, blockId: "b\(lesson + 1)-\(i % 3)"), front: f, back: "answer", topic: topic)
            }, origin: .cortana, taskId: nil, now: at ?? t0)
        }
        return try repo.cards(subjectId: subject.id).filter { fronts.contains($0.front) }.map(\.id)
    }

    /// Everything that could change when a card is merely looked at.
    func fingerprint() throws -> String {
        try db.writer.read { d in
            let cards = try Row.fetchAll(d, sql: "SELECT * FROM card ORDER BY id").map { $0.description }.joined()
            let logs = try Int.fetchOne(d, sql: "SELECT COUNT(*) FROM review_log") ?? -1
            let events = try Int.fetchOne(d, sql: "SELECT COUNT(*) FROM activity_event") ?? -1
            return "\(cards)|\(logs)|\(events)"
        }
    }
}

@Suite struct MigrationV6Tests {
    @Test func v5LibraryGainsLearningTablesWithDataIntact() throws {
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("mig6-\(UUID().uuidString)"))
        try paths.ensureDirectories()
        do {
            let pool = try DatabasePool(path: paths.database.path)
            try AppDatabase.migrator.migrate(pool, upTo: "v5_agent_chat")
            try pool.write { db in
                try Campus(id: "c", name: "C").insert(db); try Term(id: "t", campusId: "c", name: "T").insert(db)
                try Subject(id: "s", termId: "t", name: "S").insert(db)
                try db.execute(sql: "INSERT INTO agent_memory(id, kind, content, source, created_at, updated_at) VALUES ('m','goal','Pass','user',?,?)",
                               arguments: [Date(), Date()])
            }
            try pool.close()
        }
        let (db, report) = try AppDatabase.open(paths: paths)
        #expect(report.appliedMigrations.contains("v6_learning"))
        #expect(try AgentRepository(db).memories().map(\.content) == ["Pass"])
        #expect(try LearningRepository(db).cards(subjectId: "s").isEmpty)
        #expect(try LearningRepository(db).progress(subjectIds: ["s"]) == ProgressStats().with(daily: Array(repeating: 0, count: 30)))
    }
}

extension ProgressStats {
    func with(daily: [Int]) -> ProgressStats { var p = self; p.daily = daily; return p }
}

@Suite struct CardReviewTests {
    @Test func openingACardWithoutRatingChangesNothing() throws {
        let env = try StudyEnv()
        try env.addCards(["What is GDP?", "What is C?"])
        let before = try env.fingerprint()
        // Everything a review session does before the student rates:
        let due = try env.repo.dueCards(subjectIds: [env.subject.id], now: env.t0)
        #expect(due.count == 2)
        _ = try env.repo.card(due[0].id)
        _ = FSRS().preview(due[0].memory, at: env.t0)
        _ = try env.repo.dueCount(subjectIds: nil, now: env.t0)
        _ = try env.repo.progress(subjectIds: [env.subject.id], now: env.t0)
        #expect(try env.fingerprint() == before)
    }

    @Test func ratingWritesStateLogAndEventTogetherAndSurvivesReopen() throws {
        let env = try StudyEnv()
        let id = try #require(try env.addCards(["What is GDP?"]).first)
        var now = env.t0
        for rating in [Rating.good, .good, .good, .again, .good, .easy, .hard, .good] {
            let card = try env.repo.rate(cardId: id, rating: rating, at: now)
            now = max(card.memory.due, now.addingTimeInterval(60))
        }
        let stored = try #require(try env.repo.card(id))
        #expect(stored.memory.reps == 8)
        #expect(stored.memory.lapses == 1)
        #expect(try env.repo.replayedMemory(cardId: id) == stored.memory)       // the state is reproducible from the log

        let (reopened, _) = try AppDatabase.open(paths: env.paths)
        let again = LearningRepository(reopened)
        #expect(try again.card(id)?.memory == stored.memory)
        let counts = try reopened.writer.read { d in
            (try Int.fetchOne(d, sql: "SELECT COUNT(*) FROM review_log WHERE card_id = ?", arguments: [id]) ?? 0,
             try Int.fetchOne(d, sql: "SELECT COUNT(*) FROM activity_event WHERE kind = 'card_review' AND ref_id = ?", arguments: [id]) ?? 0)
        }
        #expect(counts.0 == 8 && counts.1 == 8)
    }

    @Test func suspendedAndDeletedCardsAreNotDueButTheirHistoryCounts() throws {
        let env = try StudyEnv()
        let ids = try env.addCards(["A?", "B?", "C?"])
        try env.repo.rate(cardId: ids[0], rating: .again, at: env.t0)
        try env.repo.rate(cardId: ids[1], rating: .good, at: env.t0)
        try env.repo.setSuspended(ids[1], true)
        try env.repo.deleteCard(ids[0])
        #expect(throws: LearningError.cardNotReviewable) { try env.repo.rate(cardId: ids[0], rating: .good, at: env.t0) }
        #expect(throws: LearningError.cardNotReviewable) { try env.repo.rate(cardId: ids[1], rating: .good, at: env.t0) }
        let due = try env.repo.dueCards(subjectIds: [env.subject.id], now: env.t0.addingTimeInterval(86_400))
        #expect(due.map(\.id) == [ids[2]])
        let p = try env.repo.progress(subjectIds: [env.subject.id], now: env.t0.addingTimeInterval(60))
        #expect(p.cards == 2 && p.reviews7d == 2)                                // the deleted card's review still happened
    }

    @Test func cardsOfTrashedSubjectsAreNotDue() throws {
        let env = try StudyEnv()
        try env.addCards(["A?"])
        #expect(try env.repo.dueCards(subjectIds: nil, now: env.t0).count == 1)
        try LibraryRepository(env.db).trash(.subject, id: env.subject.id)
        #expect(try env.repo.dueCards(subjectIds: nil, now: env.t0).isEmpty)
        try LibraryRepository(env.db).restore(.subject, id: env.subject.id)
        #expect(try env.repo.dueCards(subjectIds: nil, now: env.t0).count == 1)
    }

    @Test func dueOrderAndNewCardLimit() throws {
        let env = try StudyEnv()
        let ids = try env.addCards((1...30).map { "Q\($0)?" })
        try env.repo.rate(cardId: ids[5], rating: .again, at: env.t0)            // learning, due in 1 min
        let due = try env.repo.dueCards(subjectIds: [env.subject.id], now: env.t0.addingTimeInterval(120), newLimit: 10)
        #expect(due.first?.id == ids[5])
        #expect(due.count == 11)
        #expect(try env.repo.dueCards(subjectIds: [], now: env.t0).isEmpty)
    }

    @Test func duplicatesAreSkippedAndTopicsShared() throws {
        let env = try StudyEnv()
        try env.addCards(["What is GDP?"], topic: "GDP")
        let r = try env.db.writer.write { d in
            try LearningRepository.insertCards(d, subjectId: env.subject.id, [
                NewCard(source: StudySource(lessonId: env.lessons[0].id, blockId: "b1-0"), front: "what is  GDP?", back: "x", topic: "gdp"),
                NewCard(source: StudySource(lessonId: env.lessons[0].id, blockId: "b1-1"), front: "Define C", back: "x", topic: " GDP "),
            ], origin: .cortana, taskId: nil, now: env.t0)
        }
        #expect(r.inserted == 1 && r.duplicates == 1)
        let topics = try env.db.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM topic") }
        #expect(topics == 1)
    }

    @Test func cardsWhoseBlockDisappearedAreReported() throws {
        let env = try StudyEnv()
        let ids = try env.addCards(["A?", "B?"])                                 // blocks b1-0 and b1-1
        let v = try #require(try LessonContentRepository(env.db).current(env.lessons[0].id))
        var lecture = v.lecture
        lecture.sections[0].blocks.removeAll { $0.id == "b1-1" }
        try env.db.writer.write { d in
            try LessonContentRepository.addVersion(d, lessonId: env.lessons[0].id, lecture: lecture, enrichment: v.enrichment, by: .user)
        }
        #expect(try env.repo.cardsWithMissingSource(subjectId: env.subject.id) == [ids[1]])
    }
}

@Suite struct QuizStoreTests {
    func readyQuiz(_ env: StudyEnv) throws -> (String, [QuizQuestion]) {
        let quizId = try env.repo.requestQuiz(subjectId: env.subject.id, lessonIds: [env.lessons[0].id], title: "Quiz 1", now: env.t0)
        let src = StudySource(lessonId: env.lessons[0].id, blockId: "b1-0")
        try env.db.writer.write { d in
            try LearningRepository.saveQuestions(d, quizId: quizId, subjectId: env.subject.id, [
                NewQuestion(kind: .multipleChoice, prompt: "GDP?", options: ["a", "b", "c"], answerIndex: 1, explanation: "b", source: src, topic: "GDP"),
                NewQuestion(kind: .trueFalse, prompt: "C is consumption", answerBool: true, explanation: "yes", source: src, topic: "GDP"),
            ])
            try LearningRepository.setQuizStatus(d, quizId: quizId, .ready)
        }
        return (quizId, try env.repo.questions(quizId: quizId))
    }

    @Test func attemptsAnswerOnceAndKeepTheBestScore() throws {
        let env = try StudyEnv()
        let (quizId, qs) = try readyQuiz(env)
        #expect(qs.map(\.kind) == [.multipleChoice, .trueFalse])
        #expect(QuizGrading.grade(qs[0], response: "1") == 1 && QuizGrading.grade(qs[0], response: "0") == 0)
        #expect(QuizGrading.grade(qs[1], response: "true") == 1)

        let a1 = try env.repo.startAttempt(quizId: quizId, now: env.t0)
        try env.repo.answer(attemptId: a1, questionId: qs[0].id, response: "0", score: 0, feedback: nil, evaluatedBy: .auto, at: env.t0)
        #expect(throws: LearningError.alreadyAnswered) {
            try env.repo.answer(attemptId: a1, questionId: qs[0].id, response: "1", score: 1, feedback: nil, evaluatedBy: .auto, at: env.t0)
        }
        try env.repo.answer(attemptId: a1, questionId: qs[1].id, response: "true", score: 1, feedback: nil, evaluatedBy: .auto, at: env.t0)
        try env.repo.finishAttempt(a1, now: env.t0)
        #expect(throws: LearningError.attemptFinished) {
            try env.repo.answer(attemptId: a1, questionId: qs[1].id, response: "x", score: 0, feedback: nil, evaluatedBy: .auto, at: env.t0)
        }
        let a2 = try env.repo.startAttempt(quizId: quizId, now: env.t0)
        for q in qs { try env.repo.answer(attemptId: a2, questionId: q.id, response: "ok", score: 1, feedback: nil, evaluatedBy: .self, at: env.t0) }
        try env.repo.finishAttempt(a2, now: env.t0)
        let quiz = try #require(try env.repo.quiz(quizId))
        #expect(quiz.attempts == 2 && quiz.bestScore == 1 && quiz.questionCount == 2)
    }

    @Test func shufflingKeepsTheRightAnswerAndMovesIt() {
        let src = StudySource(lessonId: "l", blockId: "b")
        let q = NewQuestion(kind: .multipleChoice, prompt: "?", options: ["right", "w1", "w2", "w3"], answerIndex: 0, explanation: "", source: src, topic: nil)
        var rng = SystemRandomNumberGenerator()
        var positions = Set<Int>()
        for _ in 0..<200 {
            let s = q.shuffled(using: &rng)
            #expect(Set(s.options) == Set(q.options))
            #expect(s.answerIndex.map { s.options[$0] } == "right")
            positions.insert(s.answerIndex ?? -1)
        }
        #expect(positions == [0, 1, 2, 3])
        let tf = NewQuestion(kind: .trueFalse, prompt: "?", answerBool: true, explanation: "", source: src, topic: nil)
        #expect(tf.shuffled(using: &rng) == tf)
    }

    @Test func generatingQuizCannotBeStarted() throws {
        let env = try StudyEnv()
        let quizId = try env.repo.requestQuiz(subjectId: env.subject.id, lessonIds: [env.lessons[0].id], title: "Q", now: env.t0)
        #expect(throws: LearningError.quizNotFound) { try env.repo.startAttempt(quizId: quizId) }
        #expect(throws: LearningError.noLessons) { try env.repo.requestQuiz(subjectId: env.subject.id, lessonIds: [], title: "Q") }
    }
}

/// Progress is a pure function of activity_event, review_log and quiz_answer (plus the card/lesson tables).
@Suite struct ProgressTests {
    @Test func numbersReproduceExactlyFromTheFactTables() throws {
        let env = try StudyEnv()
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tehran")!
        let now = env.t0
        let day: TimeInterval = 86_400
        let ids = try env.addCards(["A?", "B?", "C?", "D?"], topic: "Inflation", at: now.addingTimeInterval(-40 * day))
        // Facts written directly, as they would be in the tables.
        try env.db.writer.write { d in
            func log(_ card: String, _ rating: Int, _ ago: Double, before: Int) throws {
                try d.execute(sql: """
                    INSERT INTO review_log(id, card_id, rating, reviewed_at, state_before, state_after, stability_after, difficulty_after, due_after)
                    VALUES (?, ?, ?, ?, ?, 2, 30, 5, ?)
                    """, arguments: [UUID().uuidString, card, rating, now.addingTimeInterval(-ago * day), before, now])
                try d.execute(sql: "INSERT INTO activity_event(id, kind, subject_id, lesson_id, ref_id, at) VALUES (?, 'card_review', ?, ?, ?, ?)",
                              arguments: [UUID().uuidString, env.subject.id, env.lessons[0].id, card, now.addingTimeInterval(-ago * day)])
            }
            try log(ids[0], 3, 0.1, before: 2)     // today, review state, ok
            try log(ids[0], 1, 1.1, before: 2)     // yesterday, lapse
            try log(ids[1], 3, 2.1, before: 2)     // 2 days ago, ok
            try log(ids[1], 1, 5.0, before: 1)     // learning state: not part of retention
            try log(ids[2], 1, 10.0, before: 2)    // 10 days ago, lapse (outside 7d)
            try log(ids[2], 4, 45.0, before: 1)    // outside 30 days
            try d.execute(sql: "UPDATE card SET state = 2, stability = 30, reps = 2, due_at = ? WHERE id = ?", arguments: [now.addingTimeInterval(day), ids[0]])
            try d.execute(sql: "UPDATE card SET state = 2, stability = 5, reps = 2, due_at = ? WHERE id = ?", arguments: [now.addingTimeInterval(-day), ids[1]])
            try d.execute(sql: "INSERT INTO activity_event(id, kind, subject_id, lesson_id, at) VALUES ('r1', 'lesson_read', ?, ?, ?)",
                          arguments: [env.subject.id, env.lessons[1].id, now.addingTimeInterval(-3 * day)])
        }
        // A quiz answered 1 day ago: one right, one wrong, one half right.
        let quizId = try env.repo.requestQuiz(subjectId: env.subject.id, lessonIds: [env.lessons[0].id], title: "Q", now: now)
        let src = StudySource(lessonId: env.lessons[0].id, blockId: "b1-0")
        try env.db.writer.write { d in
            try LearningRepository.saveQuestions(d, quizId: quizId, subjectId: env.subject.id, (0..<3).map {
                NewQuestion(kind: .shortAnswer, prompt: "q\($0)", answerText: "a", explanation: "e", source: src, topic: "Inflation")
            })
            try LearningRepository.setQuizStatus(d, quizId: quizId, .ready)
        }
        let qs = try env.repo.questions(quizId: quizId)
        let attempt = try env.repo.startAttempt(quizId: quizId, now: now.addingTimeInterval(-day))
        for (q, s) in zip(qs, [1.0, 0, 0.5]) {
            try env.repo.answer(attemptId: attempt, questionId: q.id, response: "x", score: s, feedback: nil, evaluatedBy: .self, at: now.addingTimeInterval(-day))
        }

        let p = try env.repo.progress(subjectIds: [env.subject.id], now: now, calendar: cal)
        #expect(p.lessons == 2 && p.lessonsRead == 1)
        #expect(p.cards == 4 && p.cardsNew == 2 && p.cardsDue == 1 && p.cardsMature == 1)
        #expect(p.reviews7d == 4)
        #expect(p.reviews30d == 5)
        #expect(p.retention30d == 2.0 / 4.0)                                     // review-state reviews in 30d: ok, lapse, ok, lapse
        #expect(p.quizAnswers30d == 3 && p.quizAccuracy30d == 0.5)
        #expect(p.streakDays == 4)                                               // today, 1, 2 and 3 days ago
        #expect(p.daily.count == 30 && p.daily.last == 1 && p.daily.reduce(0, +) == 9)
        #expect(p.weakTopics.map(\.topic) == ["Inflation"])
        // Computing again gives the same answer: nothing is cached or estimated.
        #expect(try env.repo.progress(subjectIds: [env.subject.id], now: now, calendar: cal) == p)
    }

    @Test func lessonReadsAreDeduplicatedWithinSixHours() throws {
        let env = try StudyEnv()
        try env.repo.recordLessonRead(lessonId: env.lessons[0].id, at: env.t0)
        try env.repo.recordLessonRead(lessonId: env.lessons[0].id, at: env.t0.addingTimeInterval(3600))
        try env.repo.recordLessonRead(lessonId: env.lessons[0].id, at: env.t0.addingTimeInterval(7 * 3600))
        let n = try env.db.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM activity_event WHERE kind = 'lesson_read'") }
        #expect(n == 2)
    }

    @Test func lessonGameEventsCountOnceAndFirstAnswerWins() throws {
        let env = try StudyEnv()
        let lesson = env.lessons[0].id
        try env.repo.recordGame(.level(sectionId: "s1"), lessonId: lesson)
        try env.repo.recordGame(.level(sectionId: "s1"), lessonId: lesson)            // scrolled past again
        try env.repo.recordGame(.checkpoint(id: "c1", correct: false), lessonId: lesson)
        try env.repo.recordGame(.checkpoint(id: "c1", correct: true), lessonId: lesson) // a second try doesn't count
        try env.repo.recordGame(.checkpoint(id: "c2", correct: true), lessonId: lesson)
        try env.repo.recordGame(.finished, lessonId: lesson)
        try env.repo.recordGame(.finished, lessonId: lesson)
        let r = try env.repo.gameRecord(lessonId: lesson)
        #expect(r.levels == ["s1"] && r.answered == ["c1": false, "c2": true] && r.finished)
        #expect(try env.repo.gameRecord(lessonId: env.lessons[1].id) == .init())
        let n = try env.db.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM activity_event") }
        #expect(n == 4)
    }
}

@Suite struct MigrationV9Tests {
    @Test func oldQuestionsSurviveAndGetNoSkill() throws {
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("mig9-\(UUID().uuidString)"))
        try paths.ensureDirectories()
        do {
            let pool = try DatabasePool(path: paths.database.path)
            try AppDatabase.migrator.migrate(pool, upTo: "v8_search_planner")
            try pool.write { db in
                try Campus(id: "c", name: "C").insert(db); try Term(id: "t", campusId: "c", name: "T").insert(db)
                try Subject(id: "s", termId: "t", name: "S").insert(db)
                try db.execute(sql: "INSERT INTO quiz(id, subject_id, title, lesson_ids_json, status, created_at) VALUES ('q','s','Old','[]','ready',?)",
                               arguments: [Date()])
                try Lesson(id: "l", subjectId: "s", number: 1, title: "L").insert(db)
                try db.execute(sql: """
                    INSERT INTO quiz_question(id, quiz_id, ordinal, kind, prompt, options_json, explanation, lesson_id, block_id)
                    VALUES ('x', 'q', 0, 'short', 'Old question?', '[]', 'e', 'l', 'b')
                    """)
            }
            try pool.close()
        }
        let (db, report) = try AppDatabase.open(paths: paths)
        #expect(report.appliedMigrations.contains("v9_question_skill"))
        #expect(report.preMigrationBackup != nil)                                  // backed up before migrating
        let qs = try LearningRepository(db).questions(quizId: "q")
        #expect(qs.map(\.prompt) == ["Old question?"] && qs.first?.skill == nil)
    }
}

@Suite struct MigrationV7Tests {
    @Test func existingQuizzesBecomePlainQuizzesAndPrepTablesExist() throws {
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("mig7-\(UUID().uuidString)"))
        try paths.ensureDirectories()
        do {
            let pool = try DatabasePool(path: paths.database.path)
            try AppDatabase.migrator.migrate(pool, upTo: "v6_learning")
            try pool.write { db in
                try Campus(id: "c", name: "C").insert(db); try Term(id: "t", campusId: "c", name: "T").insert(db)
                try Subject(id: "s", termId: "t", name: "S").insert(db)
                try db.execute(sql: "INSERT INTO quiz(id, subject_id, title, lesson_ids_json, status, created_at) VALUES ('q','s','Old quiz','[]','ready',?)",
                               arguments: [Date()])
            }
            try pool.close()
        }
        let (db, report) = try AppDatabase.open(paths: paths)
        #expect(report.appliedMigrations.contains("v7_exam_prep"))
        let quizzes = try LearningRepository(db).quizzes(subjectId: "s")
        #expect(quizzes.map(\.title) == ["Old quiz"] && quizzes.first?.kind == .quiz)
        #expect(try ExamPrepRepository(db).preps(subjectId: "s").isEmpty)
    }
}

@Suite struct ExamPrepStoreTests {
    @Test func createQueuesARevisionAndKeepsTheExamLink() throws {
        let env = try StudyEnv()
        let exam = try LibraryRepository(env.db).save(CalendarItem(subjectId: env.subject.id, title: "Midterm", dueAt: env.t0.addingTimeInterval(5 * 86_400)))
        let repo = ExamPrepRepository(env.db)
        #expect(throws: LearningError.noLessons) { try repo.create(subjectId: env.subject.id, examId: nil, title: "x", lessonIds: []) }
        let id = try repo.create(subjectId: env.subject.id, examId: exam.id, title: "Midterm", lessonIds: env.lessons.map(\.id), now: env.t0)
        let prep = try #require(try repo.prep(id))
        #expect(prep.exam?.id == exam.id && prep.lessonIds == env.lessons.map(\.id) && prep.subjectName == "Macro")
        #expect(prep.latest?.status == .generating && prep.ready == nil)
        let task = try #require(try TaskRepository(env.db).tasks().first { $0.kind == "revision" })
        #expect(task.status == .pending)
        try repo.delete(id)
        #expect(try repo.preps(subjectId: env.subject.id).isEmpty)
    }
}
