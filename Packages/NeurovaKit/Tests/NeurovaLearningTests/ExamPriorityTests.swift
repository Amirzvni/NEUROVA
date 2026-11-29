import Foundation
import Testing
@testable import NeurovaLearning

@Suite struct ExamPriorityTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func ago(_ d: Double) -> Date { now.addingTimeInterval(-d * 86_400) }
    func topic(_ id: String, _ blocks: [String]) -> RevisionTopic {
        RevisionTopic(id: id, title: id, excerpts: blocks.map { RevisionExcerpt(source: StudySource(lessonId: "l", blockId: $0), lessonNumber: 1, text: "", latex: nil) },
                      summary: nil, summarySources: [], notes: [])
    }

    @Test func everyReasonComesFromData() {
        let topics = [topic("strong", ["s"]), topic("weak", ["w1", "w2"]), topic("unpracticed", ["u"]), topic("none", ["n"]), topic("little", ["l"])]
        let events = [
            BlockEvent(blockId: "s", at: ago(1), score: 1), BlockEvent(blockId: "s", at: ago(2), score: 1), BlockEvent(blockId: "s", at: ago(3), score: 0),
            BlockEvent(blockId: "w1", at: ago(1), score: 0), BlockEvent(blockId: "w2", at: ago(1), score: 0), BlockEvent(blockId: "w2", at: ago(5), score: 1),
            BlockEvent(blockId: "l", at: ago(1), score: 0),
        ]
        let ranked = ExamPriorities.rank(topics, events: events, cardsPerBlock: ["u": 2], now: now)
        #expect(ranked.map(\.topicId) == ["weak", "unpracticed", "none", "little", "strong"])
        #expect(ranked[0].reason == .weak(misses: 2, attempts: 3))
        #expect(ranked[1].reason == .notPracticedYet(cards: 2))
        #expect(ranked[2].reason == .noPractice)
        #expect(ranked[3].reason == .littleData(attempts: 1, misses: 1))
        #expect(ranked[4].reason == .strong(attempts: 3, misses: 1))
    }

    @Test func oldMistakesFadeAgainstRecentSuccess() {
        let events = [BlockEvent(blockId: "a", at: ago(60), score: 0), BlockEvent(blockId: "a", at: ago(60), score: 0),
                      BlockEvent(blockId: "a", at: ago(1), score: 1), BlockEvent(blockId: "a", at: ago(2), score: 1)]
        let r = ExamPriorities.rank([topic("a", ["a"])], events: events, cardsPerBlock: [:], now: now)
        #expect(r[0].reason == .strong(attempts: 4, misses: 2))
    }

    @Test func recommendationsFollowTheData() {
        let p = ExamPriorities.rank([topic("A", ["a"]), topic("B", ["b"])],
                                    events: (0..<3).map { _ in BlockEvent(blockId: "a", at: ago(1), score: 0) }, cardsPerBlock: [:], now: now)
        let recs = ExamAdvice.recommendations(daysUntilExam: 3, dueCards: 12, priorities: p, practiceExamsTaken: 0, bestPracticeScore: nil, hasRevision: true)
        #expect(recs == [.examSoon(days: 3), .reviewDue(cards: 12), .practiceWeak(topics: ["A"]), .makeCards(topics: 1), .readRevision, .takePracticeExam])
        let later = ExamAdvice.recommendations(daysUntilExam: 30, dueCards: 0, priorities: [], practiceExamsTaken: 2, bestPracticeScore: 0.6, hasRevision: true)
        #expect(later == [.retakePracticeExam(bestScore: 0.6)])
        #expect(ExamAdvice.recommendations(daysUntilExam: nil, dueCards: 0, priorities: [], practiceExamsTaken: 1, bestPracticeScore: 0.9, hasRevision: true).isEmpty)
    }
}
