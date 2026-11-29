import Foundation
import Synchronization

/// The process layer between NEUROVA and the `claude` CLI.
/// Owns spawning, streaming, timeouts, cancellation, and failure classification. No UI code.
public struct ClaudeEngine: Sendable {
    public let executable: URL
    /// Extra environment for the child (tests use this to drive the fake CLI).
    let environmentOverrides: [String: String]
    /// Time between SIGTERM and SIGKILL.
    let terminationGrace: TimeInterval
    /// How long a process may linger after emitting its final result.
    let postResultGrace: TimeInterval

    /// Stops every running `claude` process this app started (whole process groups). For app quit.
    @discardableResult
    public static func terminateAllRunning() -> Int { Subprocess.terminateAll() }

    public init(executable: URL, environmentOverrides: [String: String] = [:],
                terminationGrace: TimeInterval = 5, postResultGrace: TimeInterval = 10) {
        self.executable = executable
        self.environmentOverrides = environmentOverrides
        self.terminationGrace = terminationGrace
        self.postResultGrace = postResultGrace
    }

    /// Variables removed so Claude Code always uses the user's own Claude account login,
    /// never a stray API key or alternate provider config from the environment.
    static let strippedEnvironment: Set<String> = [
        "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL", "CLAUDE_CODE_USE_BEDROCK",
        "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY", "CLAUDE_CONFIG_DIR_OVERRIDE",
    ]

    func childEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment.filter { !Self.strippedEnvironment.contains($0.key) }
        let dir = executable.deletingLastPathComponent().path
        let path = [dir, "/usr/local/bin", "/opt/homebrew/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        env["PATH"] = path.joined(separator: ":")
        env["NO_COLOR"] = "1"
        env.merge(environmentOverrides) { $1 }
        return env
    }

    // MARK: Task execution

    /// Runs one request. Events stream as they arrive; the stream ends with `.finished` or throws `ClaudeFailure`.
    /// Cancelling the consuming task terminates the process group.
    public func run(_ request: ClaudeRequest) -> AsyncThrowingStream<ClaudeEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let result = try await execute(request) { continuation.yield($0) }
                    continuation.yield(.finished(result))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Runs a request to completion and returns the final result.
    public func complete(_ request: ClaudeRequest) async throws -> ClaudeResult {
        try await execute(request) { _ in }
    }

    private final class RunState: Sendable {
        struct Values {
            var lastActivity = Date()
            var timedOut: Bool?          // nil = no timeout; true = idle; false = total
            var cancelled = false
            var policyViolation: String?
            var result: ResultEvent?
            var rateLimit: RateLimitInfo?
            var model: String?
            var text = ""
        }
        let values = Mutex(Values())
    }

    private func execute(_ request: ClaudeRequest, emit: @escaping @Sendable (ClaudeEvent) -> Void) async throws -> ClaudeResult {
        try Task.checkCancellation()
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw ClaudeFailure.notInstalled }
        let args = try ClaudeArguments.build(model: request.model, systemPrompt: request.systemPrompt,
                                             jsonSchema: request.jsonSchema)
        try FileManager.default.createDirectory(at: request.workingDirectory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let input = try Self.encodeUserMessage(request.content)

        let process: Subprocess
        do {
            process = try Subprocess.spawn(executable: executable.path, arguments: args,
                                           environment: childEnvironment(),
                                           workingDirectory: request.workingDirectory.path)
        } catch {
            throw ClaudeFailure.notInstalled
        }

        let state = RunState()
        let grace = terminationGrace
        let lines = process.stdoutLines()
        async let stderrText = process.stderrTail()
        process.writeStdinAndClose(input)

        let started = Date()
        let watchdog = Task.detached {
            while !Task.isCancelled, !process.hasExited {
                try? await Task.sleep(for: .milliseconds(200))
                let now = Date()
                let fire: Bool? = state.values.withLock { v in
                    guard v.timedOut == nil else { return nil }
                    if now.timeIntervalSince(v.lastActivity) > request.idleTimeout { v.timedOut = true; return true }
                    if now.timeIntervalSince(started) > request.totalTimeout { v.timedOut = false; return false }
                    return nil
                }
                if fire != nil { process.terminate(grace: grace); return }
            }
        }

        let expectsSchema = request.jsonSchema != nil
        let postResultGrace = self.postResultGrace
        await withTaskCancellationHandler {
            for await line in lines {
                state.values.withLock { $0.lastActivity = Date() }
                guard let message = StreamParser.parse(line) else { continue }
                switch message {
                case let .initialized(model, tools, mcpServers, _):
                    let allowed: Set<String> = expectsSchema ? ["StructuredOutput"] : []
                    if !Set(tools).isSubset(of: allowed) || mcpServers > 0 {
                        state.values.withLock { $0.policyViolation = "unexpected tools: \(tools.joined(separator: ","))" }
                        process.terminate(grace: grace)
                    } else {
                        state.values.withLock { $0.model = model }
                        emit(.started(model: model))
                    }
                case .assistantText(let text):
                    state.values.withLock { $0.text += text }
                    emit(.text(text))
                case .rateLimit(let info):
                    state.values.withLock { $0.rateLimit = info }
                    emit(.rateLimit(info))
                case .result(let result):
                    state.values.withLock { $0.result = result }
                    DispatchQueue.global().asyncAfter(deadline: .now() + postResultGrace) {
                        process.terminate(grace: grace)
                    }
                case .other, .malformed:
                    break
                }
            }
        } onCancel: {
            state.values.withLock { $0.cancelled = true }
            process.terminate(grace: grace)
        }

        let exit = await process.waitForExit()
        watchdog.cancel()
        let stderr = await stderrText
        let v = state.values.withLock { $0 }

        if v.cancelled { throw ClaudeFailure.cancelled }
        if let violation = v.policyViolation { throw ClaudeFailure.policyViolation(violation) }
        if v.result == nil, let idle = v.timedOut { throw ClaudeFailure.timeout(idle: idle) }
        if let failure = FailureClassifier.classify(result: v.result, exit: exit, stderr: stderr, rateLimit: v.rateLimit) {
            throw failure
        }
        guard let result = v.result else { throw ClaudeFailure.invalidOutput("no result event") }
        if expectsSchema, result.structuredOutput == nil {
            throw ClaudeFailure.invalidOutput("missing structured output")
        }
        return ClaudeResult(text: result.text ?? v.text, structuredOutput: result.structuredOutput,
                            model: v.model, costUSD: result.costUSD, durationMs: result.durationMs)
    }

