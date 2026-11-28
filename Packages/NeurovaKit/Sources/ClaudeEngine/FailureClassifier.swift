import Foundation

/// Maps raw process outcomes to `ClaudeFailure`. Pure and unit-tested.
enum FailureClassifier {
    static func classify(result: ResultEvent?, exit: ExitStatus, stderr: String,
                         rateLimit: RateLimitInfo?) -> ClaudeFailure? {
        if let result, !result.isError { return nil }

        let text = ((result?.text ?? "") + "\n" + stderr).lowercased()
        let status = result?.apiErrorStatus
        let type = result?.apiErrorType?.lowercased() ?? ""

        if status == 404 || type == "not_found_error" || text.contains("unrecognized_model")
            || text.contains("issue with the selected model") {
            return .modelUnavailable(result?.text ?? "model not available")
        }
        if status == 401 || status == 403 || type == "authentication_error" || type == "permission_error"
            || text.contains("not logged in") || text.contains("please run /login") || text.contains("invalid api key")
            || text.contains("oauth token has expired") {
            return .notLoggedIn
        }
        if status == 429 || type == "rate_limit_error" || rateLimit?.rejected == true
            || text.contains("usage limit") || text.contains("limit reached") {
            return .usageLimited(resetsAt: rateLimit?.resetsAt)
        }
        if ["enotfound", "econnrefused", "econnreset", "etimedout", "getaddrinfo", "fetch failed",
            "network is unreachable", "unable to connect"].contains(where: text.contains) {
            return .offline
        }
        if let result {
            return .apiError(status: status, message: String((result.text ?? "unknown error").prefix(500)))
        }
        if exit.isSuccess { return .invalidOutput("no result event") }
        return .crashed(exit: exit, stderrTail: String(stderr.suffix(2000)))
    }
}
