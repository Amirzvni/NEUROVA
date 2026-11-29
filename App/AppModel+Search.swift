import Cortana
import Foundation
import NeurovaDomain
import NeurovaStore
import os

extension AppModel {
    var search: SearchRepository? { database.map(SearchRepository.init) }

    /// Keeps the search index current: rebuilt at launch and a moment after any searchable data changes,
    /// always off the main thread.
    func startSearchIndexer(_ db: AppDatabase) {
        scheduleIndexRebuild(after: 0)
        let changes = SearchRepository(db).observeSourceChanges()
        indexObserver = Task { [weak self] in
            do {
                for try await _ in changes { self?.scheduleIndexRebuild(after: 1.5) }
            } catch {}
        }
    }

    func scheduleIndexRebuild(after seconds: Double) {
        guard let database else { return }
        indexTask?.cancel()
        indexTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            do { try SearchRepository(database).rebuild() }
            catch { Logger(subsystem: "app.neurova", category: "search").error("index rebuild failed") }
        }
    }

    var searchRewriter: SearchRewriter? {
        guard let claudeAI, let paths else { return nil }
        return SearchRewriter(ai: claudeAI, jobsRoot: paths.jobs, modelProvider: { [weak self] in await self?.modelForPipeline() })
    }

    var subjectList: [(id: String, name: String)] {
        library.campuses.flatMap(\.terms).flatMap(\.subjects).map { ($0.id, $0.subject.name) }
    }

    /// Opens whatever a search hit points at.
    func open(_ hit: SearchHit) {
        switch hit.kind {
        case .campus: route = .campus(hit.refId)
        case .term:
            if let c = library.campuses.first(where: { $0.terms.contains { $0.id == hit.refId } }) { route = .campus(c.id) }
        case .subject, .question, .calendar:
            if let sid = hit.subjectId, let c = library.campuses.first(where: { $0.terms.contains { $0.subjects.contains { $0.id == sid } } }) {
                pendingSubjectId = sid; pendingLessonId = nil; route = .campus(c.id)
            } else if hit.kind == .calendar { route = .planner }
        case .lesson: openLesson(hit.refId)
        case .block, .enrichment, .note:
            guard let lessonId = hit.lessonId else { return }
            pendingAnchor = (hit.kind == .block ? "b-" : hit.kind == .enrichment ? "e-" : "n-") + hit.refId
            openLesson(lessonId)
        case .card: if let sid = hit.subjectId { studyRoute = .cards(subjectId: sid) }
        case .chat:
            if let lessonId = hit.lessonId { openLesson(lessonId) } else { cortanaTab = .chat; route = .cortana }
        case .memory: cortanaTab = .memory; route = .cortana
        case .importItem: route = .inbox
        case .examPrep: route = .examPrep(hit.refId)
        }
    }

    // MARK: Calendar export (approval only)

    /// Performs exactly the approved export. Returns an error message, or nil on success.
    func export(_ approval: ExportApproval) async -> String? {
        guard let database else { return strings("error.saveFailed") }
        do {
            _ = try await CalendarExporter(database, writer: EventKitWriter()).export(approval)
            return nil
        } catch CalendarAccessError.denied {
            return strings("export.denied")
        } catch {
            return strings("export.failed")
        }
    }
}
