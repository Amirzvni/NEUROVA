import ClaudeEngine
import Foundation
import GRDB
import NeurovaDomain
import NeurovaLearning
import NeurovaStore
import Testing
@testable import Cortana

@Suite(.timeLimit(.minutes(1))) struct RevisionGenerationTests {
    /// The env's lessons have lines «تورم یعنی…», «GDP = …» (formula), «C مصرف خانوار…» with an AI enrichment on line 0.
    @Test func revisionQuotesLinesVerbatimAndKeepsLayersApart() async throws {
        let env = try StudyGenEnv(lessonCount: 2)
        _ = try LessonContentRepository(env.db).saveNote(lessonId: env.lessons[0].id, anchorBlockId: "lb1-1", body: "این فرمول حتماً تو امتحان میاد")
        env.ai.configure { s in
            s.revision = { prompt in
                let k = FakeStudyAI.keys(prompt)        // n1..n3 lesson 1, n4..n6 lesson 2
                let long = Array(repeating: "خیلی طولانی", count: 60).joined(separator: " ")
                return """
                {"topics":[
                 {"title":"تورم","keys":["\(k[0])","\(k[3])"],"summary":"تورم یعنی بالا رفتن مداوم قیمت‌ها.","summaryKeys":["\(k[0])","n999"]},
                 {"title":"GDP","keys":["[\(k[1])]","\(k[2])","\(k[0])","n77"],"summary":"\(long)","summaryKeys":["\(k[1])"]},
                 {"title":"خالی","keys":["n88"],"summary":"x","summaryKeys":[]}
                ]}
                """
            }
        }
        let prepId = try ExamPrepRepository(env.db).create(subjectId: env.subject.id, examId: nil, title: "میان‌ترم",
                                                           lessonIds: env.lessons.map(\.id))
        await env.pipeline().runUntilIdle()
        let prep = try #require(try ExamPrepRepository(env.db).prep(prepId))
        let version = try #require(prep.ready)
        let doc = try #require(version.doc)
        #expect(doc.topics.map(\.title) == ["تورم", "GDP"])
        // Layer 1: exact block text and LaTeX, with the source.
        let t1 = doc.topics[0]
        #expect(t1.excerpts.map(\.text) == ["تورم یعنی افزایش مداوم سطح عمومی قیمت‌ها", "تورم یعنی افزایش مداوم سطح عمومی قیمت‌ها"])
        #expect(t1.excerpts.map(\.source.blockId) == ["lb1-0", "lb2-0"])
        #expect(t1.excerpts.map(\.lessonNumber) == [1, 2])
        let t2 = doc.topics[1]
        #expect(t2.excerpts.first?.latex == "GDP = C + I + G + (X - M)")
        // Layer 2: summary kept when short, removed when it would dominate; anchors restricted to the topic's lines.
        #expect(t1.summary == "تورم یعنی بالا رفتن مداوم قیمت‌ها.")
        #expect(t1.summarySources == [StudySource(lessonId: env.lessons[0].id, blockId: "lb1-0")])
        #expect(t2.summary == nil)
        // Layer 3: the student's note on a quoted line, untouched.
        #expect(t2.notes.map(\.body) == ["این فرمول حتماً تو امتحان میاد"])
        let report = try #require(version.report)
        #expect(report.unknownKeys == 2 && report.repeatedKeys == 1 && report.emptyTopics == 1 && report.summariesRemoved == 1)
        #expect(doc.linesIncluded == 4 && doc.linesTotal == 6)
        // CORTANA's earlier enrichment is not offered as source material.
        #expect(!(env.ai.state.withLock { $0.prompts.first } ?? "").contains("AI note"))
    }

    @Test func regeneratingKeepsOldVersionsAndFailuresAreVisible() async throws {
        let env = try StudyGenEnv(lessonCount: 1)
        env.ai.configure { s in s.revision = { p in #"{"topics":[{"title":"A","keys":["\#(FakeStudyAI.keys(p)[0])"],"summary":"","summaryKeys":[]}]}"# } }
        let repo = ExamPrepRepository(env.db)
        let prepId = try repo.create(subjectId: env.subject.id, examId: nil, title: "Final", lessonIds: [env.lessons[0].id])
        await env.pipeline().runUntilIdle()
        env.ai.configure { s in s.revision = { _ in #"{"topics":[{"title":"bad","keys":["n404"],"summary":"","summaryKeys":[]}]}"# } }
        try repo.regenerate(prepId: prepId)
        let p = env.pipeline()
        for _ in 0..<3 {
            await p.runUntilIdle()
            try syncWrite(env.db) { try $0.execute(sql: "UPDATE agent_task SET not_before = NULL") }
        }
        let versions = try repo.versions(prepId: prepId)
        #expect(versions.map(\.status) == [.failed, .ready])
        let prep = try #require(try repo.prep(prepId))
        #expect(prep.latest?.status == .failed && prep.ready?.doc?.topics.map(\.title) == ["A"])   // the good version still shows
    }

    @Test func practiceExamsAreLabeledAndFocusOnWeakTopics() async throws {
        let env = try StudyGenEnv(lessonCount: 1)
        env.ai.configure { s in
            s.quiz = { p in
                let k = FakeStudyAI.keys(p)
                return #"{"questions":[{"kind":"true_false","prompt":"C یعنی مصرف خانوار","options":[],"answerIndex":-1,"answerBool":true,"answerText":"","explanation":"درسته.","source":"\#(k[2])","topic":"GDP"}]}"#
            }
        }
        let prepId = try ExamPrepRepository(env.db).create(subjectId: env.subject.id, examId: nil, title: "Final", lessonIds: [env.lessons[0].id])
        let quizId = try env.learning.requestQuiz(subjectId: env.subject.id, lessonIds: [env.lessons[0].id], title: "Practice exam",
                                                  questionCount: 25, kind: .practiceExam, examPrepId: prepId, focus: ["تورم", "GDP"])
        await env.pipeline().runUntilIdle()
        let exams = try ExamPrepRepository(env.db).practiceExams(prepId: prepId)
        #expect(exams.map(\.id) == [quizId] && exams.first?.kind == .practiceExam && exams.first?.status == .ready)
        #expect(try env.learning.quizzes(subjectId: env.subject.id).isEmpty)              // not mixed into the plain quiz list
        let prompt = try #require(env.ai.state.withLock { $0.prompts.first { $0.contains("Write 25 questions that test how well") } })
        #expect(prompt.contains("It is NOT the real exam"))
        #expect(prompt.contains("تورم | GDP"))
    }
}

@Suite struct ExamPracticeDataTests {
    @Test func prioritiesComeFromAnswersOnTheTopicsLines() throws {
        let env = try StudyGenEnv(lessonCount: 1)
        let now = Date()
        // Cards on line 0 (reviewed badly) and line 2 (never reviewed); a quiz answer on line 1.
        try syncWrite(env.db) { d in
            _ = try LearningRepository.insertCards(d, subjectId: env.subject.id, [
                NewCard(source: StudySource(lessonId: env.lessons[0].id, blockId: "lb1-0"), front: "تورم؟", back: "افزایش قیمت‌ها", topic: "تورم"),
                NewCard(source: StudySource(lessonId: env.lessons[0].id, blockId: "lb1-2"), front: "C؟", back: "مصرف خانوار", topic: "GDP"),
            ], origin: .cortana, taskId: nil, now: now)
        }
        let inflationCard = try #require(try env.learning.cards(subjectId: env.subject.id).first { $0.source.blockId == "lb1-0" })
        var t = now.addingTimeInterval(-3 * 86_400)
        for r in [Rating.again, .again, .hard, .again] { _ = try env.learning.rate(cardId: inflationCard.id, rating: r, at: t); t += 600 }
        let data = try ExamPrepRepository(env.db).practiceData(subjectId: env.subject.id, blockIds: ["lb1-0", "lb1-1", "lb1-2"])
        #expect(data.events.count == 4 && data.cardsPerBlock == ["lb1-0": 1, "lb1-2": 1])

        func topic(_ id: String, _ blocks: [String]) -> RevisionTopic {
            RevisionTopic(id: id, title: id, excerpts: blocks.map { RevisionExcerpt(source: StudySource(lessonId: "l", blockId: $0), lessonNumber: 1, text: "", latex: nil) },
                          summary: nil, summarySources: [], notes: [])
        }
        let ranked = ExamPriorities.rank([topic("formula", ["lb1-1"]), topic("inflation", ["lb1-0"]), topic("parts", ["lb1-2"])],
                                         events: data.events, cardsPerBlock: data.cardsPerBlock, now: now)
        #expect(ranked.map(\.topicId) == ["inflation", "parts", "formula"])
        #expect(ranked[0].reason == .weak(misses: 3, attempts: 4))
        #expect(ranked[1].reason == .notPracticedYet(cards: 1))
        #expect(ranked[2].reason == .noPractice)
    }
}

/// Synchronous write (inside async tests the async GRDB overload would be picked).
func syncWrite(_ db: AppDatabase, _ body: (Database) throws -> Void) throws {
    try db.writer.write { try body($0) }
}