    /// One stream-json user message. Document content is only ever sent here (stdin), never in argv.
    static func encodeUserMessage(_ parts: [ContentPart]) throws -> Data {
        guard !parts.isEmpty else { throw ClaudeFailure.invalidRequest("empty content") }
        let content: [[String: Any]] = parts.map {
            switch $0 {
            case .text(let s): return ["type": "text", "text": s]
            case let .image(data, mediaType):
                return ["type": "image", "source": ["type": "base64", "media_type": mediaType,
                                                    "data": data.base64EncodedString()]]
            }
        }
        for case let .image(_, type) in parts where !["image/png", "image/jpeg", "image/gif", "image/webp"].contains(type) {
            throw ClaudeFailure.invalidRequest("unsupported image type")
        }
        let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]]
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(0x0A)
        return data
    }

    // MARK: Status

    /// Runs a short non-AI subcommand (`--version`, `auth status`) and returns stdout.
    func runUtility(_ arguments: [String], timeout: TimeInterval = 20) async throws -> (ExitStatus, String) {
        try ClaudeArguments.validate(arguments)
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw ClaudeFailure.notInstalled }
        let tmp = FileManager.default.temporaryDirectory
        let process: Subprocess
        do {
            process = try Subprocess.spawn(executable: executable.path, arguments: arguments,
                                           environment: childEnvironment(), workingDirectory: tmp.path)
        } catch { throw ClaudeFailure.notInstalled }
        process.writeStdinAndClose(Data())
        async let err = process.stderrTail()
        let timer = Task.detached { [grace = terminationGrace] in
            try? await Task.sleep(for: .seconds(timeout))
            if !Task.isCancelled { process.terminate(grace: grace) }
        }
        var out = ""
        for await line in process.stdoutLines(maxLineBytes: 1 << 20) { out += line + "\n" }
        let exit = await process.waitForExit()
        timer.cancel()
        _ = await err
        return (exit, out)
    }

    /// `claude --version`, e.g. "2.1.332".
    public func version() async throws -> String {
        let (_, out) = try await runUtility(["--version"])
        guard let v = out.split(whereSeparator: \.isWhitespace).first else {
            throw ClaudeFailure.invalidOutput("empty version")
        }
        return String(v)
    }

    /// Parses `claude auth status` (JSON). Only non-identifying fields are read.
    public func authStatus() async throws -> ClaudeAuthStatus {
        let (_, out) = try await runUtility(["auth", "status"])
        guard let start = out.firstIndex(of: "{"), let end = out.lastIndex(of: "}"),
              let obj = (try? JSONSerialization.jsonObject(with: Data(out[start...end].utf8))) as? [String: Any] else {
            throw ClaudeFailure.invalidOutput("unreadable auth status")
        }
        let expires = (obj["loginExpiresAt"] as? String).flatMap { s -> Date? in
            let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
        }
        return ClaudeAuthStatus(loggedIn: obj["loggedIn"] as? Bool ?? false,
                                authMethod: obj["authMethod"] as? String,
                                subscriptionType: obj["subscriptionType"] as? String,
                                loginExpiresAt: expires)
    }

    /// Validates a model by asking for a trivial reply. Never assumes a model exists.
    public func probeModel(_ model: String, workingDirectory: URL) async -> Result<String?, ClaudeFailure> {
        let request = ClaudeRequest(model: model, systemPrompt: "Reply with exactly: OK",
                                    content: [.text("OK?")], workingDirectory: workingDirectory,
                                    idleTimeout: 60, totalTimeout: 90)
        do {
            let result = try await complete(request)
            return .success(result.model)
        } catch let failure as ClaudeFailure {
            return .failure(failure)
        } catch {
            return .failure(.invalidOutput(String(describing: error)))
        }
    }
}
