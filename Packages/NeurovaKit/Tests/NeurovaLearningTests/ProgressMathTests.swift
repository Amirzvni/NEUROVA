import Foundation
import NeurovaDomain
import Testing
@testable import NeurovaLearning

@Suite struct WeakTopicTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func ago(_ d: Double) -> Date { now.addingTimeInterval(-d * 86_400) }

    @Test func needsEnoughEvidenceAndRecentMissesWeighMore() {
        let events = [
            TopicEvent(topic: "GDP", at: ago(1), score: 0), TopicEvent(topic: "GDP", at: ago(2), score: 0), TopicEvent(topic: "GDP", at: ago(30), score: 1),
            TopicEvent(topic: "CPI", at: ago(60), score: 0), TopicEvent(topic: "CPI", at: ago(60), score: 0), TopicEvent(topic: "CPI", at: ago(1), score: 1),
            TopicEvent(topic: "NFP", at: ago(1), score: 0), TopicEvent(topic: "NFP", at: ago(1), score: 0),        // only 2 answers: no verdict
        ]
        let weak = WeakTopics.compute(events, now: now)
        #expect(weak.map(\.topic) == ["GDP"])                      // CPI's misses are old and it was answered right recently
        #expect(weak[0].misses == 2 && weak[0].attempts == 3 && weak[0].lastMiss == ago(1))
        #expect(weak[0].weakness > 0.85)                        // (0.95 + 0.91) / (0.95 + 0.91 + 0.23)
    }

    @Test func noActivityMeansNoWeakTopics() {
        #expect(WeakTopics.compute([], now: now).isEmpty)
    }
}

@Suite struct StreakTests {
    @Test func countsConsecutiveDaysEndingTodayOrYesterday() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Tehran")!
        let today = cal.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000))
        func d(_ n: Int) -> Date { cal.date(byAdding: .day, value: -n, to: today)! }
        #expect(ProgressStats.streak(activeDays: [d(0), d(1), d(2), d(4)], today: today, calendar: cal) == 3)
        #expect(ProgressStats.streak(activeDays: [d(1), d(2)], today: today, calendar: cal) == 2)     // not broken until today ends
        #expect(ProgressStats.streak(activeDays: [d(2)], today: today, calendar: cal) == 0)
        #expect(ProgressStats.streak(activeDays: [], today: today, calendar: cal) == 0)
    }
}

@Suite struct GradingTests {
    let src = StudySource(lessonId: "l", blockId: "b")

    @Test func closedQuestionsAreGradedLocally() {
        let mcq = QuizQuestion(id: "1", quizId: "q", ordinal: 0, kind: .multipleChoice, prompt: "?", options: ["a", "b", "c"], answerIndex: 2,
                               answerBool: nil, answerText: nil, explanation: "", source: src, topic: nil)
        #expect(QuizGrading.grade(mcq, response: "2") == 1)
        #expect(QuizGrading.grade(mcq, response: "1") == 0)
        #expect(mcq.correctText == "c")
        let tf = QuizQuestion(id: "2", quizId: "q", ordinal: 1, kind: .trueFalse, prompt: "?", options: [], answerIndex: nil,
                              answerBool: false, answerText: nil, explanation: "", source: src, topic: nil)
        #expect(QuizGrading.grade(tf, response: "false") == 1 && QuizGrading.grade(tf, response: "true") == 0)
    }

    @Test func shortAnswersOnlyAutoPassOnAnExactMatch() {
        let q = QuizQuestion(id: "3", quizId: "q", ordinal: 2, kind: .shortAnswer, prompt: "?", options: [], answerIndex: nil,
                             answerBool: nil, answerText: "مصرف خانوار", explanation: "", source: src, topic: nil)
        #expect(QuizGrading.grade(q, response: "  مصرف‌ خانوار ") == 1)      // spacing/ZWNJ differences
        #expect(QuizGrading.grade(q, response: "مصرف") == nil)              // needs CORTANA or the student to judge
    }
}
