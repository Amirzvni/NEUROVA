import Darwin
import Foundation
import Testing
@testable import ClaudeEngine

private func failure(of engine: ClaudeEngine, _ request: ClaudeRequest) async -> ClaudeFailure? {
    do { _ = try await engine.complete(request); return nil }
    catch let f as ClaudeFailure { return f }
    catch { return .invalidOutput("unexpected \(error)") }
}

@Suite(.timeLimit(.minutes(1))) struct ClaudeEngineProcessTests {
    @Test func successStreamsTextAndResult() async throws {
        let (engine, dir) = try FakeClaude.make(mode: "success")
        var events: [ClaudeEvent] = []
        for try await e in engine.run(FakeClaude.request(dir)) { events.append(e) }
        #expect(events.first == .started(model: "claude-opus-5-5"))
        #expect(events.contains(.text("سلام")))
        guard case .finished(let result) = events.last else { Issue.record("no finish"); return }
        #expect(result.text == "سلام")
        #expect(result.costUSD == 0.01)
    }

    @Test func contentIsSentOnStdinNotArgv() async throws {
        let (engine, dir) = try FakeClaude.make(mode: "success")
        _ = try await engine.complete(FakeClaude.request(dir))
        let stdin = try String(contentsOf: dir.appendingPathComponent("stdin.txt"), encoding: .utf8)
        let args = try String(contentsOf: dir.appendingPathComponent("args.txt"), encoding: .utf8)
        #expect(stdin.contains("\"type\":\"user\""))
        #expect(stdin.contains("\"media_type\":\"image\\/png\"") || stdin.contains("\"media_type\":\"image/png\""))
        #expect(!args.contains("hello"))
    }

    @Test func argumentsAreLockedDown() async throws {
        let (engine, dir) = try FakeClaude.make(mode: "success")
        _ = try await engine.complete(FakeClaude.request(dir))
        let args = try String(contentsOf: dir.appendingPathComponent("args.txt"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
        for required in ["-p", "--tools=", "--restricted", "--strict-mcp-config", "--setting-sources=",
                         "--permission-prompts=none", "--no-session-persistence", "--model=claude-opus-5-5",
                         "--input-format=stream-json", "--output-format=stream-json"] {
            #expect(args.contains(required), "missing \(required)")
        }
        for forbidden in ClaudeArguments.forbiddenTokens {
            #expect(!args.contains { $0.hasPrefix(forbidden) }, "found \(forbidden)")
        }
    }

    @Test func structuredOutputIsReturned() async throws {
        let (engine, dir) = try FakeClaude.make(mode: "schema")
        let schema = #"{"type":"object","properties":{"topic":{"type":"string"}}}"#
        let result = try await engine.complete(FakeClaude.request(dir, schema: schema))
        let obj = try JSONSerialization.jsonObject(with: try #require(result.structuredOutput)) as? [String: Any]
        #expect(obj?["topic"] as? String == "GDP")
    }

    @Test func missingStructuredOutputIsInvalid() async throws {
        let (engine, dir) = try FakeClaude.make(mode: "schema_missing")
        let f = await failure(of: engine, FakeClaude.request(dir, schema: #"{"type":"object"}"#))
        #expect(f == .invalidOutput("missing structured output"))
    }

    @Test func malformedStreamIsInvalidOutput() async throws {
        let (engine, dir) = try FakeClaude.make(mode: "malformed")
        #expect(await failure(of: engine, FakeClaude.request(dir)) == .invalidOutput("no result event"))
    }

    @Test func crashIsReportedWithStderr() async throws {
        let (engine, dir) = try FakeClaude.make(mode: "crash")
        guard case let .crashed(exit, tail)? = await failure(of: engine, FakeClaude.request(dir)) else {
            Issue.record("expected crash"); return
        }
        #expect(exit == .exited(3))
        #expect(tail.contains("segfault-ish"))
    }

    @Test func idleTimeoutKillsProcess() async throws {
        let (engine, dir) = try FakeClaude.make(mode: "hang")
        let start = Date()
        #expect(await failure(of: engine, FakeClaude.request(dir, idle: 1, total: 20)) == .timeout(idle: true))
        #expect(Date().timeIntervalSince(start) < 10)
    }

    @Test func totalTimeoutStopsChattyProcess() async throws {
        let (engine, dir) = try FakeClaude.make(mode: "chatty_forever")
        #expect(await failure(of: engine, FakeClaude.request(dir, idle: 5, total: 2)) == .timeout(idle: false))
    }

    @Test func resultIsKeptWhenProcessLingers() async throws {
        let (engine, dir) = try FakeClaude.make(mode: "hang_after_result")
        let result = try await engine.complete(FakeClaude.request(dir, idle: 20, total: 30))
        #expect(result.text == "done")
    }

    @Test func cancellationTerminatesWholeProcessGroup() async throws {
        let (engine, dir) = try FakeClaude.make(mode: "children")
        let task = Task { try await engine.complete(FakeClaude.request(dir)) }
        let pidFile = dir.appendingPathComponent("child.pid")
        for _ in 0..<50 where !FileManager.default.fileExists(atPath: pidFile.path) {
            try await Task.sleep(for: .milliseconds(100))
        }
        try await Task.sleep(for: .milliseconds(200))
        let childPID = try #require(Int32(String(contentsOf: pidFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        task.cancel()
        let outcome = await task.result
        guard case .failure(let error) = outcome else { Issue.record("expected cancellation"); return }
        #expect(error as? ClaudeFailure == .cancelled)
        try await Task.sleep(for: .milliseconds(300))
        #expect(kill(childPID, 0) != 0, "grandchild survived cancellation")
    }

    /// The registry the app uses on quit tracks a running process group and forgets it once reaped.
    @Test func liveProcessGroupsAreTrackedForQuit() async throws {
        let (engine, dir) = try FakeClaude.make(mode: "children")
        let task = Task { try await engine.complete(FakeClaude.request(dir)) }
        let pidFile = dir.appendingPathComponent("child.pid")
        for _ in 0..<50 where !FileManager.default.fileExists(atPath: pidFile.path) {
            try await Task.sleep(for: .milliseconds(100))
        }
        let childPID = try #require(Int32(String(contentsOf: pidFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        let group = getpgid(childPID)
        #expect(group > 0)
        #expect(Subprocess.liveGroups.withLock { $0.contains(group) })
        task.cancel()
        _ = await task.result
        #expect(!Subprocess.liveGroups.withLock { $0.contains(group) })
    }

    @Test func notLoggedInIsClassified() async throws {
        let (engine, dir) = try FakeClaude.make(mode: "notloggedin")
        #expect(await failure(of: engine, FakeClaude.request(dir)) == .notLoggedIn)
    }

    @Test func usageLimitIsClassifiedWithResetTime() async throws {
        let (engine, dir) = try FakeClaude.make(mode: "usagelimit")
        let f = await failure(of: engine, FakeClaude.request(dir))
        #expect(f == .usageLimited(resetsAt: Date(timeIntervalSince1970: 1_795_896_000)))
        #expect(f?.isRetryable == true)
    }

    @Test func unknownModelIsClassified() async throws {
        let (engine, dir) = try FakeClaude.make(mode: "badmodel")
        guard case .modelUnavailable? = await failure(of: engine, FakeClaude.request(dir)) else {
            Issue.record("expected modelUnavailable"); return
        }
    }

    @Test func offlineIsClassified() async throws {
        let (engine, dir) = try FakeClaude.make(mode: "offline")
        let f = await failure(of: engine, FakeClaude.request(dir))
        #expect(f == .offline)
        #expect(f?.isRetryable == true)
    }

    @Test func unexpectedToolsAbortTheRun() async throws {
        let (engine, dir) = try FakeClaude.make(mode: "tools")
        guard case .policyViolation? = await failure(of: engine, FakeClaude.request(dir)) else {
            Issue.record("expected policy violation"); return
        }
    }

    @Test func apiKeyFromEnvironmentIsStripped() async throws {
        setenv("ANTHROPIC_API_KEY", "sk-should-not-leak", 1)
        defer { unsetenv("ANTHROPIC_API_KEY") }
        let (engine, dir) = try FakeClaude.make(mode: "env")
        #expect(try await engine.complete(FakeClaude.request(dir)).text == "key=unset")
    }

    @Test func missingExecutableIsNotInstalled() async throws {
        let engine = ClaudeEngine(executable: URL(fileURLWithPath: "/nonexistent/claude"))
        let dir = FileManager.default.temporaryDirectory
        #expect(await failure(of: engine, FakeClaude.request(dir)) == .notInstalled)
    }

    @Test func authStatusAndVersion() async throws {
        let (engine, _) = try FakeClaude.make(mode: "success")
        let status = try await engine.authStatus()
        #expect(status.loggedIn)
        #expect(status.authMethod == "claude.ai")
        #expect(status.loginExpiresAt != nil)
        #expect(try await engine.version() == "9.9.9")

        let (loggedOut, _) = try FakeClaude.make(mode: "loggedout")
        #expect(try await loggedOut.authStatus().loggedIn == false)
    }

    @Test func probeReportsAvailability() async throws {
        let (ok, dir) = try FakeClaude.make(mode: "success")
        #expect(await ok.probeModel("claude-opus-5-5", workingDirectory: dir) == .success("claude-opus-5-5"))
        let (bad, dir2) = try FakeClaude.make(mode: "badmodel")
        guard case .failure(.modelUnavailable) = await bad.probeModel("claude-x", workingDirectory: dir2) else {
            Issue.record("expected unavailable"); return
        }
    }
}

@Suite struct ClaudeArgumentTests {
    @Test func rejectsInjectedModelIds() {
        for bad in ["--dangerously-skip-permissions", "opus --tools Bash", "", "Opus", "a;rm -rf", String(repeating: "a", count: 65)] {
            #expect(!ClaudeArguments.isValidModelId(bad), "\(bad)")
            #expect(throws: ClaudeFailure.self) { try ClaudeArguments.build(model: bad, systemPrompt: nil, jsonSchema: nil) }
        }
        for good in ["claude-opus-5-5", "opus", "sonnet[1m]", "claude-3.5-x"] {
            #expect(ClaudeArguments.isValidModelId(good), "\(good)")
        }
    }

    @Test func forbiddenFlagsCannotPassValidation() {
        for args in [["--dangerously-skip-permissions"], ["--permission-mode=bypassPermissions"],
                     ["--permission-mode", "bypassPermissions"], ["--allow-dangerously-skip-permissions"], ["--mcp-config=x"]] {
            #expect(throws: ClaudeFailure.self) { try ClaudeArguments.validate(args) }
        }
    }

    @Test func promptValuesCannotBecomeFlags() throws {
        let args = try ClaudeArguments.build(model: "opus", systemPrompt: "--dangerously-skip-permissions", jsonSchema: nil)
        #expect(args.contains("--system-prompt=--dangerously-skip-permissions"))
        #expect(!args.contains("--dangerously-skip-permissions"))
    }

    @Test func schemaMustBeJSONObject() {
        #expect(throws: ClaudeFailure.self) { try ClaudeArguments.build(model: "opus", systemPrompt: nil, jsonSchema: "nope") }
    }

    @Test func unsupportedImageTypeRejected() {
        #expect(throws: ClaudeFailure.self) { try ClaudeEngine.encodeUserMessage([.image(Data(), mediaType: "image/svg+xml")]) }
    }
}

@Suite struct ParserTests {
    @Test func toleratesUnknownAndMalformedLines() {
        #expect(StreamParser.parse("") == nil)
        #expect(StreamParser.parse("garbage") == .malformed)
        #expect(StreamParser.parse(#"{"type":"brand_new"}"#) == .other("brand_new"))
    }

    @Test func parsesRealCLIResultLine() {
        let line = #"{"duration_api_ms":4340,"is_error":true,"api_error_status":404,"api_error_type":"not_found_error","result":"There's an issue with the selected model","type":"result","duration_ms":2810}"#
        guard case .result(let r)? = StreamParser.parse(line) else { Issue.record("not a result"); return }
        #expect(r.isError); #expect(r.apiErrorStatus == 404); #expect(r.durationMs == 2810)
    }
}
