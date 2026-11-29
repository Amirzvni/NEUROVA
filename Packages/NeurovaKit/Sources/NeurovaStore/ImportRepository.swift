import Foundation
import GRDB
import NeurovaDomain

// MARK: - Records

public struct NearDuplicate: Codable, Sendable, Equatable {
    public var importId: String
    public var displayName: String
    public var distance: Int
    public init(importId: String, displayName: String, distance: Int) {
        self.importId = importId; self.displayName = displayName; self.distance = distance
    }
}

public struct ImportItem: Sendable, Equatable, Identifiable {
    public var id: String
    public var documentId: String?
    public var taskId: String?
    public var status: ImportStatus
    public var displayName: String
    public var sourcePath: String?
    public var pastedText: String?
    public var suggestion: DestinationSuggestion?
    public var destination: DestinationChoice?
    public var duplicateOfImportId: String?
    public var nearDuplicates: [NearDuplicate]
    public var duplicateAcknowledged: Bool
    public var lessonId: String?
    public var error: String?
    public var createdAt: Date
    public var updatedAt: Date

    init(row: Row) {
        id = row["id"]; documentId = row["document_id"]; taskId = row["task_id"]
        status = ImportStatus(rawValue: row["status"]) ?? .failed
        displayName = row["display_name"]; sourcePath = row["source_path"]; pastedText = row["pasted_text"]
        suggestion = (row["suggestion_json"] as String?).flatMap { try? JSONDecoder.neurova.decode(DestinationSuggestion.self, from: Data($0.utf8)) }
        destination = (row["destination_json"] as String?).flatMap { try? JSONDecoder.neurova.decode(DestinationChoice.self, from: Data($0.utf8)) }
        duplicateOfImportId = row["duplicate_of_import_id"]
        nearDuplicates = (row["near_duplicates_json"] as String?).flatMap { try? JSONDecoder.neurova.decode([NearDuplicate].self, from: Data($0.utf8)) } ?? []
        duplicateAcknowledged = row["duplicate_acknowledged"]; lessonId = row["lesson_id"]; error = row["error"]
        createdAt = row["created_at"]; updatedAt = row["updated_at"]
    }
}

public struct DocumentRecord: Sendable, Equatable {
    public var id: String, sha256: String, format: String, originalFilename: String
    public var byteSize: Int64, pageCount: Int, storedPath: String, importedAt: Date
    init(row: Row) {
        id = row["id"]; sha256 = row["sha256"]; format = row["format"]; originalFilename = row["original_filename"]
        byteSize = row["byte_size"]; pageCount = row["page_count"]; storedPath = row["stored_path"]; importedAt = row["imported_at"]
    }
}

public struct PageRecord: Sendable, Equatable, Identifiable {
    public var id: String, documentId: String, pageIndex: Int
    public var widthPoints: Double, heightPoints: Double
    public var perceptualHash: UInt64?
    public var textLayer: String?
    public var overviewPath: String?
    init(row: Row) {
        id = row["id"]; documentId = row["document_id"]; pageIndex = row["page_index"]
        widthPoints = row["width_pt"]; heightPoints = row["height_pt"]
        perceptualHash = (row["phash"] as Int64?).map { UInt64(bitPattern: $0) }
        textLayer = row["text_layer"]; overviewPath = row["overview_path"]
    }
}

public struct SegmentRecord: Sendable, Equatable, Identifiable {
    public var id: String, pageId: String, pageIndex: Int, segmentIndex: Int
    public var rect: NormalizedRect
    public var renderPath: String
    public var pixelWidth: Int, pixelHeight: Int
    init(row: Row) {
        id = row["id"]; pageId = row["page_id"]; pageIndex = row["page_index"]; segmentIndex = row["segment_index"]
        rect = NormalizedRect(x: row["rect_x"], y: row["rect_y"], w: row["rect_w"], h: row["rect_h"])
        renderPath = row["render_path"]; pixelWidth = row["pixel_w"]; pixelHeight = row["pixel_h"]
    }
}

