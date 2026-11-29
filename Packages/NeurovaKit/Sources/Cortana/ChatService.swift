import ClaudeEngine
import Foundation
import NeurovaDomain
import NeurovaStore
import os

/// Validates CORTANA's chat answer. Citations must point at notes that were actually provided; a claim of
/// support that can't be verified is relabeled "outside your notes".
public enum ChatOutput {
    public static func decode(_ data: Data, citations: [String: ChatCitation]) throws -> (segments: [ChatSegment], proposals: [MemoryProposal]) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw OutputError.malformed("not an object") }
        guard Set(root.keys).isSubset(of: ["segments", "remember"]) else { throw OutputError.malformed("unexpected fields") }
        guard let rawSegments = root["segments"] as? [[String: Any]], !rawSegments.isEmpty, rawSegments.count <= 12 else {
            throw OutputError.malformed("segments")
        }
        var segments: [ChatSegment] = []
        for raw in rawSegments {
            guard Set(raw.keys).isSubset(of: ["text", "cites", "outside"]), let text = raw["text"] as? String else {
                throw OutputError.malformed("segment")
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            guard trimmed.count <= 4000 else { throw OutputError.malformed("segment too long") }
            let keys = (raw["cites"] as? [String]) ?? []
            var seen = Set<ChatCitation>()
            let valid = keys.compactMap { citations[$0.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))] }.filter { seen.insert($0).inserted }
            let claimedOutside = (raw["outside"] as? Bool) ?? true
            // Claimed support that doesn't exist → outside. Marked outside → never shown with note citations.
            let outside = claimedOutside || (!keys.isEmpty && valid.isEmpty)
            segments.append(ChatSegment(text: PersianText.normalize(trimmed), citations: outside ? [] : valid, outsideNotes: outside))
        }
        guard !segments.isEmpty else { throw OutputError.malformed("empty reply") }
        var proposals: [MemoryProposal] = []
        for raw in ((root["remember"] as? [[String: Any]]) ?? []).prefix(2) {
            guard let kind = (raw["kind"] as? String).flatMap(MemoryKind.init(rawValue:)), [.preference, .fact, .goal].contains(kind),
                  let content = (raw["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  (1...200).contains(content.count) else { continue }
            proposals.append(MemoryProposal(kind: kind, content: PersianText.normalize(content)))
        }
        return (segments, proposals)
    }
}

