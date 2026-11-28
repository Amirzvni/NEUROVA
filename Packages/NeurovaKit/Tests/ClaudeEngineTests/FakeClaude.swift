import Foundation
@testable import ClaudeEngine

/// A bash stand-in for the `claude` CLI, driven by FAKE_MODE. Emits stream-json shaped like CLI 2.1.332.
enum FakeClaude {
    static let script = #"""
    #!/bin/bash
    printf '%s\n' "$@" > "$FAKE_DIR/args.txt"
    if [ "$1" = "--version" ]; then echo "9.9.9 (Claude Code)"; exit 0; fi
    if [ "$1" = "auth" ]; then
      if [ "$FAKE_MODE" = "loggedout" ]; then echo '{"loggedIn": false}'; exit 1; fi
      echo '{"loggedIn": true, "authMethod": "claude.ai", "email": "x@y.z", "subscriptionType": "team", "loginExpiresAt": "2026-12-14T05:12:30.849Z"}'
      exit 0
    fi
    cat > "$FAKE_DIR/stdin.txt"
    init='{"type":"system","subtype":"init","model":"claude-opus-5-5","tools":[],"mcp_servers":[],"claude_code_version":"9.9.9"}'
    case "$FAKE_MODE" in
      success)
        echo "$init"
        echo '{"type":"assistant","message":{"content":[{"type":"text","text":"سلام"}]}}'
        echo '{"type":"future_event_type","x":1}'
        echo '{"type":"result","subtype":"success","is_error":false,"result":"سلام","total_cost_usd":0.01,"duration_ms":5}'
        ;;
      schema)
        echo '{"type":"system","subtype":"init","model":"claude-opus-5-5","tools":["StructuredOutput"],"mcp_servers":[]}'
        echo '{"type":"result","subtype":"success","is_error":false,"result":"","structured_output":{"topic":"GDP","confidence":0.9}}'
        ;;
      schema_missing)
        echo '{"type":"system","subtype":"init","model":"m","tools":["StructuredOutput"],"mcp_servers":[]}'
        echo '{"type":"result","subtype":"success","is_error":false,"result":"plain"}'
        ;;
      malformed)
        echo "not json at all"; echo '{"broken":'; exit 0 ;;
      crash)
        echo "$init"; echo "segfault-ish failure" >&2; exit 3 ;;
      hang)
        echo "$init"; sleep 30 ;;
      hang_after_result)
        echo "$init"
        echo '{"type":"result","subtype":"success","is_error":false,"result":"done"}'
        sleep 30 ;;
      chatty_forever)
        echo "$init"
        while true; do echo '{"type":"assistant","message":{"content":[{"type":"text","text":"."}]}}'; sleep 0.1; done ;;
      children)
        echo "$init"; sleep 60 & echo $! > "$FAKE_DIR/child.pid"; wait ;;
      notloggedin)
        echo '{"type":"result","subtype":"success","is_error":true,"api_error_status":401,"result":"Not logged in · Please run /login"}'; exit 1 ;;
      usagelimit)
        echo "$init"
        echo '{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","resetsAt":1795896000,"rateLimitType":"five_hour"}}'
        echo '{"type":"result","subtype":"success","is_error":true,"api_error_status":429,"result":"Claude usage limit reached"}'; exit 1 ;;
      badmodel)
        echo '{"type":"result","subtype":"success","is_error":true,"api_error_status":404,"api_error_type":"not_found_error","result":"There is an issue with the selected model"}'
        echo '[claude-code:unrecognized_model]' >&2; exit 1 ;;
      offline)
        echo "Error: getaddrinfo ENOTFOUND api.anthropic.com" >&2; exit 1 ;;
      tools)
        echo '{"type":"system","subtype":"init","model":"m","tools":["Bash","Write"],"mcp_servers":[]}'; sleep 30 ;;
      env)
        echo "$init"
        echo "{\"type\":\"result\",\"is_error\":false,\"result\":\"key=${ANTHROPIC_API_KEY:-unset}\"}" ;;
    esac
    """#

    /// Creates the fake executable in a fresh temp dir and returns an engine wired to it.
    static func make(mode: String, extraEnv: [String: String] = [:]) throws -> (ClaudeEngine, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fake-claude-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let exe = dir.appendingPathComponent("claude")
        try script.write(to: exe, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        var env = ["FAKE_MODE": mode, "FAKE_DIR": dir.path]
        env.merge(extraEnv) { $1 }
        let engine = ClaudeEngine(executable: exe, environmentOverrides: env, terminationGrace: 1, postResultGrace: 1)
        return (engine, dir)
    }

    static func request(_ dir: URL, schema: String? = nil, idle: TimeInterval = 20, total: TimeInterval = 30) -> ClaudeRequest {
        ClaudeRequest(model: "claude-opus-5-5", systemPrompt: "You are CORTANA.",
                      content: [.text("hello"), .image(Data([0x89, 0x50]), mediaType: "image/png")],
                      jsonSchema: schema, workingDirectory: dir.appendingPathComponent("job"),
                      idleTimeout: idle, totalTimeout: total)
    }
}
