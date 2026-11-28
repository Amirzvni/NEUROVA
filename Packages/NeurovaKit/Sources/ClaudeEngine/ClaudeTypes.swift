import Foundation

/// Every way a Claude Code task can fail. The UI turns these into plain-language messages.
public enum ClaudeFailure: Error, Sendable, Equatable {
    case notInstalled
    case notLoggedIn
    case usageLimited(resetsAt: Date?)
    case modelUnavailable(String)
    case offline
    case timeout(idle: Bool)
    case crashed(exit: ExitStatus, stderrTail: String)
    case invalidOutput(String)
    case cancelled
    case apiError(status: Int?, message: String)
    case policyViolation(String)
    case invalidRequest(String)

    /// True when the task should wait and try again later instead of failing permanently.
    public var isRetryable: Bool {
        switch self {
        case .usageLimited, .offline, .timeout, .crashed: return true
        case .apiError(let status, _): return status.map { $0 >= 500 || $0 == 429 } ?? true
        default: return false
        }
    }
}

public enum ContentPart: Sendable, Equatable {
    case text(String)
    case image(Data, mediaType: String)
}

public struct ClaudeRequest: Sendable {
    public var model: String
    public var systemPrompt: String?
    public var content: [ContentPart]
    /// JSON Schema (object) for structured output. When set, `ClaudeResult.structuredOutput` is required.
    public var jsonSchema: String?
    /// Per-task scratch directory. Claude has no file tools, but its cwd is still confined here.
    public var workingDirectory: URL
    public var idleTimeout: TimeInterval
    public var totalTimeout: TimeInterval

    public init(model: String, systemPrompt: String? = nil, content: [ContentPart], jsonSchema: String? = nil,
                workingDirectory: URL, idleTimeout: TimeInterval = 180, totalTimeout: TimeInterval = 900) {
        self.model = model; self.systemPrompt = systemPrompt; self.content = content
        self.jsonSchema = jsonSchema; self.workingDirectory = workingDirectory
        self.idleTimeout = idleTimeout; self.totalTimeout = totalTimeout
    }
}

public struct ClaudeResult: Sendable, Equatable {
    public var text: String
    public var structuredOutput: Data?
    public var model: String?
    public var costUSD: Double?
    public var durationMs: Int?
}

public enum ClaudeEvent: Sendable, Equatable {
    case started(model: String?)
    case text(String)
    case rateLimit(RateLimitInfo)
    case finished(ClaudeResult)
}

public struct ClaudeAuthStatus: Sendable, Equatable, Codable {
    public var loggedIn: Bool
    public var authMethod: String?
    public var subscriptionType: String?
    public var loginExpiresAt: Date?
}
