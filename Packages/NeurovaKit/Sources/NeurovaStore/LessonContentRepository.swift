import Foundation
import GRDB
import NeurovaDomain

public struct LessonVersion: Sendable, Equatable, Identifiable {
    public var id: String
    public var lessonId: String
    public var number: Int
    public var parentId: String?
    public var createdAt: Date
    public var createdBy: VersionAuthor
    public var modelId: String?
    public var lecture: LectureLayer
    public var enrichment: EnrichmentLayer
    public var report: CompositionReport?
    public var note: String?

    init(row: Row) {
        id = row["id"]; lessonId = row["lesson_id"]; number = row["version_no"]; parentId = row["parent_version_id"]
        createdAt = row["created_at"]; createdBy = VersionAuthor(rawValue: row["created_by"]) ?? .user; modelId = row["model_id"]
        lecture = (try? JSONDecoder.neurova.decode(LectureLayer.self, from: Data((row["lecture_json"] as String).utf8))) ?? LectureLayer(sections: [])
        enrichment = (try? JSONDecoder.neurova.decode(EnrichmentLayer.self, from: Data((row["enrichment_json"] as String).utf8))) ?? EnrichmentLayer()
        report = (row["report_json"] as String?).flatMap { try? JSONDecoder.neurova.decode(CompositionReport.self, from: Data($0.utf8)) }
        note = row["note"]
    }
}

public struct PersonalNote: Sendable, Equatable, Identifiable {
    public var id: String, lessonId: String, anchorBlockId: String?, body: String, createdAt: Date, updatedAt: Date
    init(row: Row) {
        id = row["id"]; lessonId = row["lesson_id"]; anchorBlockId = row["anchor_block_id"]; body = row["body"]
        createdAt = row["created_at"]; updatedAt = row["updated_at"]
    }
}

public struct Highlight: Sendable, Equatable, Identifiable {
    public var id: String, blockId: String, color: String
}

public struct Bookmark: Sendable, Equatable, Identifiable {
    public var id: String, blockId: String?, label: String, createdAt: Date
}

/// Everything the reader shows for one lesson.
public struct LessonReading: Sendable, Equatable {
    public var lesson: Lesson
    public var subjectName: String
    public var path: [String]          // campus, term, subject
    public var version: LessonVersion?
    public var versionCount: Int
    public var notes: [PersonalNote]
    public var highlights: [Highlight]
    public var bookmarks: [Bookmark]
    /// A CORTANA composition is queued or running for this lesson.
    public var composing: Bool
    public var composeError: String?
    /// CORTANA is writing the teaching layer or refreshing her work after an edit (D65, D66).
    public var cortanaUpdating = false
}

/// The tile a lecture block came from, for "show me the original handwriting".
public struct SourceLocation: Sendable, Equatable {
    public var segment: SegmentRecord
    public var document: DocumentRecord
    public var overviewPath: String?
    public var blockRegion: NormalizedRect?
}

public enum LessonContentError: Error, Equatable, Sendable { case notFound, noVersion, blockNotFound }

public struct LessonContentRepository: Sendable {
    let db: AppDatabase
    public init(_ db: AppDatabase) { self.db = db }

    // MARK: Versions

