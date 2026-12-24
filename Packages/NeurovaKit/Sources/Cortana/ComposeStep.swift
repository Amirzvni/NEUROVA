import ClaudeEngine
import Foundation
import GRDB
import NeurovaDomain
import NeurovaStore

/// CORTANA organizes an approved lesson into a polished version. The validator guarantees the
/// student's content is preserved; the result is a new version the user can compare or undo.
extension ImportPipeline {
    struct ComposePayload: Decodable { var lessonId: String; var fromVersion: String? }

    func runCompose(_ task: AgentTask) async {
        do {
            guard let payload = try? JSONDecoder().decode(ComposePayload.self, from: Data(task.payloadJSON.utf8)) else {
                try tasks.update(task.id, status: .completed, lastError: "bad payload", now: clock()); return
            }
            if try tasks.completedSteps(task.id).contains("compose") {
                try tasks.update(task.id, status: .completed, progress: 1, now: clock()); return
            }
            let lessons = LessonContentRepository(database)
            guard let reading = try lessons.reading(payload.lessonId), let version = reading.version else {
                try tasks.update(task.id, status: .completed, lastError: "lesson gone", now: clock()); return   // trashed/deleted
            }
            // The lesson changed since this was queued. Step aside only if another organizing job will handle it, or
            // CORTANA already organized the newest version; if the student edited it, organize their version (D73).
            if let from = payload.fromVersion, from != version.id {
                let otherCompose = try dbWrite { db in
                    try Bool.fetchOne(db, sql: """
                        SELECT 1 FROM agent_task WHERE kind = 'compose' AND id != ? AND status IN ('pending', 'in_progress')
                          AND payload_json LIKE ?
                        """, arguments: [task.id, "%\"\(payload.lessonId)\"%"]) == true
                }
                if otherCompose || version.createdBy == .cortana {
                    try tasks.update(task.id, status: .completed, nextAction: nil, lastError: "superseded by a newer version", now: clock()); return
                }
            }
            let units = ComposeUnit.from(version.lecture)
            guard !units.isEmpty else {
                try dbWrite { try TaskRepository.completeStep($0, task.id, "compose", now: self.clock()) }
                try tasks.update(task.id, status: .completed, progress: 1, now: clock()); return
            }

            var content: [ContentPart] = []
            for path in try overviewPaths(for: version.lecture).prefix(2) {
                if let data = try? Data(contentsOf: absolute(path)) { content.append(.image(data, mediaType: mediaType(path))) }
            }
            let unitLines = units.map { u -> String in
                var obj: [String: Any] = ["id": u.id, "type": u.type.rawValue, "lang": u.lang.rawValue, "text": u.text]
                if let latex = u.latex { obj["latex"] = latex }
                let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data()
                return String(decoding: data, as: UTF8.self)
            }.joined(separator: "\n")
            let titles = version.lecture.sections.compactMap(\.title)
            content.append(.text("""
                Lesson: \(reading.lesson.number). \(reading.lesson.title) — subject: \(reading.subjectName)
                Existing section titles (hints): \(titles.joined(separator: " | "))
                \(content.isEmpty ? "" : "The images are overviews of the original handwritten pages (context only).\n")
                <document>
                \(unitLines)
                </document>
                Organize these units into the lesson. Use every unit id exactly once.
                """))

            guard let out = try await callAI(task, step: "compose", importId: nil, system: Prompts.composeSystem,
                                             content: content, schema: Prompts.composeSchema, timeout: 900) else { return }
            guard var proposal = try decodeOrRetry(task, "compose", nil, { try OutputDecoder.composition(out.json) }) else { return }
            // Lines the student corrected are theirs: CORTANA may move them, never rewrite them (D73).
            let editedBlocks = try studentEditedBlocks(lessonId: payload.lessonId, current: version)
            let edited = Set(version.lecture.blocks.enumerated().filter { editedBlocks.contains($0.element.id) }.map { "u\($0.offset + 1)" })
            if !edited.isEmpty {
                proposal.sections = proposal.sections.map { s in
                    var s = s
                    s.blocks = s.blocks.map { b in
                        guard !b.verbatim, b.from.contains(where: edited.contains) else { return b }
                        var b = b; b.verbatim = true; return b
                    }
                    return s
                }
            }
            let (lecture, enrichment, report) = CompositionValidator.build(units: units, sections: proposal.sections,
                                                                           enrichment: proposal.enrichment, styles: proposal.styles,
                                                                           visuals: proposal.visuals, checkpoints: proposal.checkpoints)
            let now = clock()
            let committed: Bool = try dbWrite { db in
                let current = try String.fetchOne(db, sql: "SELECT current_version_id FROM lesson WHERE id = ? AND trashed_at IS NULL",
                                                   arguments: [payload.lessonId])
                guard let current else {                                // lesson trashed meanwhile: nothing to do
                    try TaskRepository.completeStep(db, task.id, "compose", now: now)
                    try TaskRepository.update(db, task.id, status: .completed, progress: 1, now: now)
                    return true
                }
                // The student edited the lesson while CORTANA worked: never overwrite it, and never just give up
                // either (that left lessons without visuals or teaching). Organize again from the newest version (D73).
                guard current == version.id else {
                    try TaskRepository.update(db, task.id, status: .pending, now: now)
                    return false
                }
                try LessonContentRepository.addVersion(db, lessonId: payload.lessonId, lecture: lecture, enrichment: enrichment,
                                                       by: .cortana, model: out.model, report: report, now: now)
                // Then CORTANA teaches: roadmap, deeper explanations, worked examples (D65).
                try TaskRepository.insert(db, kind: "teach", title: try TaskRepository.lessonTitle(db, payload.lessonId), payloadJSON: #"{"lessonId":"\#(payload.lessonId)"}"#,
                                          idempotencyKey: "teach:after:\(version.id)", now: now)
                try TaskRepository.completeStep(db, task.id, "compose", now: now)
                try TaskRepository.update(db, task.id, status: .completed, progress: 1, now: now)
                return true
            }
            if committed { cleanupJobDirectory(task.id) }
        } catch {
            try? tasks.update(task.id, status: .blocked, nextAction: "user:retry", lastError: Self.message(for: error), now: clock())
        }
    }

