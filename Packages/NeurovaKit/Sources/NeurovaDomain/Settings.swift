import Foundation

/// The UI language. `.system` follows macOS preferences (falls back to English).
public enum AppLanguage: String, Codable, Sendable, CaseIterable {
    case system, english = "en", persian = "fa"

    /// Resolves to a concrete language code ("en" or "fa").
    public func resolved(preferred: [String] = Locale.preferredLanguages) -> ResolvedLanguage {
        switch self {
        case .english: return .english
        case .persian: return .persian
        case .system:
            for code in preferred {
                if code.hasPrefix("fa") { return .persian }
                if code.hasPrefix("en") { return .english }
            }
            return .english
        }
    }
}

public enum ResolvedLanguage: String, Sendable {
    case english = "en", persian = "fa"
    public var isRightToLeft: Bool { self == .persian }
}

public enum AppAppearance: String, Codable, Sendable, CaseIterable {
    case system, light, dark
}

/// Claude model choices offered in Settings. Availability is never assumed:
/// every choice must pass a live probe before it is used.
public enum ModelCatalog {
    /// The preferred default requested by the user.
    public static let preferredDefault = "claude-opus-5-5"

    public static let suggestions: [String] = [
        "claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5", "claude-fable-5-2",
        "opus", "sonnet", "haiku", "fable",
    ]
}

/// Typed setting keys stored in the `setting` table.
public enum SettingKey: String, Sendable {
    case language, appearance, selectedModel, claudeBinaryOverride, modelValidations, lastBackupAt, readerPreferences
    /// Start a CORTANA shift automatically when NEUROVA opens.
    case autoStartShift
}

/// Cached result of a model availability probe.
public struct ModelValidation: Codable, Sendable, Hashable {
    public var modelId: String
    public var available: Bool
    public var message: String?
    public var checkedAt: Date
    public init(modelId: String, available: Bool, message: String?, checkedAt: Date) {
        self.modelId = modelId; self.available = available; self.message = message; self.checkedAt = checkedAt
    }
    public func isFresh(now: Date = .now, ttl: TimeInterval = 24 * 3600) -> Bool {
        now.timeIntervalSince(checkedAt) < ttl
    }
}
