import Foundation

/// One parsed line of `--output-format stream-json`. Unknown types are tolerated (CLI drift).
enum StreamMessage: Sendable, Equatable {
    case initialized(model: String?, tools: [String], mcpServers: Int, version: String?)
    case assistantText(String)
    case rateLimit(RateLimitInfo)
    case result(ResultEvent)
    case other(String)
    case malformed
}

public struct RateLimitInfo: Sendable, Equatable {
    public var status: String
    public var resetsAt: Date?
    public var limitType: String?
    public var rejected: Bool { status == "rejected" }
}

struct ResultEvent: Sendable, Equatable {
    var isError: Bool
    var subtype: String?
    var text: String?
    var structuredOutput: Data?
    var apiErrorStatus: Int?
    var apiErrorType: String?
    var costUSD: Double?
    var durationMs: Int?
}

enum StreamParser {
    static func parse(_ line: String) -> StreamMessage? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String: Any],
              let type = obj["type"] as? String else { return .malformed }
        switch type {
        case "system" where (obj["subtype"] as? String) == "init":
            return .initialized(model: obj["model"] as? String,
                                tools: obj["tools"] as? [String] ?? [],
                                mcpServers: (obj["mcp_servers"] as? [Any])?.count ?? 0,
                                version: obj["claude_code_version"] as? String)
        case "assistant":
            let content = (obj["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            let text = content.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
            return text.isEmpty ? .other("assistant") : .assistantText(text)
        case "rate_limit_event":
            let info = obj["rate_limit_info"] as? [String: Any] ?? [:]
            let resets = (info["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            return .rateLimit(RateLimitInfo(status: info["status"] as? String ?? "unknown",
                                            resetsAt: resets, limitType: info["rateLimitType"] as? String))
        case "result":
            var structured: Data?
            if let so = obj["structured_output"], !(so is NSNull) {
                structured = try? JSONSerialization.data(withJSONObject: so, options: [.sortedKeys, .fragmentsAllowed])
            }
            return .result(ResultEvent(
                isError: obj["is_error"] as? Bool ?? false,
                subtype: obj["subtype"] as? String,
                text: obj["result"] as? String,
                structuredOutput: structured,
                apiErrorStatus: (obj["api_error_status"] as? NSNumber)?.intValue,
                apiErrorType: obj["api_error_type"] as? String,
                costUSD: (obj["total_cost_usd"] as? NSNumber)?.doubleValue,
                durationMs: (obj["duration_ms"] as? NSNumber)?.intValue))
        default:
            return .other(type)
        }
    }
}