    /// Page overviews of the imports a lesson's content came from (for merging fragments split across tiles).
    func overviewPaths(for lecture: LectureLayer) throws -> [String] {
        let segmentIds = Array(Set(lecture.blocks.flatMap { $0.sources.map(\.segmentId) }))
        guard !segmentIds.isEmpty else { return [] }
        return try database.writer.read { db in
            let placeholders = segmentIds.map { _ in "?" }.joined(separator: ",")
            return try String.fetchAll(db, sql: """
                SELECT DISTINCT p.overview_path FROM source_segment s JOIN source_page p ON p.id = s.page_id
                WHERE s.id IN (\(placeholders)) AND p.overview_path IS NOT NULL ORDER BY p.page_index
                """, arguments: StatementArguments(segmentIds))
        }
    }

    /// Lessons whose current version predates CORTANA's design layer get designed in the background (a new version;
    /// nothing is overwritten). Versions the student wrote are left alone. Returns how many were queued.
    @discardableResult
    public func designLegacyLessons() throws -> Int {
        try dbWrite { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT l.id AS lesson_id, v.id AS version_id, v.enrichment_json FROM lesson l
                JOIN lesson_version v ON v.id = l.current_version_id
                WHERE l.trashed_at IS NULL AND v.created_by IN ('import', 'cortana', 'user', 'restore')
                """)
            var queued = 0
            for row in rows {
                let json: String? = row["enrichment_json"]
                let layer = json.flatMap { try? JSONDecoder().decode(EnrichmentLayer.self, from: Data($0.utf8)) }
                guard layer?.design == nil else { continue }
                let lessonId: String = row["lesson_id"], versionId: String = row["version_id"]
                // Already being organized (e.g. a fresh import): that compose designs it.
                let busy = try Bool.fetchOne(db, sql: """
                    SELECT 1 FROM agent_task WHERE kind = 'compose' AND status NOT IN ('completed', 'cancelled') AND payload_json LIKE ?
                    """, arguments: ["%\(lessonId)%"]) == true
                if busy { continue }
                // The idempotency key makes this a no-op on later launches (and next to an import's own compose task).
                let before = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM agent_task") ?? 0
                try TaskRepository.insert(db, kind: "compose", title: try TaskRepository.lessonTitle(db, lessonId),
                                          payloadJSON: #"{"lessonId":"\#(lessonId)","fromVersion":"\#(versionId)"}"#,
                                          idempotencyKey: "design:\(versionId)", priority: Self.backgroundPriority, now: self.clock())
                if try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM agent_task") ?? 0 > before { queued += 1 }
            }
            return queued
        }
    }

    /// User asked to organize again (e.g. after it was blocked, or to redo it).
    public func recompose(lessonId: String) throws {
        try dbWrite { db in
            guard let version = try String.fetchOne(db, sql: "SELECT current_version_id FROM lesson WHERE id = ?", arguments: [lessonId]) else { return }
            let key = "compose:\(version):\(Int(self.clock().timeIntervalSince1970))"
            try TaskRepository.insert(db, kind: "compose", title: try TaskRepository.lessonTitle(db, lessonId),
                                      payloadJSON: #"{"lessonId":"\#(lessonId)","fromVersion":"\#(version)"}"#,
                                      idempotencyKey: key, priority: 1, now: self.clock())
        }
    }
}

extension ImportPipeline {
    /// Blocks whose text the student changed: compared with the newest version CORTANA or an import made.
    func studentEditedBlocks(lessonId: String, current: LessonVersion) throws -> Set<String> {
        guard current.createdBy == .user || current.createdBy == .restore else { return [] }
        guard let base = try LessonContentRepository(database).versions(lessonId)
            .first(where: { $0.createdBy == .cortana || $0.createdBy == .import }) else { return [] }
        let before = Dictionary(base.lecture.blocks.map { ($0.id, ($0.text, $0.latex)) }, uniquingKeysWith: { a, _ in a })
        return Set(current.lecture.blocks.filter { b in before[b.id].map { $0.0 != b.text || $0.1 != b.latex } ?? true }.map(\.id))
    }
}
