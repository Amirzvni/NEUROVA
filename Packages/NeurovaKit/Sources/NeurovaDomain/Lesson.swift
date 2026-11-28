import Foundation

public enum LessonStatus: String, Codable, Sendable, CaseIterable {
    /// Created but has no reviewed content yet.
    case draft
    /// Generated content waiting for the user's review.
    case inReview = "in_review"
    /// Reviewed and part of the subject's library.
    case published
}

/// One lecture/session of a subject. Content (versions, sources) is attached in later phases.
public struct Lesson: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var subjectId: String
    public var number: Int
    public var title: String
    public var lectureDate: Date?
    public var status: LessonStatus
    public var createdAt: Date
    public var updatedAt: Date
    public var trashedAt: Date?

    public init(
        id: String = UUID().uuidString, subjectId: String, number: Int, title: String,
        lectureDate: Date? = nil, status: LessonStatus = .draft, createdAt: Date = .now,
        updatedAt: Date = .now, trashedAt: Date? = nil
    ) {
        self.id = id; self.subjectId = subjectId; self.number = number; self.title = title
        self.lectureDate = lectureDate; self.status = status; self.createdAt = createdAt
        self.updatedAt = updatedAt; self.trashedAt = trashedAt
    }
}

public enum CalendarItemKind: String, Codable, Sendable, CaseIterable {
    case exam, assignment, goal, event
}

/// A dated academic event. Phase 2 uses it for exam dates; the planner (Phase 8) builds on it.
/// Never mirrored to the system calendar without explicit per-action approval.
public struct CalendarItem: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var subjectId: String?
    public var kind: CalendarItemKind
    public var title: String
    public var dueAt: Date
    public var notes: String
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString, subjectId: String?, kind: CalendarItemKind = .exam,
        title: String, dueAt: Date, notes: String = "", createdAt: Date = .now, updatedAt: Date = .now
    ) {
        self.id = id; self.subjectId = subjectId; self.kind = kind; self.title = title
        self.dueAt = dueAt; self.notes = notes; self.createdAt = createdAt; self.updatedAt = updatedAt
    }
}

// MARK: - Validation

public enum ValidationError: Error, Equatable, Sendable {
    case emptyName
    case nameTooLong(max: Int)
    case endBeforeStart
    case invalidLessonNumber
}

public enum Validation {
    public static let maxNameLength = 120

    /// Trims whitespace and checks length. Returns the cleaned name.
    public static func name(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ValidationError.emptyName }
        guard trimmed.count <= maxNameLength else { throw ValidationError.nameTooLong(max: maxNameLength) }
        return trimmed
    }

    public static func dateRange(_ start: Date?, _ end: Date?) throws {
        if let start, let end, end < start { throw ValidationError.endBeforeStart }
    }

    public static func lessonNumber(_ n: Int) throws {
        guard (1...999).contains(n) else { throw ValidationError.invalidLessonNumber }
    }
}

// MARK: - Lesson numbering & ordering

public enum LessonNumbering {
    /// Suggests the next lesson number: one more than the highest existing number.
    /// Gaps are kept (a missing session 3 doesn't mean the next lecture is 3).
    public static func suggestNext(existing: [Int]) -> Int {
        (existing.max() ?? 0) + 1
    }

    /// Numbers that appear more than once (shown as a warning; never auto-fixed).
    public static func duplicates(in numbers: [Int]) -> Set<Int> {
        var seen = Set<Int>(), dupes = Set<Int>()
        for n in numbers where !seen.insert(n).inserted { dupes.insert(n) }
        return dupes
    }

    /// Chronological library order: number, then lecture date, then creation time.
    public static func sorted(_ lessons: [Lesson]) -> [Lesson] {
        lessons.sorted { a, b in
            if a.number != b.number { return a.number < b.number }
            switch (a.lectureDate, b.lectureDate) {
            case let (x?, y?) where x != y: return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a.createdAt < b.createdAt
            }
        }
    }

    /// Numbers for an explicit user reorder: lessons get 1...n in the given order.
    public static func renumbered(_ ordered: [Lesson]) -> [Lesson] {
        ordered.enumerated().map { i, lesson in
            var l = lesson; l.number = i + 1; return l
        }
    }
}
