import Foundation
import GRDB
import NeurovaDomain

public enum ChatRepositoryError: Error, Equatable {
    case emptyMessage
    case messageTooLong
    case notFound
}

/// Persistent conversations: one live thread per lesson, per subject and one global.
/// Starting a new conversation archives the old one; history is never deleted silently.
public struct ChatRepository: Sendable {
    let db: AppDatabase
    public init(_ db: AppDatabase) { self.db = db }

    public static let maxMessageLength = 4000

    /// The live thread for a scope, created on first use.
    public func thread(for scope: ChatScope, now: Date = .now) throws -> ChatThread {
        try db.writer.write { db in try Self.liveThread(db, scope, create: true, now: now)! }
    }

    public func existingThread(for scope: ChatScope) throws -> ChatThread? {
        try db.writer.read { db in try Self.liveThread(db, scope, create: false, now: .now) }
    }

    static func liveThread(_ db: Database, _ scope: ChatScope, create: Bool, now: Date) throws -> ChatThread? {
        let (lessonId, subjectId) = columns(scope)
        if let row = try Row.fetchOne(db, sql: """
            SELECT * FROM chat_thread WHERE scope = ? AND lesson_id IS ? AND subject_id IS ? AND archived_at IS NULL
            """, arguments: [scope.kind, lessonId, subjectId]) {
            return thread(row)
        }
        guard create else { return nil }
        let id = UUID().uuidString
        try db.execute(sql: """
            INSERT INTO chat_thread(id, scope, lesson_id, subject_id, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?)
            """, arguments: [id, scope.kind, lessonId, subjectId, now, now])
        return ChatThread(id: id, scope: scope, createdAt: now, updatedAt: now, archivedAt: nil)
    }

    /// Archives the live thread so the next message starts a fresh conversation.
    public func startNewConversation(_ scope: ChatScope, now: Date = .now) throws {
        let (lessonId, subjectId) = Self.columns(scope)
        try db.writer.write { db in
            try db.execute(sql: """
                UPDATE chat_thread SET archived_at = ? WHERE scope = ? AND lesson_id IS ? AND subject_id IS ? AND archived_at IS NULL
                """, arguments: [now, scope.kind, lessonId, subjectId])
        }
    }

