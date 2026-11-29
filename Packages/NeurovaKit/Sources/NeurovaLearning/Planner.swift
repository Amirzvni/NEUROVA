import Foundation

/// Study time the student says they have, per weekday (Calendar weekday: 1 = Sunday … 7 = Saturday).
/// Days not listed have no study time: the planner never assumes daily study.
public struct Availability: Codable, Sendable, Equatable {
    public var minutes: [Int: Int]
    public init(minutes: [Int: Int] = [:]) { self.minutes = minutes.filter { (1...7).contains($0.key) && $0.value > 0 } }
    public func minutes(on date: Date, calendar: Calendar) -> Int { minutes[calendar.component(.weekday, from: date)] ?? 0 }
    public var weeklyTotal: Int { minutes.values.reduce(0, +) }
}

public enum PlanItemKind: String, Codable, Sendable {
    case review, examStudy = "exam_study", practiceExam = "practice_exam", assignment, readLesson = "read_lesson"
}

/// Work with a deadline: an exam to study for or an assignment to finish.
public struct PlanDeadline: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case exam, assignment }
    public var id: String
    public var kind: Kind
    public var subjectId: String?
    public var title: String
    public var due: Date
    /// Total study minutes needed before the deadline.
    public var minutes: Int
    public init(id: String, kind: Kind, subjectId: String?, title: String, due: Date, minutes: Int) {
        self.id = id; self.kind = kind; self.subjectId = subjectId; self.title = title; self.due = due; self.minutes = minutes
    }
}

public struct PlanInput: Sendable {
    public var today: Date
    public var days: Int
    public var availability: Availability
    public var deadlines: [PlanDeadline]
    /// Expected review minutes per day offset and subject (from cards' due dates).
    public var reviews: [Int: [String: Int]]
    /// Lessons not read yet (filler when time is left): (subjectId, lessonId, title).
    public var unread: [(subjectId: String, lessonId: String, title: String)]
    public init(today: Date, days: Int, availability: Availability, deadlines: [PlanDeadline], reviews: [Int: [String: Int]] = [:],
                unread: [(subjectId: String, lessonId: String, title: String)] = []) {
        self.today = today; self.days = days; self.availability = availability; self.deadlines = deadlines
        self.reviews = reviews; self.unread = unread
    }
}

public struct PlannedItem: Sendable, Equatable {
    public var day: Int
    public var kind: PlanItemKind
    public var subjectId: String?
    public var refId: String?
    public var title: String
    public var minutes: Int
    /// Last day offset this item may sit on (for deadline-bound work).
    public var lastDay: Int?
}

public struct PlanShortfall: Codable, Sendable, Equatable {
    public var deadlineId: String
    public var title: String
    public var missingMinutes: Int
}

public struct PlanResult: Sendable, Equatable {
    public var items: [PlannedItem]
    public var capacity: [Int]            // minutes available per day offset
    public var shortfalls: [PlanShortfall]
    public func used(day: Int) -> Int { items.filter { $0.day == day }.reduce(0) { $0 + $1.minutes } }
}

/// A deterministic planner. Guarantees: a day never gets more minutes than the student declared for it, deadline work is
/// never placed on or after its deadline day (assignments: never after the due day), and time that doesn't fit is reported.
public enum StudyPlanner {
    public static let chunk = 30
    public static let minChunk = 15
    public static let practiceExamMinutes = 45

    public static func plan(_ input: PlanInput, calendar: Calendar) -> PlanResult {
        let start = calendar.startOfDay(for: input.today)
        let dates = (0..<max(0, input.days)).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
        var free = dates.map { input.availability.minutes(on: $0, calendar: calendar) }
        let capacity = free
        var items: [PlannedItem] = []
        var shortfalls: [PlanShortfall] = []

        func dayOffset(_ date: Date) -> Int {
            calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: date)).day ?? 0
        }
        func place(_ day: Int, _ kind: PlanItemKind, _ subject: String?, _ ref: String?, _ title: String, _ minutes: Int, _ last: Int?) {
            free[day] -= minutes
            if let i = items.lastIndex(where: { $0.day == day && $0.kind == kind && $0.refId == ref && $0.subjectId == subject }) {
                items[i].minutes += minutes          // merge consecutive chunks of the same work on one day
            } else {
                items.append(PlannedItem(day: day, kind: kind, subjectId: subject, refId: ref, title: title, minutes: minutes, lastDay: last))
            }
        }

        // 1. Reviews first: spaced repetition only works if due cards are seen on their day.
        for d in dates.indices {
            for (subject, minutes) in (input.reviews[d] ?? [:]).sorted(by: { $0.key < $1.key }) {
                let m = min(minutes, free[d])
                if m >= 5 { place(d, .review, subject, nil, "", m, d) }
            }
        }

        // 2. Deadlines, earliest first. Exams: spread study over the days before, practice exam on the last free day.
        //    Assignments: as early as possible, finished by the due day.
        for dl in input.deadlines.sorted(by: { $0.due != $1.due ? $0.due < $1.due : $0.id < $1.id }) {
            let dueDay = dayOffset(dl.due)
            let last = dl.kind == .exam ? dueDay - 1 : dueDay
            let upper = min(last, dates.count - 1)
            let window = upper >= 0 ? Array(0...upper) : []                 // exam today → no study day left
            guard !window.isEmpty, dueDay >= 0 else {
                if dueDay >= 0 { shortfalls.append(PlanShortfall(deadlineId: dl.id, title: dl.title, missingMinutes: dl.minutes)) }
                continue
            }
            var need = dl.minutes
            if dl.kind == .exam, need > 0 {
                let practice = min(practiceExamMinutes, need)
                if let d = window.reversed().first(where: { free[$0] >= practice }) {
                    place(d, .practiceExam, dl.subjectId, dl.id, dl.title, practice, last); need -= practice
                }
                // Round robin in chunks across the window: spaced study beats cramming.
                var progressed = true
                while need > 0 && progressed {
                    progressed = false
                    for d in window where need > 0 && free[d] >= minChunk {
                        let m = min(chunk, need, free[d])
                        guard m >= minChunk || m == need else { continue }
                        place(d, .examStudy, dl.subjectId, dl.id, dl.title, m, last); need -= m; progressed = true
                    }
                }
            } else {
                for d in window where need > 0 && free[d] >= minChunk {
                    let m = min(need, free[d], 120)
                    place(d, .assignment, dl.subjectId, dl.id, dl.title, m, last); need -= m
                }
                // A second pass for what didn't fit in 2-hour pieces.
                for d in window where need > 0 && free[d] >= minChunk {
                    let m = min(need, free[d])
                    place(d, .assignment, dl.subjectId, dl.id, dl.title, m, last); need -= m
                }
            }
            if need > 0 { shortfalls.append(PlanShortfall(deadlineId: dl.id, title: dl.title, missingMinutes: need)) }
        }

        // 3. Time left: read lessons not read yet, one per free slot.
        var unread = input.unread[...]
        for d in dates.indices {
            while free[d] >= chunk, let next = unread.first {
                unread = unread.dropFirst()
                place(d, .readLesson, next.subjectId, next.lessonId, next.title, chunk, nil)
            }
        }

        return PlanResult(items: items.sorted { ($0.day, kindOrder($0.kind)) < ($1.day, kindOrder($1.kind)) }, capacity: capacity, shortfalls: shortfalls)
    }

    static func kindOrder(_ k: PlanItemKind) -> Int {
        switch k { case .review: 0; case .assignment: 1; case .examStudy: 2; case .practiceExam: 3; case .readLesson: 4 }
    }
}
