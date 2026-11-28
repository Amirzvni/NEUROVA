import ClaudeEngine
import Foundation

/// What CORTANA needs from an AI engine: one structured (JSON-schema) answer.
/// Implemented by ClaudeEngine; tests use a fake.
public protocol StructuredAI: Sendable {
    func structured(model: String, system: String, content: [ContentPart], schema: String,
                    workingDirectory: URL, timeout: TimeInterval) async throws -> (json: Data, model: String?)
}

extension ClaudeEngine: StructuredAI {
    public func structured(model: String, system: String, content: [ContentPart], schema: String,
                           workingDirectory: URL, timeout: TimeInterval) async throws -> (json: Data, model: String?) {
        let request = ClaudeRequest(model: model, systemPrompt: system, content: content, jsonSchema: schema,
                                    workingDirectory: workingDirectory, idleTimeout: min(timeout, 240), totalTimeout: timeout)
        let result = try await complete(request)
        guard let json = result.structuredOutput else { throw ClaudeFailure.invalidOutput("missing structured output") }
        return (json, result.model)
    }
}
