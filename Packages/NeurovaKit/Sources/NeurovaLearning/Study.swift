import Foundation
import NeurovaDomain

/// Where a card or question comes from: one lecture block of one lesson.
public struct StudySource: Codable, Hashable, Sendable {
    public var lessonId: String
    public var blockId: String
    public init(lessonId: String, blockId: String) { self.lessonId = lessonId; self.blockId = blockId }
}

public enum CardOrigin: String, Codable, Sendable { case cortana, user }

public struct StudyCard: Sendable, Equatable, Identifiable {
    public var id: String
    public var subjectId: String
    public var source: StudySource
    public var front: String
    public var back: String
    public var topic: String?
    public var origin: CardOrigin
    public var createdAt: Date
    public var updatedAt: Date
    public var suspended: Bool
    public var memory: MemoryState
    /// For display ("Lesson 3").
    public var lessonNumber: Int
    public var lessonTitle: String
    public init(id: String, subjectId: String, source: StudySource, front: String, back: String, topic: String?, origin: CardOrigin,
                createdAt: Date, updatedAt: Date, suspended: Bool, memory: MemoryState, lessonNumber: Int, lessonTitle: String) {
        self.id = id; self.subjectId = subjectId; self.source = source; self.front = front; self.back = back; self.topic = topic
        self.origin = origin; self.createdAt = createdAt; self.updatedAt = updatedAt; self.suspended = suspended; self.memory = memory
        self.lessonNumber = lessonNumber; self.lessonTitle = lessonTitle
    }

    public var isNew: Bool { memory.reps == 0 }
    /// Mature: stable for three weeks or more.
    public var isMature: Bool { memory.state == .review && (memory.stability ?? 0) >= 21 }
}

public enum QuestionKind: String, Codable, Sendable, CaseIterable {
    case multipleChoice = "mcq", trueFalse = "true_false", shortAnswer = "short"
}

public struct QuizQuestion: Sendable, Equatable, Identifiable {
    public var id: String
    public var quizId: String
    public var ordinal: Int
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
    public init(id: String, quizId: String, ordinal: Int, kind: QuestionKind, prompt: String, options: [String], answerIndex: Int?,
                answerBool: Bool?, answerText: String?, explanation: String, source: StudySource, topic: String?, skill: QuestionSkill? = nil) {
        self.id = id; self.quizId = quizId; self.ordinal = ordinal; self.kind = kind; self.prompt = prompt; self.options = options
        self.answerIndex = answerIndex; self.answerBool = answerBool; self.answerText = answerText; self.explanation = explanation
        self.source = source; self.topic = topic; self.skill = skill
    }

    /// The correct answer as text (for feedback).
    public var correctText: String {
        switch kind {
        case .multipleChoice: answerIndex.flatMap { options.indices.contains($0) ? options[$0] : nil } ?? ""
        case .trueFalse: answerBool == true ? "true" : "false"
        case .shortAnswer: answerText ?? ""
        }
    }
}

public enum QuizStatus: String, Codable, Sendable { case generating, ready, failed }

public enum QuizKind: String, Codable, Sendable {
    case quiz
    /// A practice exam: always labeled as practice, never presented as the real exam.
    case practiceExam = "practice_exam"
}

public struct Quiz: Sendable, Equatable, Identifiable {
    public var id: String
    public var subjectId: String
    public var title: String
    public var lessonIds: [String]
    public var createdAt: Date
    public var status: QuizStatus
    public var questionCount: Int
    public var attempts: Int
    /// Best finished attempt, 0...1.
    public var bestScore: Double?
    public var kind: QuizKind
    public var examPrepId: String?
    public init(id: String, subjectId: String, title: String, lessonIds: [String], createdAt: Date, status: QuizStatus,
                questionCount: Int, attempts: Int, bestScore: Double?, kind: QuizKind = .quiz, examPrepId: String? = nil) {
        self.id = id; self.subjectId = subjectId; self.title = title; self.lessonIds = lessonIds; self.createdAt = createdAt
        self.status = status; self.questionCount = questionCount; self.attempts = attempts; self.bestScore = bestScore
        self.kind = kind; self.examPrepId = examPrepId
    }
}

public enum AnswerEvaluator: String, Codable, Sendable { case auto, cortana, `self` }

public struct QuizAnswer: Sendable, Equatable, Identifiable {
    public var id: String
    public var attemptId: String
    public var questionId: String
    public var response: String
    /// 0 (wrong), 0.5 (partly right) or 1 (right).
    public var score: Double
    public var feedback: String?
    public var evaluatedBy: AnswerEvaluator
    public var answeredAt: Date
    public init(id: String, attemptId: String, questionId: String, response: String, score: Double, feedback: String?,
                evaluatedBy: AnswerEvaluator, answeredAt: Date) {
        self.id = id; self.attemptId = attemptId; self.questionId = questionId; self.response = response; self.score = score
        self.feedback = feedback; self.evaluatedBy = evaluatedBy; self.answeredAt = answeredAt
    }
}

/// Deterministic grading for closed questions. Short answers are graded by CORTANA or by the student.
public enum QuizGrading {
    public static func grade(_ q: QuizQuestion, response: String) -> Double? {
        switch q.kind {
        case .multipleChoice: return Int(response) == q.answerIndex ? 1 : 0
        case .trueFalse: return (response == "true") == (q.answerBool ?? false) ? 1 : 0
        case .shortAnswer:
            // Exact match after normalization counts as right without asking anyone.
            guard let expected = q.answerText else { return nil }
            return normalize(response) == normalize(expected) && !normalize(expected).isEmpty ? 1 : nil
        }
    }

    static func normalize(_ s: String) -> String {
        PersianText.searchKey(s).filter { $0.isLetter || $0.isNumber }
    }
}

/// Generation outcome, shown to the student ("12 cards made, 2 skipped: source not found").
public struct GenerationReport: Codable, Sendable, Equatable {
    public var made: Int = 0
    public var rejectedSource: Int = 0
    public var rejectedDuplicate: Int = 0
    public var rejectedUngrounded: Int = 0
    public var rejectedInvalid: Int = 0
    public init() {}
    public var rejected: Int { rejectedSource + rejectedDuplicate + rejectedUngrounded + rejectedInvalid }
}

/// What a question tests (D67), used to show the student where their gaps are.
public enum QuestionSkill: String, Codable, Sendable, CaseIterable {
    /// Remembering a definition, formula or fact.
    case recall
    /// Explaining in other words, interpreting, giving the reason.
    case understand
    /// Using a concept, formula or method in a new situation or with new numbers.
    case apply
    /// Comparing, predicting effects, connecting ideas across lessons, spotting a misconception.
    case analyze
}
