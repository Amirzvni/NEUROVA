import Foundation

public enum DocumentKind: String, Codable, Sendable, CaseIterable {
    case pdf, image, text
}

/// User-facing state of one import in the Inbox.
public enum ImportStatus: String, Codable, Sendable, CaseIterable {
    /// Waiting for the pipeline to pick it up.
    case queued
    /// Local processing: storing the original, rendering pages, finding content.
    case ingesting
    /// Same file was imported before; waiting for the user to decide.
    case duplicate
    /// CORTANA is suggesting a destination.
    case routing
    /// Waiting for the user to confirm campus/subject/lesson.
    case awaitingDestination = "awaiting_destination"
    /// CORTANA is transcribing (and double-checking math).
    case transcribing
    /// Claude Code is unavailable (offline, limit, logged out); work resumes automatically.
    case waitingForAI = "waiting_for_ai"
    /// Transcription done; the user must review flagged content and approve.
    case awaitingReview = "awaiting_review"
    case approved
    case failed
    case discarded

    /// Needs the user to do something.
    public var needsAttention: Bool {
        [.duplicate, .awaitingDestination, .awaitingReview, .failed].contains(self)
    }
    public var isActive: Bool { [.queued, .ingesting, .routing, .transcribing].contains(self) }
    public var isClosed: Bool { [.approved, .discarded].contains(self) }
}

/// A rectangle in normalized coordinates (0...1), origin top-left.
public struct NormalizedRect: Codable, Hashable, Sendable {
    public var x: Double, y: Double, w: Double, h: Double
    public init(x: Double, y: Double, w: Double, h: Double) { self.x = x; self.y = y; self.w = w; self.h = h }
    public static let full = NormalizedRect(x: 0, y: 0, w: 1, h: 1)

    public var isValid: Bool {
        [x, y, w, h].allSatisfy { $0.isFinite } && x >= -0.001 && y >= -0.001 && w > 0 && h > 0
            && x + w <= 1.001 && y + h <= 1.001
    }

    /// Maps a rect given relative to `self` (e.g. a block inside a segment) into the parent's space (the page).
    public func mapping(_ inner: NormalizedRect) -> NormalizedRect {
        NormalizedRect(x: x + inner.x * w, y: y + inner.y * h, w: inner.w * w, h: inner.h * h)
    }
}

public enum BlockType: String, Codable, Sendable, CaseIterable {
    case heading, paragraph, listItem = "list_item", definition, formula, example, table, diagram, annotation
}

public enum BlockLanguage: String, Codable, Sendable, CaseIterable {
    case fa, en, mixed, math
}

public enum UncertaintyKind: String, Codable, Sendable {
    /// Letters/words hard to read.
    case illegible
    /// A symbol, sign, digit or arrow that could be one of several things.
    case ambiguous
    /// Cut off at the tile edge — the neighbouring tile has it. Never shown as a flag.
    case cutOff = "cut_off"
}

/// One thing CORTANA isn't sure about inside a block.
public struct Uncertainty: Codable, Hashable, Sendable {
    public var fragment: String
    public var reason: String
    public var alternatives: [String]
    public var kind: UncertaintyKind?
    public init(fragment: String, reason: String, alternatives: [String] = [], kind: UncertaintyKind? = nil) {
        self.fragment = fragment; self.reason = reason; self.alternatives = alternatives; self.kind = kind
    }
}

/// A transcribed unit of lecture content, traceable to its place on the source page.
public struct ExtractedBlock: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var type: BlockType
    public var lang: BlockLanguage
    /// Markdown text; inline math as `$...$`.
    public var text: String
    /// Display math (LaTeX, no delimiters) for formula blocks.
    public var latex: String?
    /// Position inside the segment image (normalized).
    public var region: NormalizedRect?
    public var confidence: Double
    public var uncertainties: [Uncertainty]

    public init(id: String, type: BlockType, lang: BlockLanguage, text: String, latex: String? = nil,
                region: NormalizedRect? = nil, confidence: Double, uncertainties: [Uncertainty] = []) {
        self.id = id; self.type = type; self.lang = lang; self.text = text; self.latex = latex
        self.region = region; self.confidence = confidence; self.uncertainties = uncertainties
    }

    /// Blocks whose exact symbols matter: get an independent second reading.
    public var needsMathVerification: Bool {
        type == .formula || latex != nil || text.contains("$") || text.contains(where: \.isNumber)
    }
}

public enum FlagKind: String, Codable, Sendable, CaseIterable {
    /// The two independent readings of a formula disagree.
    case mathMismatch = "math_mismatch"
    /// The model marked part of the text as hard to read.
    case uncertainReading = "uncertain_reading"
    /// Overall low confidence for a block.
    case lowConfidence = "low_confidence"
    /// A segment could not be read at all.
    case unreadable
}

public enum FlagStatus: String, Codable, Sendable {
    case open, resolved, accepted
}

public enum DestinationChoice: Codable, Hashable, Sendable {
    case newLesson(subjectId: String, number: Int, title: String)
    case existingLesson(lessonId: String)
}

/// CORTANA's suggestion of where an import belongs. Ids are validated against the database.
public struct DestinationSuggestion: Codable, Hashable, Sendable {
    public var subjectId: String?
    public var newSubjectName: String?
    public var lessonNumber: Int?
    public var continuesLessonId: String?
    public var title: String
    public var confidence: Double
    public var reason: String
    public init(subjectId: String?, newSubjectName: String?, lessonNumber: Int?, continuesLessonId: String?,
                title: String, confidence: Double, reason: String) {
        self.subjectId = subjectId; self.newSubjectName = newSubjectName; self.lessonNumber = lessonNumber
        self.continuesLessonId = continuesLessonId; self.title = title; self.confidence = confidence; self.reason = reason
    }
}

// MARK: - Agent tasks (persistent work queue)

public enum AgentTaskStatus: String, Codable, Sendable, CaseIterable {
    case pending
    case inProgress = "in_progress"
    case completed
    /// Waiting for the user or for Claude Code to become available.
    case blocked
    case paused
}

public enum StepStatus: String, Codable, Sendable {
    case pending, inProgress = "in_progress", completed, failed
}
