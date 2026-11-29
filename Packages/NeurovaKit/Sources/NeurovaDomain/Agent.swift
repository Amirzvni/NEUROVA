import Foundation

// MARK: - Shifts

public enum ShiftStatus: String, Codable, Sendable {
    case active, ending, ended
    case endedWithErrors = "ended_with_errors"
    /// The app quit or crashed during the shift; closed on the next launch.
    case interrupted
}

/// A one-line view of a task, as recorded in briefings and shift reports.
public struct TaskLine: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var kind: String
    public var title: String
    public var status: AgentTaskStatus
    public var progress: Double
    public var nextAction: String?
    public var lastError: String?
    public var stepsDone: Int
    public init(id: String, kind: String, title: String, status: AgentTaskStatus, progress: Double,
                nextAction: String?, lastError: String?, stepsDone: Int) {
        self.id = id; self.kind = kind; self.title = title; self.status = status; self.progress = progress
        self.nextAction = nextAction; self.lastError = lastError; self.stepsDone = stepsDone
    }
}

/// What happened in a shift. Built from database facts only, so it can never claim unfinished work as done.
public struct ShiftReport: Codable, Sendable, Equatable {
    public var startedAt: Date
    public var endedAt: Date
    public var completed: [TaskLine]
    public var stepsCompleted: Int
    public var unfinished: [TaskLine]
    public var blockers: [TaskLine]
    /// Failed step attempts during the shift ("title — step").
    public var errors: [String]
    /// The student's decisions during the shift.
    public var approvedImports: [String]
    public var versionsSaved: Int
    public var flagsResolved: Int
    public var memoriesAdded: [String]
    /// A step had to be cancelled because it did not finish in time.
    public var forcedStop: Bool
    /// The shift was closed after a quit/crash, not by End Shift.
    public var interrupted: Bool

    public init(startedAt: Date, endedAt: Date, completed: [TaskLine] = [], stepsCompleted: Int = 0, unfinished: [TaskLine] = [],
                blockers: [TaskLine] = [], errors: [String] = [], approvedImports: [String] = [], versionsSaved: Int = 0,
                flagsResolved: Int = 0, memoriesAdded: [String] = [], forcedStop: Bool = false, interrupted: Bool = false) {
        self.startedAt = startedAt; self.endedAt = endedAt; self.completed = completed; self.stepsCompleted = stepsCompleted
        self.unfinished = unfinished; self.blockers = blockers; self.errors = errors; self.approvedImports = approvedImports
        self.versionsSaved = versionsSaved; self.flagsResolved = flagsResolved; self.memoriesAdded = memoriesAdded
        self.forcedStop = forcedStop; self.interrupted = interrupted
    }

    public var hadErrors: Bool { forcedStop || !errors.isEmpty }
}

public struct Shift: Sendable, Equatable, Identifiable {
    public var id: String
    public var startedAt: Date
    public var endedAt: Date?
    public var status: ShiftStatus
    public var report: ShiftReport?
    public init(id: String, startedAt: Date, endedAt: Date?, status: ShiftStatus, report: ShiftReport?) {
        self.id = id; self.startedAt = startedAt; self.endedAt = endedAt; self.status = status; self.report = report
    }
}

// MARK: - Next actions

/// Machine-readable "what happens next" for a task. The UI localizes these.
public enum NextAction: String, Sendable, CaseIterable {
    case chooseDestination = "user:destination"
    case confirmDuplicate = "user:duplicate"
    case retryAfterError = "user:retry"
    case pausedByUser = "user:paused"
    case resumeNextShift = "shift:resume"
    case retryLater = "retry:ai"
    case login = "ai:not-logged-in"
    case install = "ai:not-installed"
    case chooseModel = "ai:model"
    case noModel = "ai:no-model"

    /// Whether Start Shift may resume a task stopped with this action. User decisions are never skipped.
    public var resumesOnShiftStart: Bool {
        switch self {
        case .resumeNextShift, .retryLater, .login, .install, .chooseModel, .noModel: true
        case .chooseDestination, .confirmDuplicate, .retryAfterError, .pausedByUser: false
        }
    }

    public var needsUser: Bool { rawValue.hasPrefix("user:") }
}

// MARK: - Memory

public enum MemoryKind: String, Codable, Sendable, CaseIterable {
    case preference, fact, goal, decision, blocker
}

public enum MemorySource: String, Codable, Sendable {
    /// Typed by the student.
    case user
    /// Proposed by CORTANA in chat and approved by the student.
    case chat
    /// Recorded at the end of a shift.
    case shift
}

