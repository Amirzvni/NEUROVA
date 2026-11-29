import ClaudeEngine
import Foundation
import GRDB
import NeurovaDomain
import NeurovaLearning
import NeurovaStore

/// Validates a revision outline. The model only *references* lecture lines by key; the app quotes them verbatim
/// (layer 1), keeps CORTANA's summary separate and short (layer 2), and attaches the student's notes (layer 3).
public enum RevisionOutput {
    /// A summary may be at most this share of its topic's quoted words (minimum 45 words).
    public static let summaryRatio = 0.35

    public struct Block: Sendable {
        public var lessonNumber: Int
        public var block: LectureBlock
        public init(lessonNumber: Int, block: LectureBlock) { self.lessonNumber = lessonNumber; self.block = block }
    }

    public static func decode(_ data: Data, lines: [String: StudyNotes.Line], blocks: [String: Block],
                              notes: [PersonalNote]) throws -> (doc: RevisionDoc, report: RevisionReport) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], Set(root.keys) == ["topics"],
              let items = root["topics"] as? [[String: Any]] else { throw OutputError.malformed("topics") }
        var report = RevisionReport()
        var used = Set<String>()
        var topics: [RevisionTopic] = []
        let notesByBlock = Dictionary(grouping: notes.filter { $0.anchorBlockId != nil }, by: { $0.anchorBlockId ?? "" })
        for item in items {
            guard let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
                report.emptyTopics += 1; continue
            }
            var excerpts: [RevisionExcerpt] = []
            var keys = Set<String>()
            for raw in (item["keys"] as? [String]) ?? [] {
                let key = StudyOutput.key(raw)
                guard let line = lines[key], let b = blocks[line.source.blockId] else { report.unknownKeys += 1; continue }
                guard used.insert(key).inserted else { report.repeatedKeys += 1; continue }
                keys.insert(key)
                excerpts.append(RevisionExcerpt(source: line.source, lessonNumber: b.lessonNumber, text: b.block.text, latex: b.block.latex))
            }
            guard !excerpts.isEmpty else { report.emptyTopics += 1; continue }
            var summary = (item["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let quotedWords = excerpts.reduce(0) { $0 + ContentRules.words($1.text) }
            if let s = summary, ContentRules.words(s) > max(45, Int(Double(quotedWords) * summaryRatio)) {
                summary = nil; report.summariesRemoved += 1
            }
            if summary?.isEmpty == true { summary = nil }
            let anchors = ((item["summaryKeys"] as? [String]) ?? []).map(StudyOutput.key).filter(keys.contains).compactMap { lines[$0]?.source }
            let topicNotes = excerpts.flatMap { e in
                (notesByBlock[e.source.blockId] ?? []).map {
                    RevisionNote(lessonId: $0.lessonId, noteId: $0.id, anchorBlockId: e.source.blockId, body: $0.body)
                }
            }
            topics.append(RevisionTopic(id: "t\(topics.count + 1)", title: PersianText.normalize(title), excerpts: excerpts,
                                        summary: summary.map(PersianText.normalize),
                                        summarySources: anchors.isEmpty ? excerpts.map(\.source) : anchors, notes: topicNotes))
        }
        guard !topics.isEmpty else { throw OutputError.malformed("no usable topics") }
        return (RevisionDoc(topics: topics, linesIncluded: used.count, linesTotal: lines.count), report)
    }
}

extension ImportPipeline {
    func runRevision(_ task: AgentTask, shouldStop: @Sendable () -> Bool) async {
        guard let payload = studyPayload(task), let docId = payload.docId else {
            try? tasks.update(task.id, status: .blocked, nextAction: NextAction.retryAfterError.rawValue, lastError: "bad payload", now: clock()); return
        }
        do {
            if try tasks.completedSteps(task.id).contains("revision") {
                try tasks.update(task.id, status: .completed, progress: 1, now: clock()); return
            }
            if shouldStop() || Task.isCancelled { try tasks.update(task.id, status: .pending, now: clock()); return }
            let notes = try StudyNotes.build(database: database, lessonIds: payload.lessonIds, budget: 60_000)
            guard !notes.lines.isEmpty else { throw StudyError.noNotes }
            let content = LessonContentRepository(database)
            var blocks: [String: RevisionOutput.Block] = [:]
            var personal: [PersonalNote] = []
            for id in payload.lessonIds {
                guard let r = try content.reading(id), let v = r.version else { continue }
                for b in v.lecture.blocks { blocks[b.id] = .init(lessonNumber: r.lesson.number, block: b) }
                personal += r.notes
            }
            let prompt: [ContentPart] = [.text("""
                <document>
                \(notes.text)
                </document>
                Organize these notes into exam revision topics.
                """)]
            guard let out = try await callAI(task, step: "revision", importId: nil, system: StudyPrompts.revisionSystem, content: prompt,
                                             schema: StudyPrompts.revisionSchema, timeout: 420) else { return }
            guard let decoded = try decodeOrRetry(task, "revision", nil, {
                try RevisionOutput.decode(out.json, lines: notes.lines, blocks: blocks, notes: personal)
            }) else { return }
            try dbWrite { db in
                try ExamPrepRepository.saveDoc(db, docId: docId, decoded.doc, report: decoded.report)
                try TaskRepository.completeStep(db, task.id, "revision", now: clock())
                try TaskRepository.update(db, task.id, status: .completed, progress: 1, now: clock())
            }
            cleanupJobDirectory(task.id)
        } catch {
            Self.studyLog.error("revision failed: \(String(describing: error), privacy: .private)")
            try? dbWrite { db in
                try ExamPrepRepository.failDoc(db, docId: docId)
                try TaskRepository.update(db, task.id, status: .blocked, nextAction: NextAction.retryAfterError.rawValue,
                                          lastError: Self.message(for: error), now: clock())
            }
        }
    }
}
