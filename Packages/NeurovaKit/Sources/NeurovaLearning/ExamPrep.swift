import Foundation
import NeurovaDomain

// MARK: - Revision document

/// A lecture line quoted verbatim in a revision document (layer 1: the student's own notes).
public struct RevisionExcerpt: Codable, Sendable, Equatable {
    public var source: StudySource
    public var lessonNumber: Int
    /// Snapshot of the block text when the document was made (the link still opens the live lesson).
    public var text: String
    public var latex: String?
    public init(source: StudySource, lessonNumber: Int, text: String, latex: String?) {
        self.source = source; self.lessonNumber = lessonNumber; self.text = text; self.latex = latex
    }
}

/// The student's personal note on one of the quoted lines (layer 3, verbatim).
public struct RevisionNote: Codable, Sendable, Equatable {
    public var lessonId: String
    public var noteId: String
    public var anchorBlockId: String
    public var body: String
    public init(lessonId: String, noteId: String, anchorBlockId: String, body: String) {
        self.lessonId = lessonId; self.noteId = noteId; self.anchorBlockId = anchorBlockId; self.body = body
    }
}

public struct RevisionTopic: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var excerpts: [RevisionExcerpt]
    /// CORTANA's short summary (layer 2), anchored to some of this topic's lines. Nil if it broke the rules.
    public var summary: String?
    public var summarySources: [StudySource]
    public var notes: [RevisionNote]
    public init(id: String, title: String, excerpts: [RevisionExcerpt], summary: String?, summarySources: [StudySource], notes: [RevisionNote]) {
        self.id = id; self.title = title; self.excerpts = excerpts; self.summary = summary
        self.summarySources = summarySources; self.notes = notes
    }

    public var blockIds: Set<String> { Set(excerpts.map(\.source.blockId)) }
}

public struct RevisionDoc: Codable, Sendable, Equatable {
    public var topics: [RevisionTopic]
    /// Lecture lines included / lecture lines offered.
    public var linesIncluded: Int
    public var linesTotal: Int
    public init(topics: [RevisionTopic], linesIncluded: Int, linesTotal: Int) {
        self.topics = topics; self.linesIncluded = linesIncluded; self.linesTotal = linesTotal
    }
    public var coverage: Double { linesTotal == 0 ? 0 : Double(linesIncluded) / Double(linesTotal) }
}

public struct RevisionReport: Codable, Sendable, Equatable {
    public var unknownKeys = 0
    public var repeatedKeys = 0
    public var emptyTopics = 0
    public var summariesRemoved = 0
    public init() {}
}

// MARK: - Topic priority (from real practice data only)

/// One practice result on one lecture line: a card rating or a quiz answer.
public struct BlockEvent: Sendable, Equatable {
    public var blockId: String
    public var at: Date
    /// 1 = remembered/right, 0 = forgotten/wrong.
    public var score: Double
    public init(blockId: String, at: Date, score: Double) { self.blockId = blockId; self.at = at; self.score = score }
}

public enum PriorityReason: Sendable, Equatable {
    /// Missed often lately (recency-weighted).
    case weak(misses: Int, attempts: Int)
    /// Cards exist but were never reviewed and no quiz touched it.
    case notPracticedYet(cards: Int)
    /// No cards or questions cover these lines at all.
    case noPractice
    /// Too little data to judge (one or two answers).
    case littleData(attempts: Int, misses: Int)
    /// Mostly answered right.
    case strong(attempts: Int, misses: Int)
}

public struct TopicPriority: Sendable, Equatable, Identifiable {
    public var id: String { topicId }
    public var topicId: String
    public var title: String
    public var reason: PriorityReason
    /// Higher = study first.
    public var score: Double
}

public enum ExamPriorities {
    public static let weakThreshold = 0.35
    public static let halfLifeDays = 14.0

    /// Ranks the revision topics by how the student actually did on their lines.
    public static func rank(_ topics: [RevisionTopic], events: [BlockEvent], cardsPerBlock: [String: Int], now: Date) -> [TopicPriority] {
        let byBlock = Dictionary(grouping: events, by: \.blockId)
        return topics.map { t -> TopicPriority in
            let evts = t.blockIds.flatMap { byBlock[$0] ?? [] }
            let cards = t.blockIds.reduce(0) { $0 + (cardsPerBlock[$1] ?? 0) }
            let misses = evts.filter { $0.score < 0.5 }.count
            let reason: PriorityReason
            let score: Double
            if evts.count >= 3 {
                var w = 0.0, total = 0.0
                for e in evts {
                    let weight = pow(0.5, max(0, now.timeIntervalSince(e.at) / 86_400) / halfLifeDays)
                    w += weight * (1 - e.score); total += weight
                }
                let weakness = total > 0 ? w / total : 0
                if weakness >= weakThreshold {
                    reason = .weak(misses: misses, attempts: evts.count); score = 3 + weakness
                } else {
                    reason = .strong(attempts: evts.count, misses: misses); score = weakness
                }
            } else if !evts.isEmpty {
                reason = .littleData(attempts: evts.count, misses: misses); score = 1 + 0.9 * Double(misses) / Double(evts.count)   // stays below "never practiced"
            } else if cards > 0 {
                reason = .notPracticedYet(cards: cards); score = 2.5
            } else {
                reason = .noPractice; score = 2
            }
            return TopicPriority(topicId: t.id, title: t.title, reason: reason, score: score)
        }
        .sorted { $0.score != $1.score ? $0.score > $1.score : $0.title < $1.title }
    }
}

// MARK: - Recommendations

public enum ExamRecommendation: Sendable, Equatable {
    case examSoon(days: Int)
    case reviewDue(cards: Int)
    case practiceWeak(topics: [String])
    case makeCards(topics: Int)
    case takePracticeExam
    case retakePracticeExam(bestScore: Double)
    case readRevision
}

public enum ExamAdvice {
    /// What to do next, most useful first. Built from the same real data as the priorities.
    public static func recommendations(daysUntilExam: Int?, dueCards: Int, priorities: [TopicPriority],
                                       practiceExamsTaken: Int, bestPracticeScore: Double?, hasRevision: Bool) -> [ExamRecommendation] {
        var out: [ExamRecommendation] = []
        if let d = daysUntilExam, d >= 0, d <= 7 { out.append(.examSoon(days: d)) }
        if dueCards > 0 { out.append(.reviewDue(cards: dueCards)) }
        let weak = priorities.filter { if case .weak = $0.reason { true } else { false } }.prefix(3).map(\.title)
        if !weak.isEmpty { out.append(.practiceWeak(topics: Array(weak))) }
        let uncovered = priorities.filter { $0.reason == .noPractice }.count
        if uncovered > 0 { out.append(.makeCards(topics: uncovered)) }
        if hasRevision && practiceExamsTaken == 0 { out.append(.readRevision) }
        if practiceExamsTaken == 0 { out.append(.takePracticeExam) }
        else if let best = bestPracticeScore, best < 0.8 { out.append(.retakePracticeExam(bestScore: best)) }
        return out
    }
}