/// Something CORTANA keeps across shifts. Lives in NEUROVA's database, independent of any model or session.
public struct MemoryItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var kind: MemoryKind
    public var content: String
    public var source: MemorySource
    public var subjectId: String?
    public var createdAt: Date
    public var updatedAt: Date
    public init(id: String = UUID().uuidString, kind: MemoryKind, content: String, source: MemorySource,
                subjectId: String? = nil, createdAt: Date = .now, updatedAt: Date = .now) {
        self.id = id; self.kind = kind; self.content = content; self.source = source; self.subjectId = subjectId
        self.createdAt = createdAt; self.updatedAt = updatedAt
    }

    public static let maxLength = 300
}

// MARK: - Chat

public enum ChatScope: Hashable, Sendable {
    case lesson(String), subject(String), global

    public var kind: String {
        switch self { case .lesson: "lesson"; case .subject: "subject"; case .global: "global" }
    }
}

public enum ChatRole: String, Codable, Sendable { case user, cortana }

public enum ChatMessageStatus: String, Codable, Sendable { case pending, done, failed }

/// A citation the app has verified: it points at a real block of a real lesson.
public struct ChatCitation: Codable, Sendable, Hashable {
    public enum Layer: String, Codable, Sendable { case lecture, enrichment, note }
    public var lessonId: String
    public var blockId: String
    public var lessonNumber: Int
    public var lessonTitle: String
    public var layer: Layer
    public init(lessonId: String, blockId: String, lessonNumber: Int, lessonTitle: String, layer: Layer) {
        self.lessonId = lessonId; self.blockId = blockId; self.lessonNumber = lessonNumber; self.lessonTitle = lessonTitle; self.layer = layer
    }
}

/// One part of CORTANA's answer: either backed by the student's notes (citations) or marked as outside them.
public struct ChatSegment: Codable, Sendable, Equatable {
    public var text: String
    public var citations: [ChatCitation]
    public var outsideNotes: Bool
    public init(text: String, citations: [ChatCitation], outsideNotes: Bool) {
        self.text = text; self.citations = citations; self.outsideNotes = outsideNotes
    }
}

/// CORTANA suggests remembering something; nothing is saved until the student agrees.
public struct MemoryProposal: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable { case proposed, saved, dismissed }
    public var kind: MemoryKind
    public var content: String
    public var state: State
    public init(kind: MemoryKind, content: String, state: State = .proposed) { self.kind = kind; self.content = content; self.state = state }
}

public struct ChatMessage: Sendable, Equatable, Identifiable {
    public var id: String
    public var threadId: String
    public var role: ChatRole
    /// The student's text, or CORTANA's answer as plain text.
    public var text: String
    public var segments: [ChatSegment]
    public var proposals: [MemoryProposal]
    public var status: ChatMessageStatus
    /// A failure code (see `ChatFailure`), never raw model or process output.
    public var error: String?
    public var model: String?
    public var createdAt: Date
    public init(id: String, threadId: String, role: ChatRole, text: String, segments: [ChatSegment] = [], proposals: [MemoryProposal] = [],
                status: ChatMessageStatus, error: String? = nil, model: String? = nil, createdAt: Date) {
        self.id = id; self.threadId = threadId; self.role = role; self.text = text; self.segments = segments
        self.proposals = proposals; self.status = status; self.error = error; self.model = model; self.createdAt = createdAt
    }
}

public struct ChatThread: Sendable, Equatable, Identifiable {
    public var id: String
    public var scope: ChatScope
    public var createdAt: Date
    public var updatedAt: Date
    public var archivedAt: Date?
    public init(id: String, scope: ChatScope, createdAt: Date, updatedAt: Date, archivedAt: Date?) {
        self.id = id; self.scope = scope; self.createdAt = createdAt; self.updatedAt = updatedAt; self.archivedAt = archivedAt
    }
}

/// Why a chat answer failed, as a stable code the UI can explain.
public enum ChatFailure: String, Sendable {
    case notInstalled = "not-installed", notLoggedIn = "not-logged-in", usageLimited = "usage-limited", model = "model"
    case offline, timeout, invalid, cancelled, interrupted, other
}

public extension PersianText {
    /// The language a reply should use: the script the student wrote in (Persian if their message contains Persian letters).
    static func replyLanguage(for message: String) -> ResolvedLanguage {
        let letters = message.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        let persian = letters.filter { (0x0600...0x06FF).contains($0.value) || (0xFB50...0xFEFF).contains($0.value) }.count
        if persian == 0 { return .english }
        // Mostly-Latin messages with a stray Persian word stay English; otherwise Persian.
        return Double(persian) / Double(max(1, letters.count)) >= 0.3 ? .persian : .english
    }
}