    /// Adds an immutable version and makes it current. Use inside an existing transaction.
    @discardableResult
    public static func addVersion(_ db: Database, lessonId: String, lecture: LectureLayer, enrichment: EnrichmentLayer,
                                  by author: VersionAuthor, model: String? = nil, report: CompositionReport? = nil,
                                  note: String? = nil, now: Date = .now) throws -> String {
        let id = UUID().uuidString
        let parent = try String.fetchOne(db, sql: "SELECT current_version_id FROM lesson WHERE id = ?", arguments: [lessonId])
        let number = (try Int.fetchOne(db, sql: "SELECT MAX(version_no) FROM lesson_version WHERE lesson_id = ?", arguments: [lessonId]) ?? 0) + 1
        func json<T: Encodable>(_ v: T) throws -> String { String(decoding: try JSONEncoder.neurova.encode(v), as: UTF8.self) }
        try db.execute(sql: """
            INSERT INTO lesson_version(id, lesson_id, version_no, parent_version_id, created_at, created_by, model_id,
              lecture_json, enrichment_json, report_json, note) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [id, lessonId, number, parent, now, author.rawValue, model, try json(lecture), try json(enrichment),
                             try report.map(json), note])
        try db.execute(sql: "UPDATE lesson SET current_version_id = ?, updated_at = ? WHERE id = ?", arguments: [id, now, lessonId])
        return id
    }

    public static func currentVersion(_ db: Database, lessonId: String) throws -> LessonVersion? {
        try Row.fetchOne(db, sql: """
            SELECT v.* FROM lesson_version v JOIN lesson l ON l.current_version_id = v.id WHERE l.id = ?
            """, arguments: [lessonId]).map(LessonVersion.init)
    }

    public func current(_ lessonId: String) throws -> LessonVersion? {
        try db.writer.read { try Self.currentVersion($0, lessonId: lessonId) }
    }

    public func versions(_ lessonId: String) throws -> [LessonVersion] {
        try db.writer.read {
            try Row.fetchAll($0, sql: "SELECT * FROM lesson_version WHERE lesson_id = ? ORDER BY version_no DESC", arguments: [lessonId]).map(LessonVersion.init)
        }
    }

    /// Restoring never deletes: it adds a new version with the old content.
    @discardableResult
    public func restore(_ versionId: String, now: Date = .now) throws -> String {
        try db.writer.write { db in
            guard let old = try Row.fetchOne(db, sql: "SELECT * FROM lesson_version WHERE id = ?", arguments: [versionId]).map(LessonVersion.init)
            else { throw LessonContentError.notFound }
            return try Self.addVersion(db, lessonId: old.lessonId, lecture: old.lecture, enrichment: old.enrichment,
                                       by: .restore, note: "v\(old.number)", now: now)
        }
    }

    /// Edits one lecture block (layer 1) → new version by the user.
    public func updateLectureBlock(lessonId: String, _ block: LectureBlock, now: Date = .now) throws {
        try db.writer.write { db in
            guard var v = try Self.currentVersion(db, lessonId: lessonId) else { throw LessonContentError.noVersion }
            var found = false
            for s in v.lecture.sections.indices {
                if let i = v.lecture.sections[s].blocks.firstIndex(where: { $0.id == block.id }) {
                    var b = block
                    b.sources = v.lecture.sections[s].blocks[i].sources   // sources are never editable
                    v.lecture.sections[s].blocks[i] = b
                    found = true
                }
            }
            guard found else { throw LessonContentError.blockNotFound }
            let versionId = try Self.addVersion(db, lessonId: lessonId, lecture: v.lecture, enrichment: v.enrichment, by: .user, now: now)
            // CORTANA's visuals, questions and teaching built from this block are now out of date: rebuild them shortly
            // (a short delay lets several quick edits share one refresh) (D66).
            if let design = v.enrichment.design, !design.staleBlockIds(in: v.lecture).isEmpty {
                let taskId = try TaskRepository.insert(db, kind: "refresh", title: try TaskRepository.lessonTitle(db, lessonId),
                                                       payloadJSON: #"{"lessonId":"\#(lessonId)"}"#,
                                                       idempotencyKey: "refresh:\(versionId)", priority: 2, now: now)
                try db.execute(sql: "UPDATE agent_task SET not_before = ? WHERE id = ?", arguments: [now.addingTimeInterval(8), taskId])
            }
        }
    }

    /// The student edits or removes one of CORTANA's visuals by hand → new version by the user.
    public func updateVisual(lessonId: String, _ visual: Visual?, removing visualId: String, now: Date = .now) throws {
        try db.writer.write { db in
            guard var v = try Self.currentVersion(db, lessonId: lessonId), var design = v.enrichment.design,
                  let i = design.visuals.firstIndex(where: { $0.id == visualId }) else { throw LessonContentError.blockNotFound }
            if let visual { design.visuals[i] = visual } else { design.visuals.remove(at: i) }
            v.enrichment.design = design
            try Self.addVersion(db, lessonId: lessonId, lecture: v.lecture, enrichment: v.enrichment, by: .user, now: now)
        }
    }

    /// Edits (or deletes, when `text` is nil) one enrichment block (layer 2) → new version by the user.
    public func updateEnrichment(lessonId: String, blockId: String, text: String?, now: Date = .now) throws {
        try db.writer.write { db in
            guard var v = try Self.currentVersion(db, lessonId: lessonId) else { throw LessonContentError.noVersion }
            guard let i = v.enrichment.blocks.firstIndex(where: { $0.id == blockId }) else { throw LessonContentError.blockNotFound }
            if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { v.enrichment.blocks[i].text = text }
            else { v.enrichment.blocks.remove(at: i) }
            try Self.addVersion(db, lessonId: lessonId, lecture: v.lecture, enrichment: v.enrichment, by: .user, now: now)
        }
    }

    public func publish(_ lessonId: String, now: Date = .now) throws {
        try db.writer.write { db in
            try db.execute(sql: "UPDATE lesson SET status = 'published', updated_at = ? WHERE id = ? AND current_version_id IS NOT NULL",
                           arguments: [now, lessonId])
            if db.changesCount == 0 { throw LessonContentError.noVersion }
        }
    }

    // MARK: Personal notes, highlights, bookmarks (layer 3 and reading aids)

    @discardableResult
    public func saveNote(id: String? = nil, lessonId: String, anchorBlockId: String?, body: String, now: Date = .now) throws -> String {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ValidationError.emptyName }
        return try db.writer.write { db in
            if let id {
                try db.execute(sql: "UPDATE personal_note SET body = ?, updated_at = ? WHERE id = ?", arguments: [text, now, id])
                return id
            }
            let newId = UUID().uuidString
            try db.execute(sql: """
                INSERT INTO personal_note(id, lesson_id, anchor_block_id, body, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?)
                """, arguments: [newId, lessonId, anchorBlockId, text, now, now])
            return newId
        }
    }

    public func deleteNote(_ id: String) throws {
        _ = try db.writer.write { try $0.execute(sql: "DELETE FROM personal_note WHERE id = ?", arguments: [id]) }
    }

    /// Toggles a block highlight; returns true if the block is now highlighted.
    @discardableResult
    public func toggleHighlight(lessonId: String, blockId: String, color: String = "sun", now: Date = .now) throws -> Bool {
        try db.writer.write { db in
            try db.execute(sql: "DELETE FROM highlight WHERE lesson_id = ? AND block_id = ?", arguments: [lessonId, blockId])
            if db.changesCount > 0 { return false }
            try db.execute(sql: "INSERT INTO highlight(id, lesson_id, block_id, color, created_at) VALUES (?, ?, ?, ?, ?)",
                           arguments: [UUID().uuidString, lessonId, blockId, color, now])
            return true
        }
    }

    public func addBookmark(lessonId: String, blockId: String?, label: String, now: Date = .now) throws {
        try db.writer.write { db in
            try db.execute(sql: "INSERT INTO bookmark(id, lesson_id, block_id, label, created_at) VALUES (?, ?, ?, ?, ?)",
                           arguments: [UUID().uuidString, lessonId, blockId, String(label.prefix(120)), now])
        }
    }

    public func removeBookmark(_ id: String) throws {
        _ = try db.writer.write { try $0.execute(sql: "DELETE FROM bookmark WHERE id = ?", arguments: [id]) }
    }

    // MARK: Reading

    public func reading(_ lessonId: String) throws -> LessonReading? { try db.writer.read { try Self.fetchReading($0, lessonId) } }

    public func observeReading(_ lessonId: String) -> AsyncValueObservation<LessonReading?> {
        ValueObservation.tracking { try Self.fetchReading($0, lessonId) }.values(in: db.writer)
    }

    static func fetchReading(_ db: Database, _ lessonId: String) throws -> LessonReading? {
        guard let lesson = try Lesson.fetchOne(db, key: lessonId), lesson.trashedAt == nil,
              let names = try Row.fetchOne(db, sql: """
                SELECT c.name AS c, t.name AS t, s.name AS s FROM subject s JOIN term t ON t.id = s.term_id
                JOIN campus c ON c.id = t.campus_id WHERE s.id = ?
                """, arguments: [lesson.subjectId]) else { return nil }
        let notes = try Row.fetchAll(db, sql: "SELECT * FROM personal_note WHERE lesson_id = ? ORDER BY created_at", arguments: [lessonId]).map(PersonalNote.init)
        let highlights = try Row.fetchAll(db, sql: "SELECT id, block_id, color FROM highlight WHERE lesson_id = ?", arguments: [lessonId])
            .map { Highlight(id: $0["id"], blockId: $0["block_id"], color: $0["color"]) }
        let bookmarks = try Row.fetchAll(db, sql: "SELECT * FROM bookmark WHERE lesson_id = ? ORDER BY created_at", arguments: [lessonId])
            .map { Bookmark(id: $0["id"], blockId: $0["block_id"], label: $0["label"], createdAt: $0["created_at"]) }
        let compose = try Row.fetchOne(db, sql: """
            SELECT status, last_error FROM agent_task WHERE kind = 'compose' AND payload_json LIKE ? ORDER BY created_at DESC LIMIT 1
            """, arguments: ["%\"\(lessonId)\"%"])
        let composeStatus = compose.flatMap { AgentTaskStatus(rawValue: $0["status"]) }
        return LessonReading(
            lesson: lesson, subjectName: names["s"], path: [names["c"], names["t"], names["s"]],
            version: try currentVersion(db, lessonId: lessonId),
            versionCount: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM lesson_version WHERE lesson_id = ?", arguments: [lessonId]) ?? 0,
            notes: notes, highlights: highlights, bookmarks: bookmarks,
            composing: composeStatus.map { $0 == .pending || $0 == .inProgress } ?? false,
            composeError: composeStatus == .blocked ? compose?["last_error"] : nil,
            cortanaUpdating: try Bool.fetchOne(db, sql: """
                SELECT 1 FROM agent_task WHERE kind IN ('teach', 'refresh') AND status IN ('pending', 'in_progress') AND payload_json LIKE ?
                """, arguments: ["%\"\(lessonId)\"%"]) == true)
    }

    /// Finds the handwriting tile and region a lecture block came from.
    public func source(for ref: SourceRef) throws -> SourceLocation? {
        try db.writer.read { db in
            guard let segRow = try Row.fetchOne(db, sql: """
                SELECT s.*, p.page_index, p.overview_path, p.document_id FROM source_segment s JOIN source_page p ON p.id = s.page_id
                WHERE s.id = ?
                """, arguments: [ref.segmentId]),
                  let docRow = try Row.fetchOne(db, sql: "SELECT * FROM source_document WHERE id = ?", arguments: [segRow["document_id"] as String])
            else { return nil }
            let blocks = try Row.fetchAll(db, sql: """
                SELECT pass, blocks_json FROM segment_transcription WHERE import_item_id = ? AND segment_id = ? AND pass IN (0, 1) ORDER BY pass
                """, arguments: [ref.importId, ref.segmentId])
                .compactMap { try? JSONDecoder.neurova.decode([ExtractedBlock].self, from: Data(($0["blocks_json"] as String).utf8)) }
            let region = blocks.lazy.compactMap { $0.first { $0.id == ref.blockId }?.region }.first
            return SourceLocation(segment: SegmentRecord(row: segRow), document: DocumentRecord(row: docRow),
                                  overviewPath: segRow["overview_path"], blockRegion: region)
        }
    }

}