public struct FlagRecord: Sendable, Equatable, Identifiable {
    public var id: String, importItemId: String, segmentId: String, blockId: String?
    public var kind: FlagKind, explanation: String, candidates: [String]
    public var status: FlagStatus, resolution: String?
    public var createdAt: Date, resolvedAt: Date?
    init(row: Row) {
        id = row["id"]; importItemId = row["import_item_id"]; segmentId = row["segment_id"]; blockId = row["block_id"]
        kind = FlagKind(rawValue: row["kind"]) ?? .lowConfidence; explanation = row["explanation"]
        candidates = (try? JSONDecoder.neurova.decode([String].self, from: Data((row["candidates_json"] as String).utf8))) ?? []
        status = FlagStatus(rawValue: row["status"]) ?? .open; resolution = row["resolution"]
        createdAt = row["created_at"]; resolvedAt = row["resolved_at"]
    }
}

/// A flag to create (pipeline output).
public struct NewFlag: Sendable, Equatable {
    public var segmentId: String, blockId: String?, kind: FlagKind, explanation: String, candidates: [String]
    public init(segmentId: String, blockId: String?, kind: FlagKind, explanation: String, candidates: [String]) {
        self.segmentId = segmentId; self.blockId = blockId; self.kind = kind; self.explanation = explanation; self.candidates = candidates
    }
}

/// One row in the Inbox.
public struct ImportSummary: Sendable, Equatable, Identifiable {
    public var id: String { item.id }
    public var item: ImportItem
    public var thumbnailPath: String?
    public var segmentCount: Int
    public var transcribedSegments: Int
    public var openFlags: Int
    public var taskNextAction: String?
    public var taskError: String?
    public var notBefore: Date?
}

public struct ImportDetail: Sendable, Equatable {
    public var item: ImportItem
    public var document: DocumentRecord?
    public var pages: [PageRecord]
    public var segments: [SegmentRecord]
    /// segmentId → pass → blocks
    public var transcriptions: [String: [Int: [ExtractedBlock]]]
    public var flags: [FlagRecord]

    /// The blocks the user will approve: their reviewed version if any, else the first transcription.
    public func currentBlocks(for segmentId: String) -> [ExtractedBlock] {
        transcriptions[segmentId]?[0] ?? transcriptions[segmentId]?[1] ?? []
    }
    public var openFlagCount: Int { flags.filter { $0.status == .open }.count }
}

public enum ImportRepositoryError: Error, Equatable, Sendable {
    case notFound, invalidState(String), destinationMissing
}

// MARK: - Repository

public struct ImportRepository: Sendable {
    let db: AppDatabase
    public init(_ db: AppDatabase) { self.db = db }

    // MARK: Create

    /// Queues a file import. The original is not read here; the pipeline ingests it.
    @discardableResult
    public func enqueue(fileAt url: URL, now: Date = .now) throws -> ImportItem {
        try enqueue(displayName: url.lastPathComponent, sourcePath: url.path, pastedText: nil, now: now)
    }

    @discardableResult
    public func enqueue(text: String, title: String, now: Date = .now) throws -> ImportItem {
        try enqueue(displayName: title, sourcePath: nil, pastedText: text, now: now)
    }

    private func enqueue(displayName: String, sourcePath: String?, pastedText: String?, now: Date) throws -> ImportItem {
        try db.writer.write { db in
            let id = UUID().uuidString
            let taskId = try TaskRepository.insert(db, kind: "import", title: displayName,
                                                   payloadJSON: #"{"importId":"\#(id)"}"#, idempotencyKey: "import:\(id)", now: now)
            try db.execute(sql: """
                INSERT INTO import_item(id, task_id, status, display_name, source_path, pasted_text, created_at, updated_at)
                VALUES (?, ?, 'queued', ?, ?, ?, ?, ?)
                """, arguments: [id, taskId, displayName, sourcePath, pastedText, now, now])
            return try Self.fetchItem(db, id)!
        }
    }

    // MARK: Read

    public func item(_ id: String) throws -> ImportItem? { try db.writer.read { try Self.fetchItem($0, id) } }

    public func itemForTask(_ taskId: String) throws -> ImportItem? {
        try db.writer.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM import_item WHERE task_id = ?", arguments: [taskId]).map(ImportItem.init)
        }
    }