    /// Earlier (archived) conversations of a scope, newest first.
    public func archivedThreads(_ scope: ChatScope) throws -> [ChatThread] {
        let (lessonId, subjectId) = Self.columns(scope)
        return try db.writer.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM chat_thread WHERE scope = ? AND lesson_id IS ? AND subject_id IS ? AND archived_at IS NOT NULL
                  AND EXISTS (SELECT 1 FROM chat_message m WHERE m.thread_id = chat_thread.id)
                ORDER BY archived_at DESC
                """, arguments: [scope.kind, lessonId, subjectId]).map(Self.thread)
        }
    }

    // MARK: Messages

    public func messages(_ threadId: String) throws -> [ChatMessage] {
        try db.writer.read { try Self.fetchMessages($0, threadId) }
    }

    public func observeMessages(_ threadId: String) -> AsyncValueObservation<[ChatMessage]> {
        ValueObservation.tracking { try Self.fetchMessages($0, threadId) }.values(in: db.writer)
    }

    public func message(_ id: String) throws -> ChatMessage? {
        try db.writer.read { try Row.fetchOne($0, sql: "SELECT * FROM chat_message WHERE id = ?", arguments: [id]).map(Self.message) }
    }

    /// Stores the student's message and a pending answer placeholder in one transaction.
    public func addExchange(threadId: String, text raw: String, now: Date = .now) throws -> (user: ChatMessage, reply: ChatMessage) {
        let text = PersianText.normalize(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !text.isEmpty else { throw ChatRepositoryError.emptyMessage }
        guard text.count <= Self.maxMessageLength else { throw ChatRepositoryError.messageTooLong }
        let user = ChatMessage(id: UUID().uuidString, threadId: threadId, role: .user, text: text, status: .done, createdAt: now)
        // The reply sorts after the question even if both get the same timestamp.
        let reply = ChatMessage(id: UUID().uuidString, threadId: threadId, role: .cortana, text: "", status: .pending,
                                createdAt: now.addingTimeInterval(0.001))
        try db.writer.write { db in
            try Self.insert(db, user)
            try Self.insert(db, reply)
            try db.execute(sql: "UPDATE chat_thread SET updated_at = ? WHERE id = ?", arguments: [now, threadId])
        }
        return (user, reply)
    }

    /// Retry: the failed answer becomes pending again.
    public func markPending(_ messageId: String) throws {
        try db.writer.write { db in
            try db.execute(sql: "UPDATE chat_message SET status = 'pending', error = NULL WHERE id = ? AND role = 'cortana'", arguments: [messageId])
        }
    }

    public func complete(_ messageId: String, segments: [ChatSegment], proposals: [MemoryProposal], model: String?) throws {
        let text = segments.map(\.text).joined(separator: "\n\n")
        try db.writer.write { db in
            try db.execute(sql: """
                UPDATE chat_message SET text = ?, segments_json = ?, proposals_json = ?, status = 'done', error = NULL, model = ?
                WHERE id = ?
                """, arguments: [text, try Self.json(segments), try Self.json(proposals), model, messageId])
        }
    }

    public func fail(_ messageId: String, _ failure: ChatFailure) throws {
        try db.writer.write { db in
            try db.execute(sql: "UPDATE chat_message SET status = 'failed', error = ? WHERE id = ? AND status = 'pending'",
                           arguments: [failure.rawValue, messageId])
        }
    }

    /// After a quit or crash, answers that were being written are marked as interrupted (the question is kept).
    @discardableResult
    public func recoverInterrupted() throws -> Int {
        try db.writer.write { db in
            try db.execute(sql: "UPDATE chat_message SET status = 'failed', error = ? WHERE status = 'pending'",
                           arguments: [ChatFailure.interrupted.rawValue])
            return db.changesCount
        }
    }

    /// The student answered a "remember this?" proposal. Saving the memory and updating the proposal are one transaction.
    public func decideProposal(messageId: String, index: Int, save: Bool, subjectId: String?, now: Date = .now) throws {
        try db.writer.write { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT proposals_json FROM chat_message WHERE id = ?", arguments: [messageId]) else {
                throw ChatRepositoryError.notFound
            }
            var proposals = (try? JSONDecoder.neurova.decode([MemoryProposal].self, from: Data((row["proposals_json"] as String).utf8))) ?? []
            guard proposals.indices.contains(index), proposals[index].state == .proposed else { return }
            proposals[index].state = save ? .saved : .dismissed
            if save {
                let p = proposals[index]
                try db.execute(sql: """
                    INSERT INTO agent_memory(id, kind, content, source, subject_id, created_at, updated_at) VALUES (?, ?, ?, 'chat', ?, ?, ?)
                    """, arguments: [UUID().uuidString, p.kind.rawValue, p.content, subjectId, now, now])
            }
            try db.execute(sql: "UPDATE chat_message SET proposals_json = ? WHERE id = ?", arguments: [try Self.json(proposals), messageId])
        }
    }

    // MARK: Mapping

    static func columns(_ scope: ChatScope) -> (lessonId: String?, subjectId: String?) {
        switch scope {
        case .lesson(let id): (id, nil)
        case .subject(let id): (nil, id)
        case .global: (nil, nil)
        }
    }

    static func thread(_ row: Row) -> ChatThread {
        let scope: ChatScope
        switch row["scope"] as String {
        case "lesson": scope = .lesson(row["lesson_id"] ?? "")
        case "subject": scope = .subject(row["subject_id"] ?? "")
        default: scope = .global
        }
        return ChatThread(id: row["id"], scope: scope, createdAt: row["created_at"], updatedAt: row["updated_at"], archivedAt: row["archived_at"])
    }

    static func fetchMessages(_ db: Database, _ threadId: String) throws -> [ChatMessage] {
        try Row.fetchAll(db, sql: "SELECT * FROM chat_message WHERE thread_id = ? ORDER BY created_at, rowid", arguments: [threadId]).map(message)
    }

    static func message(_ row: Row) -> ChatMessage {
        func decode<T: Decodable>(_ col: String, _ type: T.Type) -> T? {
            (row[col] as String?).flatMap { try? JSONDecoder.neurova.decode(T.self, from: Data($0.utf8)) }
        }
        return ChatMessage(id: row["id"], threadId: row["thread_id"], role: ChatRole(rawValue: row["role"]) ?? .user, text: row["text"],
                           segments: decode("segments_json", [ChatSegment].self) ?? [],
                           proposals: decode("proposals_json", [MemoryProposal].self) ?? [],
                           status: ChatMessageStatus(rawValue: row["status"]) ?? .failed, error: row["error"], model: row["model"],
                           createdAt: row["created_at"])
    }

    static func insert(_ db: Database, _ m: ChatMessage) throws {
        try db.execute(sql: """
            INSERT INTO chat_message(id, thread_id, role, text, segments_json, proposals_json, status, error, model, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [m.id, m.threadId, m.role.rawValue, m.text, try json(m.segments), try json(m.proposals),
                             m.status.rawValue, m.error, m.model, m.createdAt])
    }

    static func json<T: Encodable>(_ v: T) throws -> String { String(decoding: try JSONEncoder.neurova.encode(v), as: UTF8.self) }
}
