import Foundation

/// Builds the only argument lists NEUROVA ever passes to `claude`.
/// Verified against Claude Code 2.1.332 (`claude --help`, 2026-11-28).
public enum ClaudeArguments {
    /// Flags and values that must never appear. Checked on every invocation.
    static let forbiddenTokens: [String] = [
        "--dangerously-skip-permissions", "--allow-dangerously-skip-permissions",
        "bypassPermissions", "--permission-mode", "--mcp-config", "--add-dir", "--plugin-dir",
        "--plugin-url", "--settings", "--chrome", "--agents",
    ]

    /// Model ids/aliases: lowercase letters, digits, `.`, `-`, and `[1m]`-style suffixes. Prevents argument injection.
    public static func isValidModelId(_ id: String) -> Bool {
        guard (1...64).contains(id.count), let first = id.unicodeScalars.first,
              ("a"..."z").contains(first) else { return false }
        return id.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("0"..."9").contains($0) || "-.[]".unicodeScalars.contains($0)
        }
    }

    /// Non-interactive, tool-less, isolated invocation. Input arrives on stdin as stream-json.
    /// Values use `--flag=value` so a value can never be parsed as another flag.
    static func build(model: String, systemPrompt: String?, jsonSchema: String?) throws -> [String] {
        guard isValidModelId(model) else { throw ClaudeFailure.invalidRequest("invalid model id") }
        var args = [
            "-p",
            "--input-format=stream-json",
            "--output-format=stream-json",
            "--verbose",
            "--model=\(model)",
            "--tools=",
            "--restricted",
            "--strict-mcp-config",
            "--setting-sources=",
            "--permission-prompts=none",
            "--no-session-persistence",
        ]
        if let systemPrompt { args.append("--system-prompt=\(systemPrompt)") }
        if let jsonSchema {
            guard let data = jsonSchema.data(using: .utf8),
                  (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else {
                throw ClaudeFailure.invalidRequest("json schema is not a JSON object")
            }
            args.append("--json-schema=\(jsonSchema)")
        }
        try validate(args)
        return args
    }

    /// Rejects any argument list containing a forbidden token as a flag.
    static func validate(_ args: [String]) throws {
        for arg in args {
            let flag = arg.split(separator: "=", maxSplits: 1).first.map(String.init) ?? arg
            if forbiddenTokens.contains(flag) || arg == "bypassPermissions" {
                throw ClaudeFailure.policyViolation("forbidden argument \(flag)")
            }
        }
    }
}