    static func fetchItem(_ db: Database, _ id: String) throws -> ImportItem? {
        try Row.fetchOne(db, sql: "SELECT * FROM import_item WHERE id = ?", arguments: [id]).map(ImportItem.init)
    }

    public func observeInbox() -> AsyncValueObservation<[ImportSummary]> {
        ValueObservation.tracking(Self.fetchInbox).values(in: db.writer)
    }

    public func inbox() throws -> [ImportSummary] { try db.writer.read(Self.fetchInbox) }

    static func fetchInbox(_ db: Database) throws -> [ImportSummary] {
        let rows = try Row.fetchAll(db, sql: """
            SELECT i.*,
              (SELECT p.overview_path FROM source_page p WHERE p.document_id = i.document_id ORDER BY p.page_index LIMIT 1) AS thumb,
              (SELECT COUNT(*) FROM source_segment s JOIN source_page p ON p.id = s.page_id WHERE p.document_id = i.document_id) AS seg_count,
              (SELECT COUNT(*) FROM segment_transcription t WHERE t.import_item_id = i.id AND t.pass = 1) AS done_count,
              (SELECT COUNT(*) FROM review_flag f WHERE f.import_item_id = i.id AND f.status = 'open') AS open_flags,
              a.next_action AS task_next, a.last_error AS task_error, a.not_before AS task_not_before
            FROM import_item i LEFT JOIN agent_task a ON a.id = i.task_id
            WHERE i.status != 'discarded'
            ORDER BY i.created_at DESC
            """)
        return rows.map { row in
            ImportSummary(item: ImportItem(row: row), thumbnailPath: row["thumb"], segmentCount: row["seg_count"],
                          transcribedSegments: row["done_count"], openFlags: row["open_flags"],
                          taskNextAction: row["task_next"], taskError: row["task_error"], notBefore: row["task_not_before"])
        }
    }

    public func detail(_ id: String) throws -> ImportDetail? { try db.writer.read { try Self.fetchDetail($0, id) } }

    public func observeDetail(_ id: String) -> AsyncValueObservation<ImportDetail?> {
        ValueObservation.tracking { try Self.fetchDetail($0, id) }.values(in: db.writer)
    }

    static func fetchDetail(_ db: Database, _ id: String) throws -> ImportDetail? {
        guard let item = try fetchItem(db, id) else { return nil }
        let document = try item.documentId.flatMap {
            try Row.fetchOne(db, sql: "SELECT * FROM source_document WHERE id = ?", arguments: [$0]).map(DocumentRecord.init)
        }
        let pages = try item.documentId.map {
            try Row.fetchAll(db, sql: "SELECT * FROM source_page WHERE document_id = ? ORDER BY page_index", arguments: [$0]).map(PageRecord.init)
        } ?? []
        let segments = try item.documentId.map {
            try Row.fetchAll(db, sql: """
                SELECT s.*, p.page_index FROM source_segment s JOIN source_page p ON p.id = s.page_id
                WHERE p.document_id = ? ORDER BY p.page_index, s.segment_index
                """, arguments: [$0]).map(SegmentRecord.init)
        } ?? []
        var transcriptions: [String: [Int: [ExtractedBlock]]] = [:]
        for row in try Row.fetchAll(db, sql: "SELECT segment_id, pass, blocks_json FROM segment_transcription WHERE import_item_id = ?", arguments: [id]) {
            let blocks = (try? JSONDecoder.neurova.decode([ExtractedBlock].self, from: Data((row["blocks_json"] as String).utf8))) ?? []
            transcriptions[row["segment_id"], default: [:]][row["pass"]] = blocks
        }
        let flags = try Row.fetchAll(db, sql: "SELECT * FROM review_flag WHERE import_item_id = ? ORDER BY created_at, id", arguments: [id]).map(FlagRecord.init)
        return ImportDetail(item: item, document: document, pages: pages, segments: segments, transcriptions: transcriptions, flags: flags)
    }

