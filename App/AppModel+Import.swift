import ClaudeEngine
import Cortana
import Foundation
import NeurovaDomain
import NeurovaStore
import Synchronization

/// Claude Code engine whose executable can change at runtime (Settings → custom path).
final class DynamicClaudeAI: StructuredAI {
    let executable = Mutex<URL?>(nil)

    func structured(model: String, system: String, content: [ContentPart], schema: String,
                    workingDirectory: URL, timeout: TimeInterval) async throws -> (json: Data, model: String?) {
        guard let url = executable.withLock({ $0 }) else { throw ClaudeFailure.notInstalled }
        return try await ClaudeEngine(executable: url).structured(model: model, system: system, content: content, schema: schema,
                                                                  workingDirectory: workingDirectory, timeout: timeout)
    }
}

extension AppModel {
    var importRepository: ImportRepository? { database.map(ImportRepository.init) }

    /// Imports needing the user (duplicate decision, destination, review, failure).
    var inboxAttentionCount: Int { inbox.filter { $0.item.status.needsAttention }.count }

    func startPipeline() {
        guard let database, let paths, pipeline == nil else { return }
        let ai = DynamicClaudeAI()
        claudeAI = ai
        ai.executable.withLock { $0 = engine?.executable }
        let p = ImportPipeline(database: database, paths: paths, ai: ai, modelProvider: { [weak self] in
            await self?.modelForPipeline()
        }, replyLanguage: { [weak self] in
            await self?.strings.language == .persian ? "Persian (conversational, short)" : "English (short)"
        })
        pipeline = p
        // Imports left waiting for the old verification questions go back to CORTANA to settle (D55).
        Task { _ = try? await p.settleLegacyReviews(); _ = try? await p.designLegacyLessons(); _ = try? await p.teachLegacyLessons() }
        inboxTask = Task { [weak self] in
            do {
                for try await rows in ImportRepository(database).observeInbox() { self?.inbox = rows }
            } catch {}
        }
    }

    /// The model CORTANA uses for imports: the selected one, unless it is known to be unavailable.
    func modelForPipeline() -> String? {
        if modelValidations[selectedModel]?.available == false { return nil }
        return selectedModel
    }

    /// Called when Claude Code status changes: keep the engine path current and resume blocked work.
    func claudeStatusChanged() {
        claudeAI?.executable.withLock { $0 = engine?.executable }
        if claude.state == .ready, let pipeline { Task { await pipeline.resumeBlockedAI() } }
    }

    // MARK: Actions

    /// Imports files. With `lessonId`, they go straight into that lesson (no destination question) and the student
    /// stays on the lesson; otherwise they land in the Inbox.
    func importFiles(_ urls: [URL], intoLesson lessonId: String? = nil) {
        guard let repo = importRepository else { return }
        var added = 0
        // Pages of a session keep their order (IMG_2 before IMG_10), so the lesson reads in the right order.
        for url in SessionImportSheet.ordered(urls) where !url.hasDirectoryPath {
            guard let item = try? repo.enqueue(fileAt: url) else { continue }
            added += 1
            if let lessonId { try? repo.setDestination(item.id, .existingLesson(lessonId: lessonId)) }
        }
        if added == 0, !urls.isEmpty { alertMessage = strings("inbox.nothingImported"); return }
        if lessonId == nil { route = .inbox }
    }

    func importText(_ text: String, title: String, intoLesson lessonId: String? = nil) -> String? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return strings("inbox.emptyText") }
        guard let repo = importRepository else { return strings("error.saveFailed") }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let item = try repo.enqueue(text: text, title: name.isEmpty ? strings("inbox.pastedTitle") : name)
            if let lessonId { try repo.setDestination(item.id, .existingLesson(lessonId: lessonId)) }
        } catch { return strings("error.saveFailed") }
        if lessonId == nil { route = .inbox }
        return nil
    }

    /// Imports headed for this lesson that aren't approved or discarded yet.
    func pendingImports(forLesson lessonId: String) -> [ImportSummary] {
        inbox.filter { row in
            guard case .existingLesson(let id)? = row.item.destination, id == lessonId else { return false }
            return row.item.status != .approved && row.item.status != .discarded
        }
    }

    func setDestination(_ importId: String, _ choice: DestinationChoice) -> String? {
        do { try importRepository?.setDestination(importId, choice); return nil }
        catch let e as ValidationError { return describe(e) }
        catch ImportRepositoryError.destinationMissing { return strings("dest.missing") }
        catch { return strings("error.saveFailed") }
    }

    func resolveDuplicate(_ importId: String, keep: Bool) {
        do { try importRepository?.resolveDuplicate(importId, keep: keep) } catch { alertMessage = strings("error.saveFailed") }
    }

    func retryImport(_ importId: String) {
        guard let pipeline else { return }
        Task { try? await pipeline.retry(importId: importId) }
    }

    func retryAINow() {
        guard let pipeline else { return }
        Task { await refreshClaude(); await pipeline.resumeBlockedAI() }
    }

    func discardImport(_ importId: String) {
        do {
            try importRepository?.discard(importId)
            if let pipeline { Task { _ = try? await pipeline.cleanupRenders(importId: importId) } }
        } catch { alertMessage = strings("error.saveFailed") }
    }

    func resolveFlag(_ flag: FlagRecord, status: FlagStatus, resolution: String?) {
        do { try importRepository?.resolveFlag(flag.id, status: status, resolution: resolution) }
        catch { alertMessage = strings("error.saveFailed") }
    }

    func saveReviewedBlocks(importId: String, segmentId: String, blocks: [ExtractedBlock]) {
        do { try importRepository?.saveReviewedBlocks(importId: importId, segmentId: segmentId, blocks: blocks) }
        catch { alertMessage = strings("error.saveFailed") }
    }

    /// Approves a reviewed import, then removes its tile images and opens the lesson's subject.
    func approveImport(_ importId: String) -> String? {
        guard let repo = importRepository else { return strings("error.saveFailed") }
        do {
            let lessonId = try repo.approve(importId)
            if let pipeline { Task { _ = try? await pipeline.cleanupRenders(importId: importId) } }
            openLesson(lessonId)
            return nil
        } catch ImportRepositoryError.invalidState {
            return strings("review.notReady")
        } catch ImportRepositoryError.destinationMissing {
            return strings("dest.missing")
        } catch {
            return strings("error.saveFailed")
        }
    }

    func openLesson(_ lessonId: String) {
        guard let loc = try? libraryRepository?.location(ofLesson: lessonId) else { return }
        pendingSubjectId = loc.subjectId
        pendingLessonId = lessonId
        route = .campus(loc.campusId)
    }

    /// Absolute URL of a stored relative path (renders, originals).
    func dataURL(_ relative: String?) -> URL? {
        guard let relative, !relative.isEmpty, let root = paths?.root else { return nil }
        return root.appendingPathComponent(relative)
    }
}
