import Foundation
import GRDB
import NeurovaDomain

public enum StoreError: Error, Equatable, Sendable {
    /// `PRAGMA quick_check` failed. The database was not migrated or modified.
    case integrityCheckFailed(details: String)
    case backupFailed(String)
    case restoreFailed(String)
}

/// What happened while opening the database. The UI shows this to the user when something noteworthy occurred.
public struct OpenReport: Sendable, Equatable {
    public var createdNewDatabase: Bool
    public var appliedMigrations: [String]
    public var preMigrationBackup: URL?
}

/// Owns the SQLite connection pool and the schema.
public final class AppDatabase: Sendable {
    public let writer: any DatabaseWriter

    private init(writer: any DatabaseWriter) { self.writer = writer }

    // MARK: Opening

    /// Opens (or creates) the on-disk database: verifies integrity, backs up before pending migrations, then migrates.
    public static func open(paths: AppPaths, now: Date = .now) throws -> (AppDatabase, OpenReport) {
        try paths.ensureDirectories()
        let existed = FileManager.default.fileExists(atPath: paths.database.path)

        var config = Configuration()
        config.foreignKeysEnabled = true
        config.label = "neurova"
        let pool = try DatabasePool(path: paths.database.path, configuration: config)

        if existed {
            let result = try pool.read { db in try String.fetchAll(db, sql: "PRAGMA quick_check") }
            if result != ["ok"] {
                throw StoreError.integrityCheckFailed(details: result.prefix(5).joined(separator: "; "))
            }
        }

        let migrator = Self.migrator
        let pending = try pool.read { db in try migrator.appliedIdentifiers(db) }
            .symmetricDifference(Set(migrator.migrations))
        var backupURL: URL?
        if existed, !pending.isEmpty {
            backupURL = try BackupManager(directory: paths.backups).backup(from: pool, reason: .preMigration, now: now)
        }
        try migrator.migrate(pool)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: paths.database.path)

