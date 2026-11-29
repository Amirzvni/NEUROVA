import ClaudeEngine
import Foundation
import NeurovaDomain
import NeurovaImport
import NeurovaStore
import GRDB
import os

/// Runs import tasks step by step. Every step's output is committed together with the step's completion,
/// so after a crash or quit the pipeline resumes exactly where it stopped and never repeats finished work.
///
/// All reading of the notes is done by Claude (vision) through Claude Code. There is no OCR.
public actor ImportPipeline {
    public typealias ModelProvider = @Sendable () async -> String?

    private static let log = Logger(subsystem: "app.neurova", category: "pipeline")

    let database: AppDatabase
    let paths: AppPaths
    let ai: any StructuredAI
    let modelProvider: ModelProvider
    /// Language for CORTANA's explanations (reasons, uncertainty notes), e.g. "Persian" or "English".
    let replyLanguage: @Sendable () async -> String
    let clock: @Sendable () -> Date
    let ingest: IngestService

    /// Testing hook: stop after this many steps, as if the app was killed.
    var stepBudget: Int?

    public init(database: AppDatabase, paths: AppPaths, ai: any StructuredAI,
                modelProvider: @escaping ModelProvider, replyLanguage: @escaping @Sendable () async -> String = { "English" },
                clock: @escaping @Sendable () -> Date = { Date() }) {
        self.database = database; self.paths = paths; self.ai = ai; self.modelProvider = modelProvider
        self.replyLanguage = replyLanguage; self.clock = clock
        self.ingest = IngestService(originals: OriginalStore(root: paths.originals), rendersRoot: paths.renders)
    }

    /// Synchronous, short transaction (step output + step completion together).
    nonisolated func dbWrite<T>(_ updates: (Database) throws -> T) throws -> T { try database.writer.write(updates) }

    var tasks: TaskRepository { TaskRepository(database) }
    var imports: ImportRepository { ImportRepository(database) }

    // MARK: Lifecycle

    func setStepBudget(_ n: Int?) { stepBudget = n }

    /// Processes runnable tasks until none is left (or the step budget is used up).
    /// Used by tests and tools; in the app the `ShiftManager` owns the work loop.
    public func runUntilIdle() async {
        while !Task.isCancelled, stepBudget.map({ $0 > 0 }) ?? true, let task = try? tasks.claimNext(now: clock()) {
            await run(task)
        }
    }

    /// Claude Code became available again (logged in, model fixed): resume tasks that were blocked on it.
    public func resumeBlockedAI() {
        try? database.writer.write { db in
            try db.execute(sql: "UPDATE agent_task SET status = 'pending', not_before = NULL WHERE status = 'blocked' AND next_action LIKE 'ai:%'")
            try db.execute(sql: "UPDATE agent_task SET not_before = NULL WHERE status = 'pending' AND next_action LIKE 'retry:%'")
        }
    }

    /// User asked to retry a failed import.
    public func retry(importId: String) throws {
        guard let item = try imports.item(importId), let taskId = item.taskId else { return }
        try dbWrite { db in
            try db.execute(sql: "UPDATE agent_task_step SET status = 'pending', attempts = 0 WHERE task_id = ? AND status = 'failed'", arguments: [taskId])
            try TaskRepository.update(db, taskId, status: .pending, now: clock())
            let next: ImportStatus = item.documentId == nil ? .queued : (item.destination == nil ? .routing : .transcribing)
            try db.execute(sql: "UPDATE import_item SET status = ?, error = NULL WHERE id = ?", arguments: [next.rawValue, importId])
        }
    }

    // MARK: Task execution

    enum Outcome { case proceed, yield }

    public func run(_ task: AgentTask, shouldStop: @escaping @Sendable () -> Bool = { false }) async {
        if task.kind == "compose" { await runCompose(task); return }
        if task.kind == "cards" { await runCards(task, shouldStop: shouldStop); return }
        if task.kind == "quiz" { await runQuiz(task, shouldStop: shouldStop); return }
        if task.kind == "revision" { await runRevision(task, shouldStop: shouldStop); return }
        guard task.kind == "import" else {
            // Never mark work we don't know how to do as completed.
            try? tasks.update(task.id, status: .blocked, nextAction: NextAction.retryAfterError.rawValue,
                              lastError: "unsupported task kind", now: clock())
            return
        }
        guard let item = try? imports.itemForTask(task.id) else {
            // The import itself is gone (discarded and removed): there is nothing left to do.
            try? tasks.update(task.id, status: .completed, now: clock())
            return
        }
        if item.status.isClosed { try? tasks.update(task.id, status: .completed, now: clock()); return }
        do {
            // Re-plan after every step: segments only exist once ingest has run.
            var lastKey: String?
            while true {
                let done = try tasks.completedSteps(task.id)
                guard let step = try plan(for: item.id, completed: done).first(where: { !done.contains($0.key) }) else { break }
                guard step.key != lastKey else { throw ImportError.unreadable("step \(step.key) did not complete") }
                lastKey = step.key
                // End Shift / pause: stop between steps. Completed steps are committed, so nothing is lost or repeated.
                if shouldStop() || Task.isCancelled { try? tasks.update(task.id, status: .pending, now: clock()); return }
                if let b = stepBudget { if b <= 0 { try? tasks.update(task.id, status: .pending, now: clock()); return }; stepBudget = b - 1 }
                switch try await execute(step, task: task, importId: item.id) {
                case .proceed: continue
                case .yield: return
                }
            }
            try tasks.update(task.id, status: .completed, nextAction: nil, progress: 1, now: clock())
            cleanupJobDirectory(task.id)
        } catch {
            Self.log.error("task failed: \(String(describing: error), privacy: .private)")
            try? imports.setStatus(item.id, .failed, error: Self.message(for: error), now: clock())
            try? tasks.update(task.id, status: .blocked, nextAction: "user:retry", lastError: String(describing: error).prefix(300).description, now: clock())
        }
    }

    struct Step: Equatable { var key: String; var kind: Kind
        enum Kind: Equatable { case ingest, duplicateGate, route, destinationGate, transcribe(String), verify(String), finalize }
    }

    /// The step list depends on what is known so far (segments exist only after ingest).
    func plan(for importId: String, completed: Set<String>) throws -> [Step] {
        var steps = [Step(key: "ingest", kind: .ingest), Step(key: "gate:duplicate", kind: .duplicateGate),
                     Step(key: "route", kind: .route), Step(key: "gate:destination", kind: .destinationGate)]
        if let detail = try imports.detail(importId) {
            for s in detail.segments { steps.append(Step(key: "transcribe:\(s.id)", kind: .transcribe(s.id))) }
            for s in detail.segments { steps.append(Step(key: "verify:\(s.id)", kind: .verify(s.id))) }
        }
        steps.append(Step(key: "finalize", kind: .finalize))
        return steps
    }

    func execute(_ step: Step, task: AgentTask, importId: String) async throws -> Outcome {
        switch step.kind {
        case .ingest: return try await runIngest(task, importId)
        case .duplicateGate: return try duplicateGate(task, importId)
        case .route: return try await runRoute(task, importId)
        case .destinationGate: return try destinationGate(task, importId)
        case .transcribe(let segmentId): return try await runTranscribe(task, importId, segmentId)
        case .verify(let segmentId): return try await runVerify(task, importId, segmentId)
        case .finalize: return try finalize(task, importId)
        }
    }

    // MARK: Steps

    func runIngest(_ task: AgentTask, _ importId: String) async throws -> Outcome {
        guard let item = try imports.item(importId) else { return .yield }
        try imports.setStatus(importId, .ingesting, now: clock())
        try tasks.beginStep(task.id, "ingest", now: clock())
        let service = ingest
        let result: IngestResult
        if let path = item.sourcePath {
            let url = URL(fileURLWithPath: path)
            guard FileManager.default.isReadableFile(atPath: path) else {
                throw ImportError.unreadable("The file is no longer at its original location. Import it again.")
            }
            result = try await Task.detached(priority: .utility) { try service.ingest(fileAt: url) }.value
        } else if let text = item.pastedText {
            let title = item.displayName
            result = try await Task.detached(priority: .utility) { try service.ingest(text: text, title: title) }.value
        } else if item.documentId != nil {
            // Already recorded (resumed after the step's commit raced a crash) — nothing to do.
            try dbWrite { try TaskRepository.completeStep($0, task.id, "ingest", now: self.clock()) }
            return .proceed
        } else {
            throw ImportError.unreadable("nothing to import")
        }
        let record = makeRecord(result)
        let now = clock()
        try dbWrite { db in
            try ImportRepository.recordIngest(db, importId: importId, record, now: now)
            try TaskRepository.completeStep(db, task.id, "ingest", now: now)
        }
        return .proceed
    }

    func makeRecord(_ r: IngestResult) -> ImportRepository.IngestRecord {
        func rel(_ url: URL?) -> String? { url.map { relativePath($0) } }
        return ImportRepository.IngestRecord(
            sha256: r.original.sha256, format: r.original.format.rawValue, originalFilename: r.originalFilename,
            byteSize: r.original.byteSize, storedPath: relativePath(r.original.url),
            pages: r.pages.map { p in
                var segments = p.segments.map {
                    ImportRepository.IngestRecord.Segment(index: $0.index, rect: $0.rect, renderPath: relativePath($0.renderPath),
                                                          pixelWidth: $0.pixelWidth, pixelHeight: $0.pixelHeight)
                }
                if segments.isEmpty, p.textLayer != nil {   // typed text: one virtual segment, no image
                    segments = [.init(index: 0, rect: .full, renderPath: "", pixelWidth: 0, pixelHeight: 0)]
                }
                return .init(index: p.index, width: p.widthPoints, height: p.heightPoints, phash: p.perceptualHash,
                             textLayer: p.textLayer, overviewPath: rel(p.overviewPath), segments: segments)
            })
    }

    func duplicateGate(_ task: AgentTask, _ importId: String) throws -> Outcome {
        guard let item = try imports.item(importId) else { return .yield }
        if item.duplicateOfImportId != nil, !item.duplicateAcknowledged {
            try dbWrite { db in
                try db.execute(sql: "UPDATE import_item SET status = 'duplicate', updated_at = ? WHERE id = ?", arguments: [clock(), importId])
                try TaskRepository.update(db, task.id, status: .blocked, nextAction: "user:duplicate", now: clock())
            }
            return .yield
        }
        try dbWrite { try TaskRepository.completeStep($0, task.id, "gate:duplicate", now: self.clock()) }
        return .proceed
    }

    func runRoute(_ task: AgentTask, _ importId: String) async throws -> Outcome {
        guard let detail = try imports.detail(importId) else { return .yield }
        if detail.item.destination != nil {          // the user already chose; no need to ask CORTANA
            try dbWrite { try TaskRepository.completeStep($0, task.id, "route", now: self.clock()) }
            return .proceed
        }
        try imports.setStatus(importId, .routing, now: clock())
        let library = try routingLibrary()
        var content: [ContentPart] = []
        for page in detail.pages.prefix(2) {
            if let p = page.overviewPath, let data = try? Data(contentsOf: absolute(p)) { content.append(.image(data, mediaType: mediaType(p))) }
        }
        if let text = detail.pages.first?.textLayer {
            content.append(.text("<document>\n\(String(text.prefix(4000)))\n</document>"))
        }
        content.append(.text("""
            File name: \(detail.item.displayName)
            Student's library (JSON):
            \(library.json)
            Suggest where these notes belong. Write "reason" in \(await replyLanguage()).
            """))
        let schema = Prompts.routeSchema(subjectIds: library.subjectIds, lessonIds: library.lessonIds)
        guard let out = try await callAI(task, step: "route", importId: importId, system: Prompts.routeSystem,
                                         content: content, schema: schema, timeout: 180) else { return .yield }
        guard let suggestion = try decodeOrRetry(task, "route", importId, {
            try OutputDecoder.route(out.json, subjectIds: Set(library.subjectIds), lessonIds: Set(library.lessonIds))
        }) else { return .yield }
        try dbWrite { db in
            try ImportRepository.saveSuggestion(db, importId: importId, suggestion, now: clock())
            try TaskRepository.completeStep(db, task.id, "route", now: clock())
        }
        return .proceed
    }

    func destinationGate(_ task: AgentTask, _ importId: String) throws -> Outcome {
        guard let item = try imports.item(importId) else { return .yield }
        if item.destination == nil {
            try dbWrite { db in
                try db.execute(sql: "UPDATE import_item SET status = 'awaiting_destination', error = NULL, updated_at = ? WHERE id = ?", arguments: [clock(), importId])
                try TaskRepository.update(db, task.id, status: .blocked, nextAction: "user:destination", now: clock())
            }
            return .yield
        }
        try dbWrite { db in
            try db.execute(sql: "UPDATE import_item SET status = 'transcribing', error = NULL, updated_at = ? WHERE id = ?", arguments: [clock(), importId])
            try TaskRepository.completeStep(db, task.id, "gate:destination", now: clock())
        }
        return .proceed
    }

    func runTranscribe(_ task: AgentTask, _ importId: String, _ segmentId: String) async throws -> Outcome {
        guard let detail = try imports.detail(importId), let segment = detail.segments.first(where: { $0.id == segmentId }) else { return .yield }
        try imports.setStatus(importId, .transcribing, now: clock())
        let page = detail.pages.first { $0.id == segment.pageId }
        let pageSegments = detail.segments.filter { $0.pageId == segment.pageId }
        var content: [ContentPart] = []
        var context = "File: \(detail.item.displayName). Page \(segment.pageIndex + 1) of \(detail.pages.count)."
        if segment.renderPath.isEmpty {
            // Typed/pasted text.
            content.append(.text("<document>\n\(page?.textLayer ?? "")\n</document>"))
            context += " This is typed text, not handwriting: structure it into blocks without changing words; confidence is high unless it is garbled. Regions are not needed."
        } else {
            let tile = try ensureRender(segment, document: detail.document)
            content.append(.image(try Data(contentsOf: tile), mediaType: mediaType(segment.renderPath)))
            if pageSegments.count > 1, let overview = page?.overviewPath {
                content.append(.image(try IngestService.outlinedOverview(at: absolute(overview), highlight: segment.rect), mediaType: "image/jpeg"))
                context += " The first image is tile \(segment.segmentIndex + 1) of \(pageSegments.count) cut from a large board; the second image is the whole board with this tile outlined in red (context only)."
            }
            if let text = page?.textLayer {
                context += " The file also contains this embedded text for the page (may be partial):\n<document>\n\(String(text.prefix(3000)))\n</document>"
            }
        }
        content.append(.text(context + "\nTranscribe the notes in the first image into blocks. Write uncertainty reasons in \(await replyLanguage()) (keep the transcribed text itself exactly as written)."))
        guard let out = try await callAI(task, step: "transcribe:\(segmentId)", importId: importId, system: Prompts.transcribeSystem,
                                         content: content, schema: Prompts.transcribeSchema, timeout: 420) else { return .yield }
        let index = segmentIndexKey(detail, segment)
        guard let decoded = try decodeOrRetry(task, "transcribe:\(segmentId)", importId, {
            try OutputDecoder.transcription(out.json, segmentIndex: index)
        }) else { return .yield }
        let blocks = decoded.unreadable ? [] : decoded.blocks
        let total = Double(detail.segments.count)
        let done = Double((try? tasks.completedSteps(task.id).filter { $0.hasPrefix("transcribe:") }.count) ?? 0) + 1
        try dbWrite { db in
            try ImportRepository.saveTranscription(db, importId: importId, segmentId: segmentId, pass: 1, model: out.model, blocks: blocks, now: clock())
            if decoded.unreadable {   // remember for flagging
                try ImportRepository.saveTranscription(db, importId: importId, segmentId: segmentId, pass: 9, model: out.model, blocks: [], now: clock())
            }
            try TaskRepository.completeStep(db, task.id, "transcribe:\(segmentId)", now: clock())
            try db.execute(sql: "UPDATE agent_task SET progress = ? WHERE id = ?", arguments: [min(0.95, done / max(1, total) * 0.8), task.id])
        }
        return .proceed
    }

    func runVerify(_ task: AgentTask, _ importId: String, _ segmentId: String) async throws -> Outcome {
        guard let detail = try imports.detail(importId), let segment = detail.segments.first(where: { $0.id == segmentId }) else { return .yield }
        let blocks = detail.transcriptions[segmentId]?[1] ?? []
        let candidates = blocks.filter { $0.needsMathVerification && $0.region != nil }
        if segment.renderPath.isEmpty || candidates.isEmpty {
            try dbWrite { try TaskRepository.completeStep($0, task.id, "verify:\(segmentId)", now: self.clock()) }
            return .proceed
        }
        let tile = try ensureRender(segment, document: detail.document)
        let list = candidates.map { b -> String in
            let r = b.region!
            let kind = (b.type == .formula || b.latex != nil) ? "formula (give LaTeX)" : "numbers and math symbols in this line"
            return String(format: "- id: %@ — %@ — region x=%.2f y=%.2f w=%.2f h=%.2f", b.id, kind, r.x, r.y, r.w, r.h)
        }.joined(separator: "\n")
        let content: [ContentPart] = [
            .image(try Data(contentsOf: tile), mediaType: mediaType(segment.renderPath)),
            .text("Read each of these regions of the image (fractions of width/height, origin top-left):\n\(list)"),
        ]
        guard let out = try await callAI(task, step: "verify:\(segmentId)", importId: importId, system: Prompts.verifySystem,
                                         content: content, schema: Prompts.verifySchema, timeout: 300) else { return .yield }
        let expected = Set(candidates.map(\.id))
        guard let readings = try decodeOrRetry(task, "verify:\(segmentId)", importId, {
            try OutputDecoder.verification(out.json, expected: expected)
        }) else { return .yield }
        let second = candidates.compactMap { b in
            readings[b.id].map { ExtractedBlock(id: b.id, type: b.type, lang: .math, text: $0.reading, latex: nil, region: b.region,
                                                confidence: 1, uncertainties: $0.note.map { [Uncertainty(fragment: "", reason: $0)] } ?? []) }
        }
        try dbWrite { db in
            try ImportRepository.saveTranscription(db, importId: importId, segmentId: segmentId, pass: 2, model: out.model, blocks: second, now: clock())
            try TaskRepository.completeStep(db, task.id, "verify:\(segmentId)", now: clock())
        }
        return .proceed
    }

    func finalize(_ task: AgentTask, _ importId: String) throws -> Outcome {
        guard let detail = try imports.detail(importId) else { return .yield }
        var flags: [NewFlag] = []
        for s in detail.segments {
            let first = detail.transcriptions[s.id]?[1] ?? []
            let second = detail.transcriptions[s.id]?[2] ?? []
            let readings = Dictionary(uniqueKeysWithValues: second.map { ($0.id, (reading: $0.text, note: $0.uncertainties.first?.reason)) })
            let unreadable = detail.transcriptions[s.id]?[9] != nil
            var specs = FlagBuilder.flags(segmentId: s.id, blocks: first, unreadable: unreadable, secondReadings: readings)
            // Math we could not double-check (no region given) must be looked at by the user.
            for b in first where b.needsMathVerification && b.region == nil && !s.renderPath.isEmpty
                && !specs.contains(where: { $0.blockId == b.id }) {
                specs.append(NewFlagSpec(segmentId: s.id, blockId: b.id, kind: .lowConfidence,
                                         explanation: "This math could not be double-checked automatically. Please compare it with the original.",
                                         candidates: []))
            }
            flags += specs.map { NewFlag(segmentId: $0.segmentId, blockId: $0.blockId, kind: $0.kind, explanation: $0.explanation, candidates: $0.candidates) }
        }
        try dbWrite { db in
            try ImportRepository.replaceOpenFlags(db, importId: importId, flags, now: clock())
            try db.execute(sql: "UPDATE import_item SET status = 'awaiting_review', error = NULL, updated_at = ? WHERE id = ?", arguments: [clock(), importId])
            try TaskRepository.completeStep(db, task.id, "finalize", now: clock())
        }
        return .proceed
    }

    // MARK: AI calls & failures

    /// Calls the AI for a step. Returns nil if the task must wait (Claude Code unavailable) — the state is saved.
    func callAI(_ task: AgentTask, step: String, importId: String?, system: String, content: [ContentPart],
                schema: String, timeout: TimeInterval) async throws -> (json: Data, model: String?)? {
        guard let model = await modelProvider() else {
            try block(task, importId, reason: "ai:no-model", message: "No Claude model is available. Choose one in Settings.")
            return nil
        }
        try tasks.beginStep(task.id, step, now: clock())
        let dir = paths.jobs.appendingPathComponent(task.id, isDirectory: true)
        do {
            return try await ai.structured(model: model, system: system, content: content, schema: schema, workingDirectory: dir, timeout: timeout)
        } catch let failure as ClaudeFailure {
            try tasks.failStep(task.id, step, error: String(describing: failure))
            switch failure {
            case .cancelled:
                try tasks.update(task.id, status: .pending, now: clock())
            case .notLoggedIn:
                try block(task, importId, reason: "ai:not-logged-in", message: "Claude Code isn't logged in. Log in and NEUROVA continues automatically.")
            case .notInstalled:
                try block(task, importId, reason: "ai:not-installed", message: "Claude Code isn't installed or wasn't found.")
            case .modelUnavailable:
                try block(task, importId, reason: "ai:model", message: "The selected Claude model isn't available. Choose another in Settings.")
            case .usageLimited(let reset):
                try wait(task, importId, until: reset ?? clock().addingTimeInterval(15 * 60), message: "Claude usage limit reached. Continuing later.")
            case .invalidOutput, .policyViolation, .invalidRequest:
                let attempts = try stepAttempts(task.id, step)
                if attempts >= 3 { throw failure }
                try wait(task, importId, until: clock().addingTimeInterval(10), message: "Retrying…")
            case .offline, .timeout, .crashed, .apiError:
                let attempts = try stepAttempts(task.id, step)
                let delays: [TimeInterval] = [60, 300, 900, 1800, 3600]
                try wait(task, importId, until: clock().addingTimeInterval(delays[min(attempts - 1, delays.count - 1)]),
                         message: failure == .offline ? "Offline. Retrying automatically." : "Claude didn't answer. Retrying automatically.")
            }
            return nil
        } catch let e as OutputError {
            try tasks.failStep(task.id, step, error: String(describing: e))
            throw e
        }
    }

    /// Decodes AI output; on malformed output retries the step (up to 3 attempts) instead of failing at once.
    func decodeOrRetry<T>(_ task: AgentTask, _ step: String, _ importId: String?, _ decode: () throws -> T) throws -> T? {
        do { return try decode() }
        catch let e as OutputError {
            try tasks.failStep(task.id, step, error: String(describing: e))
            if try stepAttempts(task.id, step) >= 3 { throw e }
            try wait(task, importId, until: clock().addingTimeInterval(10), message: "Retrying…")
            return nil
        }
    }

    func stepAttempts(_ taskId: String, _ key: String) throws -> Int {
        try database.writer.read {
            try Int.fetchOne($0, sql: "SELECT attempts FROM agent_task_step WHERE task_id = ? AND key = ?", arguments: [taskId, key]) ?? 1
        }
    }

    func block(_ task: AgentTask, _ importId: String?, reason: String, message: String) throws {
        try dbWrite { db in
            try db.execute(sql: "UPDATE import_item SET status = 'waiting_for_ai', error = ?, updated_at = ? WHERE id = ?", arguments: [message, clock(), importId])
            try TaskRepository.update(db, task.id, status: .blocked, nextAction: reason, lastError: message, now: clock())
        }
    }

    func wait(_ task: AgentTask, _ importId: String?, until: Date, message: String) throws {
        try dbWrite { db in
            try db.execute(sql: "UPDATE import_item SET status = 'waiting_for_ai', error = ?, updated_at = ? WHERE id = ?", arguments: [message, clock(), importId])
            try TaskRepository.update(db, task.id, status: .pending, nextAction: "retry:ai", lastError: message, notBefore: until, now: clock())
        }
    }

    static func message(for error: Error) -> String {
        switch error {
        case ImportError.unsupportedFormat: "This file type isn't supported. Use PDF, PNG, JPEG, HEIC or text."
        case ImportError.tooLarge(let mb): "This file is too large (limit \(mb) MB)."
        case ImportError.tooManyPages(let n): "This PDF has too many pages (limit \(n))."
        case ImportError.unreadable(let why): "Couldn't read the file: \(why)"
        case ImportError.emptyText: "The pasted text is empty."
        case is OutputError, ClaudeFailure.invalidOutput: "CORTANA's answer wasn't usable after several tries. You can retry."
        case StudyError.noNotes: "These lessons don't have readable notes yet."
        default: "Something went wrong. Your file is safe; you can retry."
        }
    }

    // MARK: Helpers

    struct RoutingLibrary { var json: String; var subjectIds: [String]; var lessonIds: [String] }

    func routingLibrary() throws -> RoutingLibrary {
        let lib = LibraryRepository(database)
        let snapshot = try lib.snapshot(now: clock())
        var subjects: [[String: Any]] = []
        var subjectIds: [String] = [], lessonIds: [String] = []
        for c in snapshot.campuses { for t in c.terms { for s in t.subjects {
            let lessons = (try lib.subjectDetail(s.id)?.lessons ?? []).suffix(5)
            subjectIds.append(s.id); lessonIds += lessons.map(\.id)
            subjects.append(["id": s.id, "name": s.subject.name, "campus": c.campus.name, "term": t.term.name,
                             "nextLessonNumber": LessonNumbering.suggestNext(existing: lessons.map(\.number)),
                             "recentLessons": lessons.map { ["id": $0.id, "number": $0.number, "title": $0.title] }])
        } } }
        let data = try JSONSerialization.data(withJSONObject: ["subjects": subjects], options: [.sortedKeys])
        return RoutingLibrary(json: String(decoding: data, as: UTF8.self), subjectIds: subjectIds, lessonIds: lessonIds)
    }

    /// Unique per import: page and segment index, so block ids don't collide across pages.
    func segmentIndexKey(_ detail: ImportDetail, _ segment: SegmentRecord) -> Int {
        detail.segments.firstIndex { $0.id == segment.id } ?? segment.segmentIndex
    }

    /// The tile image, re-rendered from the original if it was cleaned up.
    func ensureRender(_ segment: SegmentRecord, document: DocumentRecord?) throws -> URL {
        let url = absolute(segment.renderPath)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        guard let document, let format = FileFormat(rawValue: document.format) else { throw ImportError.unreadable("missing original") }
        try IngestService.renderSegment(original: absolute(document.storedPath), format: format, pageIndex: segment.pageIndex,
                                        rect: segment.rect, to: url)
        return url
    }

    func absolute(_ relative: String) -> URL { paths.root.appendingPathComponent(relative) }

    func relativePath(_ url: URL) -> String {
        let root = paths.root.standardizedFileURL.path
        let p = url.standardizedFileURL.path
        return p.hasPrefix(root + "/") ? String(p.dropFirst(root.count + 1)) : p
    }

    func mediaType(_ path: String) -> String { path.lowercased().hasSuffix(".png") ? "image/png" : "image/jpeg" }

    func cleanupJobDirectory(_ taskId: String) {
        try? FileManager.default.removeItem(at: paths.jobs.appendingPathComponent(taskId, isDirectory: true))
    }

    // MARK: Cleanup after approval/discard

    /// Removes the AI tile images of an import's document once no open import needs them.
    /// The original and the small overview are kept; tiles are re-rendered on demand if ever needed.
    @discardableResult
    public func cleanupRenders(importId: String) throws -> Int {
        guard let item = try imports.item(importId), let docId = item.documentId,
              let doc = try imports.detail(importId)?.document else { return 0 }
        let stillOpen = try database.writer.read { db in
            try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM import_item WHERE document_id = ? AND status NOT IN ('approved', 'discarded')
                """, arguments: [docId]) ?? 0
        }
        guard stillOpen == 0 else { return 0 }
        if let taskId = item.taskId { cleanupJobDirectory(taskId) }
        return IngestService.removeSegmentRenders(in: paths.renders.appendingPathComponent(doc.sha256, isDirectory: true))
    }
}
