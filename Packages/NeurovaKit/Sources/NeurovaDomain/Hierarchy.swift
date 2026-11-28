import Foundation

/// A learning space: a university, a language course, or personal learning.
public struct Campus: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var name: String
    public var icon: String
    public var color: String
    public var sortOrder: Int
    public var createdAt: Date
    public var updatedAt: Date
    public var trashedAt: Date?

    public init(
        id: String = UUID().uuidString, name: String, icon: String = "building.columns.fill",
        color: String = "blue", sortOrder: Int = 0, createdAt: Date = .now,
        updatedAt: Date = .now, trashedAt: Date? = nil
    ) {
        self.id = id; self.name = name; self.icon = icon; self.color = color
        self.sortOrder = sortOrder; self.createdAt = createdAt; self.updatedAt = updatedAt
        self.trashedAt = trashedAt
    }
}

/// A semester, term, or any learning period inside a campus.
public struct Term: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var campusId: String
    public var name: String
    public var startsOn: Date?
    public var endsOn: Date?
    public var sortOrder: Int
    public var archived: Bool
    public var createdAt: Date
    public var updatedAt: Date
    public var trashedAt: Date?

    public init(
        id: String = UUID().uuidString, campusId: String, name: String, startsOn: Date? = nil,
        endsOn: Date? = nil, sortOrder: Int = 0, archived: Bool = false,
        createdAt: Date = .now, updatedAt: Date = .now, trashedAt: Date? = nil
    ) {
        self.id = id; self.campusId = campusId; self.name = name; self.startsOn = startsOn
        self.endsOn = endsOn; self.sortOrder = sortOrder; self.archived = archived
        self.createdAt = createdAt; self.updatedAt = updatedAt; self.trashedAt = trashedAt
    }
}

/// A class or subject inside a term.
public struct Subject: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var termId: String
    public var name: String
    public var primaryLanguage: ContentLanguage
    public var color: String
    public var icon: String
    public var sortOrder: Int
    public var createdAt: Date
    public var updatedAt: Date
    public var trashedAt: Date?

    public init(
        id: String = UUID().uuidString, termId: String, name: String,
        primaryLanguage: ContentLanguage = .mixed, color: String = "teal", icon: String = "book.closed.fill",
        sortOrder: Int = 0, createdAt: Date = .now, updatedAt: Date = .now, trashedAt: Date? = nil
    ) {
        self.id = id; self.termId = termId; self.name = name; self.primaryLanguage = primaryLanguage
        self.color = color; self.icon = icon; self.sortOrder = sortOrder
        self.createdAt = createdAt; self.updatedAt = updatedAt; self.trashedAt = trashedAt
    }
}

public enum ContentLanguage: String, Codable, Sendable, CaseIterable {
    case persian = "fa", english = "en", mixed
}