        let ordered = migrator.migrations.filter { pending.contains($0) }
        return (AppDatabase(writer: pool),
                OpenReport(createdNewDatabase: !existed, appliedMigrations: existed ? ordered : migrator.migrations,
                           preMigrationBackup: backupURL))
    }

    /// Closes all connections (required before restoring a backup over the file).
    public func close() throws {
        if let pool = writer as? DatabasePool { try pool.close() }
        if let queue = writer as? DatabaseQueue { try queue.close() }
    }

    /// An in-memory database for tests and previews.
    public static func inMemory() throws -> AppDatabase {
        var config = Configuration()
        config.foreignKeysEnabled = true
        let queue = try DatabaseQueue(configuration: config)
        try migrator.migrate(queue)
        return AppDatabase(writer: queue)
    }

    // MARK: Schema

    /// Migrations are append-only. Never edit a migration that has shipped; add a new one.
    public static var migrator: DatabaseMigrator {
        var m = DatabaseMigrator()
        m.registerMigration("v1_hierarchy_settings") { db in
            try db.create(table: "campus") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
                t.column("icon", .text).notNull()
                t.column("color", .text).notNull()
                t.column("sort_order", .integer).notNull().defaults(to: 0)
                t.column("created_at", .datetime).notNull()
                t.column("updated_at", .datetime).notNull()
                t.column("trashed_at", .datetime)
            }
            try db.create(table: "term") { t in
                t.primaryKey("id", .text)
                t.column("campus_id", .text).notNull().indexed().references("campus", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("starts_on", .date)
                t.column("ends_on", .date)
                t.column("sort_order", .integer).notNull().defaults(to: 0)
                t.column("archived", .boolean).notNull().defaults(to: false)
                t.column("created_at", .datetime).notNull()
                t.column("updated_at", .datetime).notNull()
                t.column("trashed_at", .datetime)
            }
            try db.create(table: "subject") { t in
                t.primaryKey("id", .text)
                t.column("term_id", .text).notNull().indexed().references("term", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("primary_language", .text).notNull()
                t.column("color", .text).notNull()
                t.column("icon", .text).notNull()
                t.column("sort_order", .integer).notNull().defaults(to: 0)
                t.column("created_at", .datetime).notNull()
                t.column("updated_at", .datetime).notNull()
                t.column("trashed_at", .datetime)
            }
            try db.create(table: "setting") { t in
                t.primaryKey("key", .text)
                t.column("value_json", .text).notNull()
                t.column("updated_at", .datetime).notNull()
            }
        }
        m.registerMigration("v2_lessons_calendar") { db in
            try db.create(table: "lesson") { t in
                t.primaryKey("id", .text)
                t.column("subject_id", .text).notNull().indexed().references("subject", onDelete: .cascade)
                t.column("number", .integer).notNull()
                t.column("title", .text).notNull()
                t.column("lecture_date", .date)
                t.column("status", .text).notNull().defaults(to: "draft")
                t.column("created_at", .datetime).notNull()
                t.column("updated_at", .datetime).notNull()
                t.column("trashed_at", .datetime)
            }
            try db.create(index: "lesson_subject_number", on: "lesson", columns: ["subject_id", "number"])
            try db.create(table: "calendar_item") { t in
                t.primaryKey("id", .text)
                t.column("subject_id", .text).indexed().references("subject", onDelete: .cascade)
                t.column("kind", .text).notNull()
                t.column("title", .text).notNull()
                t.column("due_at", .datetime).notNull()
                t.column("notes", .text).notNull().defaults(to: "")
                t.column("created_at", .datetime).notNull()
                t.column("updated_at", .datetime).notNull()
            }
            try db.create(index: "calendar_item_due", on: "calendar_item", columns: ["due_at"])
        }
        m.registerMigration("v3_import_pipeline") { db in
            // Originals and their derived renders. Paths are relative to the data root.
            try db.create(table: "source_document") { t in
                t.primaryKey("id", .text)
                t.column("sha256", .text).notNull().unique()
                t.column("format", .text).notNull()
                t.column("original_filename", .text).notNull()
                t.column("byte_size", .integer).notNull()
                t.column("page_count", .integer).notNull()
                t.column("stored_path", .text).notNull()
                t.column("imported_at", .datetime).notNull()
            }
            try db.create(table: "source_page") { t in
                t.primaryKey("id", .text)
                t.column("document_id", .text).notNull().indexed().references("source_document", onDelete: .cascade)
                t.column("page_index", .integer).notNull()
                t.column("width_pt", .double).notNull()
                t.column("height_pt", .double).notNull()
                t.column("phash", .integer)
                t.column("text_layer", .text)
                t.column("overview_path", .text)
                t.uniqueKey(["document_id", "page_index"])
            }
            try db.create(table: "source_segment") { t in
                t.primaryKey("id", .text)
                t.column("page_id", .text).notNull().indexed().references("source_page", onDelete: .cascade)
                t.column("segment_index", .integer).notNull()
                t.column("rect_x", .double).notNull()
                t.column("rect_y", .double).notNull()
                t.column("rect_w", .double).notNull()
                t.column("rect_h", .double).notNull()
                t.column("render_path", .text).notNull()
                t.column("pixel_w", .integer).notNull()
                t.column("pixel_h", .integer).notNull()
                t.uniqueKey(["page_id", "segment_index"])
            }
            // Persistent work queue. Steps are idempotent: a step's output is committed together with its status.
            try db.create(table: "agent_task") { t in
                t.primaryKey("id", .text)
                t.column("kind", .text).notNull()
                t.column("title", .text).notNull()
                t.column("status", .text).notNull()
                t.column("priority", .integer).notNull().defaults(to: 0)
                t.column("progress", .double).notNull().defaults(to: 0)
                t.column("payload_json", .text).notNull().defaults(to: "{}")
                t.column("next_action", .text)
                t.column("last_error", .text)
                t.column("attempts", .integer).notNull().defaults(to: 0)
                t.column("not_before", .datetime)
                t.column("idempotency_key", .text).notNull().unique()
                t.column("created_at", .datetime).notNull()
                t.column("updated_at", .datetime).notNull()
                t.column("completed_at", .datetime)
            }
            try db.create(table: "agent_task_step") { t in
                t.primaryKey("id", .text)
                t.column("task_id", .text).notNull().indexed().references("agent_task", onDelete: .cascade)
                t.column("key", .text).notNull()
                t.column("status", .text).notNull()
                t.column("attempts", .integer).notNull().defaults(to: 0)
                t.column("error", .text)
                t.column("started_at", .datetime)
                t.column("completed_at", .datetime)
                t.uniqueKey(["task_id", "key"])
            }
            try db.create(table: "import_item") { t in
                t.primaryKey("id", .text)
                t.column("document_id", .text).indexed().references("source_document")
                t.column("task_id", .text).references("agent_task", onDelete: .setNull)
                t.column("status", .text).notNull()
                t.column("display_name", .text).notNull()
                t.column("source_path", .text)                 // user file to ingest (only until ingested)
                t.column("pasted_text", .text)                 // pasted text to ingest (only until ingested)
                t.column("suggestion_json", .text)
                t.column("destination_json", .text)
                t.column("duplicate_of_import_id", .text)
                t.column("near_duplicates_json", .text)
                t.column("duplicate_acknowledged", .boolean).notNull().defaults(to: false)
                t.column("lesson_id", .text).references("lesson", onDelete: .setNull)
                t.column("error", .text)
                t.column("created_at", .datetime).notNull()
                t.column("updated_at", .datetime).notNull()
            }
            // pass 1 = transcription, 2 = independent math re-read, 0 = the user's reviewed version.
            try db.create(table: "segment_transcription") { t in
                t.primaryKey("id", .text)
                t.column("import_item_id", .text).notNull().indexed().references("import_item", onDelete: .cascade)
                t.column("segment_id", .text).notNull().references("source_segment", onDelete: .cascade)
                t.column("pass", .integer).notNull()
                t.column("model", .text)
                t.column("blocks_json", .text).notNull()
                t.column("created_at", .datetime).notNull()
                t.uniqueKey(["import_item_id", "segment_id", "pass"])
            }
            try db.create(table: "review_flag") { t in
                t.primaryKey("id", .text)
                t.column("import_item_id", .text).notNull().indexed().references("import_item", onDelete: .cascade)
                t.column("segment_id", .text).notNull()
                t.column("block_id", .text)
                t.column("kind", .text).notNull()
                t.column("explanation", .text).notNull()
                t.column("candidates_json", .text).notNull().defaults(to: "[]")
                t.column("status", .text).notNull()
                t.column("resolution", .text)
                t.column("created_at", .datetime).notNull()
                t.column("resolved_at", .datetime)
            }
            try db.create(table: "lesson_source") { t in
                t.column("lesson_id", .text).notNull().references("lesson", onDelete: .cascade)
                t.column("import_item_id", .text).notNull().references("import_item", onDelete: .cascade)
                t.primaryKey(["lesson_id", "import_item_id"])
            }
        }
        m.registerMigration("v4_lesson_content") { db in
            // Immutable versions: editing, composing or restoring always adds a row.
            try db.create(table: "lesson_version") { t in
                t.primaryKey("id", .text)
                t.column("lesson_id", .text).notNull().indexed().references("lesson", onDelete: .cascade)
                t.column("version_no", .integer).notNull()
                t.column("parent_version_id", .text)
                t.column("created_at", .datetime).notNull()
                t.column("created_by", .text).notNull()
                t.column("model_id", .text)
                t.column("lecture_json", .text).notNull()
                t.column("enrichment_json", .text).notNull()
                t.column("report_json", .text)
                t.column("note", .text)
                t.uniqueKey(["lesson_id", "version_no"])
            }
            try db.alter(table: "lesson") { t in t.add(column: "current_version_id", .text) }
            // Layer 3: the student's own notes. Never written by AI; independent of versions.
            try db.create(table: "personal_note") { t in
                t.primaryKey("id", .text)
                t.column("lesson_id", .text).notNull().indexed().references("lesson", onDelete: .cascade)
                t.column("anchor_block_id", .text)
                t.column("body", .text).notNull()
                t.column("created_at", .datetime).notNull()
                t.column("updated_at", .datetime).notNull()
            }
            try db.create(table: "highlight") { t in
                t.primaryKey("id", .text)
                t.column("lesson_id", .text).notNull().indexed().references("lesson", onDelete: .cascade)
                t.column("block_id", .text).notNull()
                t.column("color", .text).notNull()
                t.column("created_at", .datetime).notNull()
                t.uniqueKey(["lesson_id", "block_id"])
            }
            try db.create(table: "bookmark") { t in
                t.primaryKey("id", .text)
                t.column("lesson_id", .text).notNull().indexed().references("lesson", onDelete: .cascade)
                t.column("block_id", .text)
                t.column("label", .text).notNull()
                t.column("created_at", .datetime).notNull()
            }
            // Backfill: lessons approved before v4 get a faithful version from their approved transcriptions.
            // Self-contained SQL (no app code) so this migration stays valid as the code evolves.
            let links = try Row.fetchAll(db, sql: "SELECT lesson_id, import_item_id FROM lesson_source ORDER BY rowid")
            for link in links {
                let lessonId: String = link["lesson_id"], importId: String = link["import_item_id"]
                let segments = try Row.fetchAll(db, sql: """
                    SELECT s.id FROM source_segment s JOIN source_page p ON p.id = s.page_id
                    JOIN import_item i ON i.document_id = p.document_id WHERE i.id = ? ORDER BY p.page_index, s.segment_index
                    """, arguments: [importId]).map { $0["id"] as String }
                var ordered: [(String, [ExtractedBlock])] = []
                for seg in segments {
                    let json = try String.fetchOne(db, sql: """
                        SELECT blocks_json FROM segment_transcription WHERE import_item_id = ? AND segment_id = ? AND pass IN (0, 1)
                        ORDER BY pass LIMIT 1
                        """, arguments: [importId, seg])
                    let blocks = json.flatMap { try? JSONDecoder.neurova.decode([ExtractedBlock].self, from: Data($0.utf8)) } ?? []
                    ordered.append((seg, blocks))
                }
                let existing = try Row.fetchOne(db, sql: """
                    SELECT v.lecture_json FROM lesson_version v JOIN lesson l ON l.current_version_id = v.id WHERE l.id = ?
                    """, arguments: [lessonId]).flatMap { try? JSONDecoder.neurova.decode(LectureLayer.self, from: Data(($0["lecture_json"] as String).utf8)) }
                let lecture = ContentRules.faithfulLayer(importId: importId, segments: ordered.map { (segmentId: $0.0, blocks: $0.1) }, appendTo: existing)
                let number = (try Int.fetchOne(db, sql: "SELECT MAX(version_no) FROM lesson_version WHERE lesson_id = ?", arguments: [lessonId]) ?? 0) + 1
                let versionId = UUID().uuidString
                try db.execute(sql: """
                    INSERT INTO lesson_version(id, lesson_id, version_no, created_at, created_by, lecture_json, enrichment_json, note)
                    VALUES (?, ?, ?, ?, 'import', ?, '{"blocks":[]}', 'backfill')
                    """, arguments: [versionId, lessonId, number, Date(), String(decoding: try JSONEncoder.neurova.encode(lecture), as: UTF8.self)])
                try db.execute(sql: "UPDATE lesson SET current_version_id = ? WHERE id = ?", arguments: [versionId, lessonId])
            }
        }
        m.registerMigration("v5_agent_chat") { db in
            try db.create(table: "shift") { t in
                t.primaryKey("id", .text)
                t.column("started_at", .datetime).notNull()
                t.column("ended_at", .datetime)
                t.column("status", .text).notNull()
                t.column("report_json", .text)
            }
            try db.create(table: "agent_memory") { t in
                t.primaryKey("id", .text)
                t.column("kind", .text).notNull()
                t.column("content", .text).notNull()
                t.column("source", .text).notNull()
                t.column("subject_id", .text).indexed().references("subject", onDelete: .cascade)
                t.column("created_at", .datetime).notNull()
                t.column("updated_at", .datetime).notNull()
            }
            try db.create(table: "chat_thread") { t in
                t.primaryKey("id", .text)
                t.column("scope", .text).notNull()
                t.column("lesson_id", .text).indexed().references("lesson", onDelete: .cascade)
                t.column("subject_id", .text).indexed().references("subject", onDelete: .cascade)
                t.column("created_at", .datetime).notNull()
                t.column("updated_at", .datetime).notNull()
                t.column("archived_at", .datetime)
            }
            // One live conversation per lesson / subject / global; older ones are archived, never deleted.
            try db.execute(sql: """
                CREATE UNIQUE INDEX chat_thread_live ON chat_thread(scope, COALESCE(lesson_id, subject_id, ''))
                WHERE archived_at IS NULL
                """)
            try db.create(table: "chat_message") { t in
                t.primaryKey("id", .text)
                t.column("thread_id", .text).notNull().indexed().references("chat_thread", onDelete: .cascade)
                t.column("role", .text).notNull()
                t.column("text", .text).notNull()
                t.column("segments_json", .text).notNull().defaults(to: "[]")
                t.column("proposals_json", .text).notNull().defaults(to: "[]")
                t.column("status", .text).notNull()
                t.column("error", .text)
                t.column("model", .text)
                t.column("created_at", .datetime).notNull()
            }
        }
        m.registerMigration("v6_learning") { db in
            try db.create(table: "topic") { t in
                t.primaryKey("id", .text)
                t.column("subject_id", .text).notNull().indexed().references("subject", onDelete: .cascade)
                t.column("name", .text).notNull()
                t.column("key", .text).notNull()
                t.uniqueKey(["subject_id", "key"])
            }
            try db.create(table: "card") { t in
                t.primaryKey("id", .text)
                t.column("subject_id", .text).notNull().indexed().references("subject", onDelete: .cascade)
                t.column("lesson_id", .text).notNull().indexed().references("lesson", onDelete: .cascade)
                t.column("block_id", .text).notNull()
                t.column("front", .text).notNull()
                t.column("back", .text).notNull()
                t.column("front_key", .text).notNull()           // normalized front, for duplicate detection
                t.column("topic_id", .text).references("topic", onDelete: .setNull)
                t.column("origin", .text).notNull()
                t.column("task_id", .text)
                t.column("created_at", .datetime).notNull()
                t.column("updated_at", .datetime).notNull()
                t.column("suspended_at", .datetime)
                t.column("deleted_at", .datetime)
                // FSRS memory state (a cache of the review log, rebuildable from it)
                t.column("state", .integer).notNull().defaults(to: 1)
                t.column("step", .integer)
                t.column("stability", .double)
                t.column("difficulty", .double)
                t.column("due_at", .datetime).notNull().indexed()
                t.column("last_review_at", .datetime)
                t.column("reps", .integer).notNull().defaults(to: 0)
                t.column("lapses", .integer).notNull().defaults(to: 0)
            }
            try db.create(table: "review_log") { t in
                t.primaryKey("id", .text)
                t.column("card_id", .text).notNull().indexed().references("card", onDelete: .cascade)
                t.column("rating", .integer).notNull()
                t.column("reviewed_at", .datetime).notNull().indexed()
                t.column("state_before", .integer).notNull()
                t.column("state_after", .integer).notNull()
                t.column("stability_after", .double).notNull()
                t.column("difficulty_after", .double).notNull()
                t.column("due_after", .datetime).notNull()
                t.column("duration_ms", .integer)
            }
            try db.create(table: "quiz") { t in
                t.primaryKey("id", .text)
                t.column("subject_id", .text).notNull().indexed().references("subject", onDelete: .cascade)
                t.column("title", .text).notNull()
                t.column("lesson_ids_json", .text).notNull()
                t.column("status", .text).notNull()
                t.column("task_id", .text)
                t.column("created_at", .datetime).notNull()
                t.column("deleted_at", .datetime)
            }
            try db.create(table: "quiz_question") { t in
                t.primaryKey("id", .text)
                t.column("quiz_id", .text).notNull().indexed().references("quiz", onDelete: .cascade)
                t.column("ordinal", .integer).notNull()
                t.column("kind", .text).notNull()
                t.column("prompt", .text).notNull()
                t.column("options_json", .text).notNull().defaults(to: "[]")
                t.column("answer_index", .integer)
                t.column("answer_bool", .boolean)
                t.column("answer_text", .text)
                t.column("explanation", .text).notNull()
                t.column("lesson_id", .text).notNull().references("lesson", onDelete: .cascade)
                t.column("block_id", .text).notNull()
                t.column("topic_id", .text).references("topic", onDelete: .setNull)
            }
            try db.create(table: "quiz_attempt") { t in
                t.primaryKey("id", .text)
                t.column("quiz_id", .text).notNull().indexed().references("quiz", onDelete: .cascade)
                t.column("started_at", .datetime).notNull()
                t.column("finished_at", .datetime)
            }
            try db.create(table: "quiz_answer") { t in
                t.primaryKey("id", .text)
                t.column("attempt_id", .text).notNull().indexed().references("quiz_attempt", onDelete: .cascade)
                t.column("question_id", .text).notNull().references("quiz_question", onDelete: .cascade)
                t.column("response", .text).notNull()
                t.column("score", .double).notNull()
                t.column("feedback", .text)
                t.column("evaluated_by", .text).notNull()
                t.column("answered_at", .datetime).notNull().indexed()
                t.uniqueKey(["attempt_id", "question_id"])
            }
            try db.create(table: "activity_event") { t in
                t.primaryKey("id", .text)
                t.column("kind", .text).notNull()                // lesson_read | card_review | quiz_answer
                t.column("subject_id", .text).notNull().indexed().references("subject", onDelete: .cascade)
                t.column("lesson_id", .text).references("lesson", onDelete: .setNull)
                t.column("ref_id", .text)
                t.column("at", .datetime).notNull().indexed()
            }
            try db.create(table: "study_generation") { t in
                t.primaryKey("task_id", .text)
                t.column("kind", .text).notNull()                // cards | quiz
                t.column("subject_id", .text).notNull().references("subject", onDelete: .cascade)
                t.column("report_json", .text).notNull().defaults(to: "{}")
                t.column("created_at", .datetime).notNull()
                t.column("finished_at", .datetime)
            }
        }
        m.registerMigration("v7_exam_prep") { db in
            try db.create(table: "exam_prep") { t in
                t.primaryKey("id", .text)
                t.column("subject_id", .text).notNull().indexed().references("subject", onDelete: .cascade)
                t.column("calendar_item_id", .text).references("calendar_item", onDelete: .setNull)
                t.column("title", .text).notNull()
                t.column("lesson_ids_json", .text).notNull()
                t.column("created_at", .datetime).notNull()
                t.column("deleted_at", .datetime)
            }
            // Each (re)generation is a new immutable document row; the newest ready one is shown.
            try db.create(table: "exam_prep_doc") { t in
                t.primaryKey("id", .text)
                t.column("prep_id", .text).notNull().indexed().references("exam_prep", onDelete: .cascade)
                t.column("task_id", .text)
                t.column("status", .text).notNull()
                t.column("doc_json", .text)
                t.column("report_json", .text)
                t.column("created_at", .datetime).notNull()
            }
            try db.alter(table: "quiz") { t in
                t.add(column: "kind", .text).notNull().defaults(to: "quiz")
                t.add(column: "exam_prep_id", .text).references("exam_prep", onDelete: .setNull)
            }
        }
        m.registerMigration("v8_search_planner") { db in
            // Full-text index over every entity. `body` holds normalized text (Persian variants, ZWNJ, digits unified);
            // `display` keeps the original text for snippets. Rebuilt from the source tables, never edited directly.
            try db.execute(sql: """
                CREATE VIRTUAL TABLE search_index USING fts5(
                  kind UNINDEXED, ref_id UNINDEXED, subject_id UNINDEXED, lesson_id UNINDEXED,
                  title, body, display UNINDEXED,
                  tokenize = 'unicode61 remove_diacritics 2')
                """)
            try db.create(table: "availability") { t in
                t.primaryKey("weekday", .integer)                 // Calendar weekday: 1 = Sunday … 7 = Saturday
                t.column("minutes", .integer).notNull()
            }
            try db.alter(table: "calendar_item") { t in
                t.add(column: "estimate_minutes", .integer)
                t.add(column: "completed_at", .datetime)
                t.add(column: "external_ref", .text)
            }
            try db.create(table: "study_plan") { t in
                t.primaryKey("id", .text)
                t.column("created_at", .datetime).notNull()
                t.column("status", .text).notNull()               // active | archived
                t.column("first_day", .text).notNull()            // yyyy-MM-dd
                t.column("days", .integer).notNull()
                t.column("report_json", .text).notNull().defaults(to: "{}")
            }
            try db.create(table: "study_plan_item") { t in
                t.primaryKey("id", .text)
                t.column("plan_id", .text).notNull().indexed().references("study_plan", onDelete: .cascade)
                t.column("day", .text).notNull().indexed()        // yyyy-MM-dd (local)
                t.column("subject_id", .text).references("subject", onDelete: .cascade)
                t.column("kind", .text).notNull()
                t.column("ref_id", .text)
                t.column("title", .text).notNull()
                t.column("minutes", .integer).notNull()
                t.column("sort", .integer).notNull()
                t.column("deadline_day", .text)                   // last allowed day, if bound to a deadline
                t.column("done_at", .datetime)
                t.column("external_ref", .text)
            }
        }
        m.registerMigration("v9_question_skill") { db in
            // What each question tests (recall / understand / apply / analyze), to show the student where the gaps are.
            // Additive: older questions keep NULL.
            try db.alter(table: "quiz_question") { t in t.add(column: "skill", .text) }
        }
        return m
    }
}

// MARK: Record conformances (snake_case columns)

extension Campus: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "campus"
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
}

extension Term: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "term"
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
}

extension Subject: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "subject"
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
}

extension Lesson: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "lesson"
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
}

extension CalendarItem: FetchableRecord, PersistableRecord {
    public static let databaseTableName = "calendar_item"
    public static let databaseColumnDecodingStrategy = DatabaseColumnDecodingStrategy.convertFromSnakeCase
    public static let databaseColumnEncodingStrategy = DatabaseColumnEncodingStrategy.convertToSnakeCase
}
