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
        Task { await p.start() }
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

    func importFiles(_ urls: [URL]) {
        guard let repo = importRepository else { return }
        var added = 0
        for url in urls where !url.hasDirectoryPath {
            if (try? repo.enqueue(fileAt: url)) != nil { added += 1 }
        }
        if added == 0, !urls.isEmpty { alertMessage = strings("inbox.nothingImported") }
        route = .inbox
    }

    func importText(_ text: String, title: String) -> String? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return strings("inbox.emptyText") }
        guard let repo = importRepository else { return strings("error.saveFailed") }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        do { try repo.enqueue(text: text, title: name.isEmpty ? strings("inbox.pastedTitle") : name) }
        catch { return strings("error.saveFailed") }
        route = .inbox
        return nil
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