    // MARK: Pipeline writes

    public func setStatus(_ id: String, _ status: ImportStatus, error: String? = nil, now: Date = .now) throws {
        try db.writer.write { try Self.setStatus($0, id, status, error: error, now: now) }
    }

    static func setStatus(_ db: Database, _ id: String, _ status: ImportStatus, error: String? = nil, now: Date = .now) throws {
        try db.execute(sql: "UPDATE import_item SET status = ?, error = ?, updated_at = ? WHERE id = ?",
                       arguments: [status.rawValue, error, now, id])
    }

    /// Records the ingested document (deduplicated by hash), its pages and segments, and duplicate info.
    /// Runs in the same transaction that completes the pipeline's "ingest" step.
    public struct IngestRecord: Sendable {
        public var sha256: String, format: String, originalFilename: String, byteSize: Int64, storedPath: String
        public var pages: [Page]
        public struct Page: Sendable {
            public var index: Int, width: Double, height: Double, phash: UInt64?, textLayer: String?, overviewPath: String?
            public var segments: [Segment]
            public init(index: Int, width: Double, height: Double, phash: UInt64?, textLayer: String?, overviewPath: String?, segments: [Segment]) {
                self.index = index; self.width = width; self.height = height; self.phash = phash; self.textLayer = textLayer
                self.overviewPath = overviewPath; self.segments = segments
            }
        }
        public struct Segment: Sendable {
            public var index: Int, rect: NormalizedRect, renderPath: String, pixelWidth: Int, pixelHeight: Int
            public init(index: Int, rect: NormalizedRect, renderPath: String, pixelWidth: Int, pixelHeight: Int) {
                self.index = index; self.rect = rect; self.renderPath = renderPath; self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight
            }
        }
        public init(sha256: String, format: String, originalFilename: String, byteSize: Int64, storedPath: String, pages: [Page]) {
            self.sha256 = sha256; self.format = format; self.originalFilename = originalFilename; self.byteSize = byteSize
            self.storedPath = storedPath; self.pages = pages
        }
    }

    public static func recordIngest(_ db: Database, importId: String, _ record: IngestRecord, now: Date = .now) throws {
        let documentId: String
        if let existing = try String.fetchOne(db, sql: "SELECT id FROM source_document WHERE sha256 = ?", arguments: [record.sha256]) {
            documentId = existing
        } else {
            documentId = UUID().uuidString
            try db.execute(sql: """
                INSERT INTO source_document(id, sha256, format, original_filename, byte_size, page_count, stored_path, imported_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [documentId, record.sha256, record.format, record.originalFilename, record.byteSize,
                                 record.pages.count, record.storedPath, now])
            for p in record.pages {
                let pageId = UUID().uuidString
                try db.execute(sql: """
                    INSERT INTO source_page(id, document_id, page_index, width_pt, height_pt, phash, text_layer, overview_path)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [pageId, documentId, p.index, p.width, p.height, p.phash.map { Int64(bitPattern: $0) },
                                     p.textLayer, p.overviewPath])
                for s in p.segments {
                    try db.execute(sql: """
                        INSERT INTO source_segment(id, page_id, segment_index, rect_x, rect_y, rect_w, rect_h, render_path, pixel_w, pixel_h)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """, arguments: [UUID().uuidString, pageId, s.index, s.rect.x, s.rect.y, s.rect.w, s.rect.h,
                                         s.renderPath, s.pixelWidth, s.pixelHeight])
                }
            }
        }