/// Answers chat messages. Each answer is one locked-down Claude Code call (no tools, notes as data),
/// and the exchange is persisted before the call so nothing the student wrote is ever lost.
public actor ChatService {
    private static let log = Logger(subsystem: "app.neurova", category: "chat")

    let database: AppDatabase
    let ai: any StructuredAI
    let modelProvider: @Sendable () async -> String?
    let jobsRoot: URL
    let clock: @Sendable () -> Date
    private var inflight: [String: Task<Void, Never>] = [:]

    public static let historyMessages = 10
    public static let historyBudget = 6_000

    public init(database: AppDatabase, ai: any StructuredAI, jobsRoot: URL,
                modelProvider: @escaping @Sendable () async -> String?, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.database = database; self.ai = ai; self.jobsRoot = jobsRoot; self.modelProvider = modelProvider; self.clock = clock
    }

    var chats: ChatRepository { ChatRepository(database) }

    /// Saves the student's message and starts the answer. Returns the pending reply's id.
    @discardableResult
    public func send(_ text: String, scope: ChatScope) throws -> String {
        let thread = try chats.thread(for: scope, now: clock())
        let (_, reply) = try chats.addExchange(threadId: thread.id, text: text, now: clock())
        start(replyId: reply.id, scope: scope)
        return reply.id
    }

    public func retry(_ replyId: String, scope: ChatScope) throws {
        guard inflight[replyId] == nil else { return }
        try chats.markPending(replyId)
        start(replyId: replyId, scope: scope)
    }

    public func cancel(_ replyId: String) {
        inflight[replyId]?.cancel()
    }

    public var busy: Bool { !inflight.isEmpty }

    /// Waits for an answer to finish (tests and tools).
    public func wait(_ replyId: String) async { await inflight[replyId]?.value }

    private func start(replyId: String, scope: ChatScope) {
        inflight[replyId] = Task { [weak self] in
            await self?.answer(replyId: replyId, scope: scope)
            await self?.finished(replyId)
        }
    }

    private func finished(_ id: String) { inflight[id] = nil }

    func answer(replyId: String, scope: ChatScope) async {
        let chats = self.chats
        do {
            guard let reply = try chats.message(replyId) else { return }
            let all = try chats.messages(reply.threadId)
            guard let idx = all.firstIndex(where: { $0.id == replyId }),
                  let question = all[..<idx].last(where: { $0.role == .user }) else {
                try chats.fail(replyId, .other); return
            }
            let history = Array(all[..<idx].dropLast().filter { $0.status == .done }.suffix(Self.historyMessages))
            let memory = try AgentRepository(database).memories()
            let scopeSubject = try subjectId(of: scope)
            let context = try ChatContextBuilder.build(database: database, scope: scope,
                                                       query: question.text + " " + (history.last(where: { $0.role == .user })?.text ?? ""))
            guard let model = await modelProvider() else { try chats.fail(replyId, .model); return }
            let content = Self.prompt(question: question.text, history: history, memory: memory.filter { $0.subjectId == nil || $0.subjectId == scopeSubject },
                                      context: context, scope: scope)
            let dir = jobsRoot.appendingPathComponent("chat-\(replyId)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            var lastError: Error?
            for _ in 0..<2 {                       // one retry for malformed output
                do {
                    let out = try await ai.structured(model: model, system: Persona.chatSystem, content: [.text(content)],
                                                      schema: Persona.chatSchema, workingDirectory: dir, timeout: 240)
                    let decoded = try ChatOutput.decode(out.json, citations: context.citations)
                    try chats.complete(replyId, segments: decoded.segments, proposals: decoded.proposals, model: out.model)
                    return
                } catch let e as OutputError {
                    lastError = e
                } catch ClaudeFailure.invalidOutput(let why) {
                    lastError = ClaudeFailure.invalidOutput(why)
                }
            }
            throw lastError ?? OutputError.malformed("no answer")
        } catch let failure as ClaudeFailure {
            Self.log.error("chat answer failed: \(String(describing: failure), privacy: .private)")
            try? chats.fail(replyId, Self.code(failure))
        } catch is OutputError {
            try? chats.fail(replyId, .invalid)
        } catch is CancellationError {
            try? chats.fail(replyId, .cancelled)
        } catch {
            Self.log.error("chat answer failed: \(String(describing: error), privacy: .private)")
            try? chats.fail(replyId, .other)
        }
    }

    func subjectId(of scope: ChatScope) throws -> String? {
        switch scope {
        case .subject(let id): return id
        case .lesson(let id): return try LibraryRepository(database).location(ofLesson: id)?.subjectId
        case .global: return nil
        }
    }

    static func code(_ f: ClaudeFailure) -> ChatFailure {
        switch f {
        case .notInstalled: .notInstalled
        case .notLoggedIn: .notLoggedIn
        case .usageLimited: .usageLimited
        case .modelUnavailable: .model
        case .offline: .offline
        case .timeout: .timeout
        case .cancelled: .cancelled
        case .invalidOutput, .invalidRequest: .invalid
        case .crashed, .apiError, .policyViolation: .other
        }
    }

    /// The single user turn sent to Claude: memory, notes (data), recent conversation, the new message.
    static func prompt(question: String, history: [ChatMessage], memory: [MemoryItem], context: ChatContext, scope: ChatScope) -> String {
        var out = ""
        if !memory.isEmpty {
            out += "<memory>\nWhat the student told NEUROVA to keep in mind:\n"
            for m in memory.prefix(40) { out += "- (\(m.kind.rawValue)) \(ChatContextBuilder.oneLine(m.content))\n" }
            out += "</memory>\n\n"
        }
        let scopeLine: String
        switch scope {
        case .lesson: scopeLine = "The student is reading this lesson."
        case .subject: scopeLine = "The student is asking about this subject (all its lessons)."
        case .global: scopeLine = "The student is asking across all their subjects."
        }
        if context.citations.isEmpty {
            out += "<notes>\n(No lesson notes exist in this scope yet.)\n</notes>\n\n"
        } else {
            out += "<notes>\n\(scopeLine)\(context.truncated ? " Only the most relevant parts are included." : "")\n\(context.notes)</notes>\n\n"
        }
        if !history.isEmpty {
            out += "<conversation>\n"
            var budget = historyBudget
            var lines: [String] = []
            for m in history.reversed() {
                let who = m.role == .user ? "Student" : "CORTANA"
                let line = "\(who): \(ChatContextBuilder.oneLine(String(m.text.prefix(1200))))"
                guard budget - line.count > 0 else { break }
                budget -= line.count
                lines.insert(line, at: 0)
            }
            out += lines.joined(separator: "\n") + "\n</conversation>\n\n"
        }
        out += "The student's new message:\n<message>\n\(ChatContextBuilder.oneLine(question))\n</message>\n\n"
        out += Persona.languageInstruction(for: question)
        return out
    }
}
