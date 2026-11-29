import Foundation

/// One learning event, as stored in `review_log` / `quiz_answer` (and used for weak topics).
public struct TopicEvent: Sendable, Equatable {
    public var topic: String
    public var at: Date
    /// 1 = remembered/right, 0 = forgotten/wrong.
    public var score: Double
    public init(topic: String, at: Date, score: Double) { self.topic = topic; self.at = at; self.score = score }
}

public struct WeakTopic: Sendable, Equatable, Identifiable {
    public var id: String { topic }
    public var topic: String
    /// Recency-weighted share of misses, 0...1.
    public var weakness: Double
    public var misses: Int
    public var attempts: Int
    public var lastMiss: Date?
}

/// Weak topics come only from real answers: card ratings and quiz answers, newer ones counting more.
public enum WeakTopics {
    public static let minimumAttempts = 3
    public static let threshold = 0.35
    public static let halfLifeDays = 14.0

    public static func compute(_ events: [TopicEvent], now: Date) -> [WeakTopic] {
        Dictionary(grouping: events, by: \.topic).compactMap { topic, list -> WeakTopic? in
            guard list.count >= minimumAttempts else { return nil }
            var weighted = 0.0, total = 0.0
            for e in list {
                let age = max(0, now.timeIntervalSince(e.at) / 86_400)
                let w = pow(0.5, age / halfLifeDays)
                weighted += w * (1 - e.score); total += w
            }
            let weakness = total > 0 ? weighted / total : 0
            guard weakness >= threshold else { return nil }
            let misses = list.filter { $0.score < 0.5 }
            return WeakTopic(topic: topic, weakness: weakness, misses: misses.count, attempts: list.count, lastMiss: misses.map(\.at).max())
        }
        .sorted { $0.weakness != $1.weakness ? $0.weakness > $1.weakness : $0.topic < $1.topic }
    }
}

/// Progress for a subject or a campus. Every number is computed from stored activity; nothing is estimated.
public struct ProgressStats: Sendable, Equatable {
    public var lessons = 0
    public var lessonsRead = 0
    public var cards = 0
    public var cardsNew = 0
    public var cardsDue = 0
    public var cardsMature = 0
    public var reviews7d = 0
    public var reviews30d = 0
    /// Share of mature-phase reviews (card was in Review state) not rated Again, last 30 days. Nil without data.
    public var retention30d: Double?
    public var quizAnswers30d = 0
    public var quizAccuracy30d: Double?
    /// Consecutive days with study activity, ending today (or yesterday if nothing yet today).
    public var streakDays = 0
    /// Activity count per local day for the last 30 days (oldest first).
    public var daily: [Int] = []
    public var weakTopics: [WeakTopic] = []
    public init() {}

    /// Streak from the set of local days that had activity.
    public static func streak(activeDays: Set<Date>, today: Date, calendar: Calendar) -> Int {
        let start = calendar.startOfDay(for: today)
        var day = activeDays.contains(start) ? start : calendar.date(byAdding: .day, value: -1, to: start) ?? start
        var count = 0
        while activeDays.contains(day) {
            count += 1
            guard let prev = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = prev
        }
        return count
    }
}
