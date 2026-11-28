import Foundation
import Testing
@testable import ClaudeEngine

/// Opt-in tests against the real installed Claude Code CLI. Run with NEUROVA_LIVE_CLAUDE=1.
/// They use only synthetic content, never personal notes.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NEUROVA_LIVE_CLAUDE"] == "1"), .timeLimit(.minutes(3)))
struct LiveClaudeTests {
    let engine: ClaudeEngine
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("neurova-live-\(UUID().uuidString)")

    init() throws {
        engine = ClaudeEngine(executable: try #require(ClaudeLocator.locate()))
    }

    @Test func liveAuthAndVersion() async throws {
        #expect(try await engine.authStatus().loggedIn)
        #expect(!(try await engine.version()).isEmpty)
    }

    @Test func liveStructuredOutputWithLockedDownArgs() async throws {
        let schema = #"{"type":"object","properties":{"answer":{"type":"integer"}},"required":["answer"],"additionalProperties":false}"#
        let result = try await engine.complete(ClaudeRequest(
            model: "claude-opus-5-5", systemPrompt: "You are a calculator.", content: [.text("2+3?")],
            jsonSchema: schema, workingDirectory: dir))
        let obj = try JSONSerialization.jsonObject(with: try #require(result.structuredOutput)) as? [String: Any]
        #expect(obj?["answer"] as? Int == 5)
    }

    @Test func liveUnknownModelIsReported() async throws {
        guard case .failure(.modelUnavailable) = await engine.probeModel("claude-nonexistent-9", workingDirectory: dir) else {
            Issue.record("expected modelUnavailable"); return
        }
    }
}