        // Exact duplicate: another (non-discarded) import already uses this document.
        let duplicateOf = try String.fetchOne(db, sql: """
            SELECT id FROM import_item WHERE document_id = ? AND id != ? AND status != 'discarded' ORDER BY created_at LIMIT 1
            """, arguments: [documentId, importId])

        // Near duplicates: other documents with a page whose perceptual hash is close.
        var near: [String: NearDuplicate] = [:]
        let mine = record.pages.compactMap(\.phash)
        if !mine.isEmpty {
            for row in try Row.fetchAll(db, sql: """
                SELECT p.phash, i.id AS import_id, i.display_name FROM source_page p
                JOIN import_item i ON i.document_id = p.document_id
                WHERE p.document_id != ? AND p.phash IS NOT NULL AND i.status != 'discarded'
                """, arguments: [documentId]) {
                let other = UInt64(bitPattern: row["phash"] as Int64)
                let d = mine.map { ($0 ^ other).nonzeroBitCount }.min() ?? 64
                if d <= 6 {
                    let importId: String = row["import_id"]
                    if (near[importId]?.distance ?? 99) > d {
                        near[importId] = NearDuplicate(importId: importId, displayName: row["display_name"], distance: d)
                    }
                }
            }
        }
        let nearJSON = near.isEmpty ? nil : String(decoding: try JSONEncoder.neurova.encode(near.values.sorted { $0.distance < $1.distance }), as: UTF8.self)
        try db.execute(sql: """
            UPDATE import_item SET document_id = ?, duplicate_of_import_id = ?, near_duplicates_json = ?,
              source_path = NULL, pasted_text = NULL, updated_at = ? WHERE id = ?
            """, arguments: [documentId, duplicateOf, nearJSON, now, importId])
    }

    public static func saveSuggestion(_ db: Database, importId: String, _ s: DestinationSuggestion, now: Date = .now) throws {
        let json = String(decoding: try JSONEncoder.neurova.encode(s), as: UTF8.self)
        try db.execute(sql: "UPDATE import_item SET suggestion_json = ?, updated_at = ? WHERE id = ?", arguments: [json, now, importId])
    }

    public static func saveTranscription(_ db: Database, importId: String, segmentId: String, pass: Int, model: String?,
                                         blocks: [ExtractedBlock], now: Date = .now) throws {
        let json = String(decoding: try JSONEncoder.neurova.encode(blocks), as: UTF8.self)
        try db.execute(sql: """
            INSERT INTO segment_transcription(id, import_item_id, segment_id, pass, model, blocks_json, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(import_item_id, segment_id, pass) DO UPDATE SET model = excluded.model, blocks_json = excluded.blocks_json,
              created_at = excluded.created_at
            """, arguments: [UUID().uuidString, importId, segmentId, pass, model, json, now])
    }

    /// Replaces the open, AI-generated flags of an import (resolved/accepted ones are kept).
    public static func replaceOpenFlags(_ db: Database, importId: String, _ flags: [NewFlag], now: Date = .now) throws {
        try db.execute(sql: "DELETE FROM review_flag WHERE import_item_id = ? AND status = 'open'", arguments: [importId])
        for f in flags {
            try db.execute(sql: """
                INSERT INTO review_flag(id, import_item_id, segment_id, block_id, kind, explanation, candidates_json, status, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, 'open', ?)
                """, arguments: [UUID().uuidString, importId, f.segmentId, f.blockId, f.kind.rawValue, f.explanation,
                                 String(decoding: try JSONEncoder.neurova.encode(f.candidates), as: UTF8.self), now])
        }
    }

    // MARK: User decisions

    /// Exact duplicate: keep importing anyway, or discard.
    public func resolveDuplicate(_ id: String, keep: Bool, now: Date = .now) throws {
        try db.writer.write { db in
            guard let item = try Self.fetchItem(db, id), item.status == .duplicate else { throw ImportRepositoryError.invalidState("not a duplicate") }
            if keep {
                try db.execute(sql: "UPDATE import_item SET duplicate_acknowledged = 1, status = 'queued', updated_at = ? WHERE id = ?", arguments: [now, id])
                if let t = item.taskId { try TaskRepository.update(db, t, status: .pending, now: now) }
            } else {
                try Self.discard(db, item, now: now)
            }
        }
    }

    public func setDestination(_ id: String, _ choice: DestinationChoice, now: Date = .now) throws {
        try db.writer.write { db in
            guard let item = try Self.fetchItem(db, id) else { throw ImportRepositoryError.notFound }
            guard [.queued, .ingesting, .duplicate, .routing, .awaitingDestination, .transcribing, .waitingForAI, .awaitingReview].contains(item.status) else {
                throw ImportRepositoryError.invalidState("destination can't change now")
            }
            switch choice {
            case .newLesson(let subjectId, let number, let title):
                try Validation.lessonNumber(number)
                _ = try Validation.name(title)
                guard try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM subject WHERE id = ? AND trashed_at IS NULL)", arguments: [subjectId]) == true
                else { throw ImportRepositoryError.destinationMissing }
            case .existingLesson(let lessonId):
                guard try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM lesson WHERE id = ? AND trashed_at IS NULL)", arguments: [lessonId]) == true
                else { throw ImportRepositoryError.destinationMissing }
            }
            let json = String(decoding: try JSONEncoder.neurova.encode(choice), as: UTF8.self)
            try db.execute(sql: "UPDATE import_item SET destination_json = ?, updated_at = ? WHERE id = ?", arguments: [json, now, id])
            switch item.status {
            case .awaitingDestination, .routing:
                try Self.setStatus(db, id, .transcribing, now: now)
                if let t = item.taskId { try TaskRepository.update(db, t, status: .pending, now: now) }
            case .waitingForAI:
                // Routing was waiting for Claude; the user decided instead. Try the next step now.
                if let t = item.taskId { try TaskRepository.update(db, t, status: .pending, now: now) }
            default:
                break   // queued/ingesting/transcribing: the pipeline picks the destination up when it gets there
            }
        }
    }

    /// Saves the user's reviewed blocks for a segment (pass 0). AI passes stay untouched.
    public func saveReviewedBlocks(importId: String, segmentId: String, blocks: [ExtractedBlock], now: Date = .now) throws {
        try db.writer.write { db in
            try Self.saveTranscription(db, importId: importId, segmentId: segmentId, pass: 0, model: nil, blocks: blocks, now: now)
        }
    }

    public func resolveFlag(_ flagId: String, status: FlagStatus, resolution: String?, now: Date = .now) throws {
        try db.writer.write { db in
            try db.execute(sql: "UPDATE review_flag SET status = ?, resolution = ?, resolved_at = ? WHERE id = ?",
                           arguments: [status.rawValue, resolution, status == .open ? nil : now, flagId])
        }
    }

    /// Approves a reviewed import: creates the lesson if needed and links the source.
    /// Refuses while flags are open (nothing uncertain is published silently).
    @discardableResult
    public func approve(_ id: String, now: Date = .now) throws -> String {
        try db.writer.write { db in try Self.approve(db, id, now: now) }
    }

    /// Approval inside an existing transaction: the pipeline files finished notes into their lesson by itself.
    @discardableResult
    public static func approve(_ db: Database, _ id: String, now: Date = .now) throws -> String {
        do {
            guard let item = try Self.fetchItem(db, id) else { throw ImportRepositoryError.notFound }
            guard item.status == .awaitingReview else { throw ImportRepositoryError.invalidState("not ready for approval") }
            let open = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM review_flag WHERE import_item_id = ? AND status = 'open'", arguments: [id]) ?? 0
            guard open == 0 else { throw ImportRepositoryError.invalidState("\(open) flags still open") }
            guard let destination = item.destination else { throw ImportRepositoryError.destinationMissing }
            let lessonId: String
            switch destination {
            case let .newLesson(subjectId, number, title):
                guard try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM subject WHERE id = ? AND trashed_at IS NULL)", arguments: [subjectId]) == true
                else { throw ImportRepositoryError.destinationMissing }
                let lesson = Lesson(subjectId: subjectId, number: number, title: try Validation.name(title), lectureDate: nil,
                                    status: .inReview, createdAt: now, updatedAt: now)
                try lesson.insert(db)
                lessonId = lesson.id
            case .existingLesson(let existing):
                guard try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM lesson WHERE id = ? AND trashed_at IS NULL)", arguments: [existing]) == true
                else { throw ImportRepositoryError.destinationMissing }
                lessonId = existing
                try db.execute(sql: "UPDATE lesson SET status = 'in_review', updated_at = ? WHERE id = ? AND status = 'draft'", arguments: [now, existing])
            }
            try db.execute(sql: "INSERT OR IGNORE INTO lesson_source(lesson_id, import_item_id) VALUES (?, ?)", arguments: [lessonId, id])

            // A faithful, readable version right away (no AI): the approved blocks in reading order,
            // appended to the lesson's current content when adding to an existing lesson.
            if let detail = try Self.fetchDetail(db, id) {
                let segments = detail.segments.map { (segmentId: $0.id, blocks: detail.currentBlocks(for: $0.id)) }
                let existing = try LessonContentRepository.currentVersion(db, lessonId: lessonId)
                let lecture = ContentRules.faithfulLayer(importId: id, segments: segments, appendTo: existing?.lecture)
                let versionId = try LessonContentRepository.addVersion(db, lessonId: lessonId, lecture: lecture,
                                                                       enrichment: existing?.enrichment ?? EnrichmentLayer(),
                                                                       by: .import, note: detail.item.displayName, now: now)
                // Then let CORTANA organize it into a polished version (runs in the background, validated).
                try TaskRepository.insert(db, kind: "compose", title: detail.item.displayName,
                                          payloadJSON: #"{"lessonId":"\#(lessonId)","fromVersion":"\#(versionId)"}"#,
                                          idempotencyKey: "compose:\(versionId)", now: now)
            }
            try db.execute(sql: "UPDATE import_item SET status = 'approved', lesson_id = ?, updated_at = ? WHERE id = ?", arguments: [lessonId, now, id])
            return lessonId
        }
    }

    /// Records issues CORTANA settled herself (kept for traceability, never shown as questions).
    public static func recordSettledFlags(_ db: Database, importId: String, _ flags: [(flag: NewFlag, resolution: String?)],
                                          now: Date = .now) throws {
        for (f, resolution) in flags {
            try db.execute(sql: """
                INSERT INTO review_flag(id, import_item_id, segment_id, block_id, kind, explanation, candidates_json, status, resolution, created_at, resolved_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [UUID().uuidString, importId, f.segmentId, f.blockId, f.kind.rawValue, f.explanation,
                                 String(decoding: try JSONEncoder.neurova.encode(f.candidates), as: UTF8.self),
                                 (resolution == nil ? FlagStatus.accepted : .resolved).rawValue, resolution, now, now])
        }
    }

    /// Discards an import from the Inbox. The stored original is kept (never silently deleted).
    public func discard(_ id: String, now: Date = .now) throws {
        try db.writer.write { db in
            guard let item = try Self.fetchItem(db, id) else { throw ImportRepositoryError.notFound }
            try Self.discard(db, item, now: now)
        }
    }

    static func discard(_ db: Database, _ item: ImportItem, now: Date) throws {
        try setStatus(db, item.id, .discarded, now: now)
        if let t = item.taskId { try TaskRepository.update(db, t, status: .completed, nextAction: nil, now: now) }
    }

    /// Lesson links for the reader/library.
    public func sources(ofLesson lessonId: String) throws -> [String] {
        try db.writer.read { try String.fetchAll($0, sql: "SELECT import_item_id FROM lesson_source WHERE lesson_id = ?", arguments: [lessonId]) }
    }
}
