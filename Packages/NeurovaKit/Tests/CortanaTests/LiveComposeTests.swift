import ClaudeEngine
import Foundation
import NeurovaDomain
import NeurovaStore
import Testing
@testable import Cortana

/// Opt-in, live: approve a (copy of a) reviewed import and let CORTANA compose the lesson with real Claude.
/// NEUROVA_LIVE_CLAUDE=1 NEUROVA_COMPOSE_ROOT=/copy swift test --filter LiveComposeTests
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NEUROVA_LIVE_CLAUDE"] == "1"
                && ProcessInfo.processInfo.environment["NEUROVA_COMPOSE_ROOT"] != nil), .timeLimit(.minutes(30)))
struct LiveComposeTests {
    @Test func composeRealBoard() async throws {
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["NEUROVA_COMPOSE_ROOT"]!)
        let paths = AppPaths(root: root)
        let (db, _) = try AppDatabase.open(paths: paths)
        let imports = ImportRepository(db)
        let item = try #require(try imports.inbox().first { $0.item.status == .awaitingReview })
        try await db.writer.write { try $0.execute(sql: "UPDATE review_flag SET status = 'accepted' WHERE status = 'open'") }
        let lessonId = try imports.approve(item.id)
        let lessons = LessonContentRepository(db)
        let v1 = try #require(try lessons.current(lessonId))
        let engine = ClaudeEngine(executable: try #require(ClaudeLocator.locate()))
        let pipeline = ImportPipeline(database: db, paths: paths, ai: engine, modelProvider: { "claude-opus-5-5" },
                                      replyLanguage: { "Persian (conversational, short)" })
        let start = Date()
        await pipeline.runUntilIdle()
        let reading = try #require(try lessons.reading(lessonId))
        let v = try #require(reading.version)
        print("COMPOSE by=\(v.createdBy) v=\(v.number) time=\(Int(Date().timeIntervalSince(start)))s composing=\(reading.composing) err=\(reading.composeError ?? "-")")
        print("COMPOSE v1 blocks=\(v1.lecture.blocks.count) sections=\(v1.lecture.sections.count) words=\(v1.lecture.wordCount)")
        print("COMPOSE v2 blocks=\(v.lecture.blocks.count) sections=\(v.lecture.sections.count) words=\(v.lecture.wordCount) enrichment=\(v.enrichment.blocks.count)/\(v.enrichment.wordCount)w")
        print("COMPOSE report \(String(describing: v.report))")
        let v1Sources = Set(v1.lecture.blocks.flatMap(\.sources)), v2Sources = Set(v.lecture.blocks.flatMap(\.sources))
        print("COMPOSE sources v1=\(v1Sources.count) v2=\(v2Sources.count) lost=\(v1Sources.subtracting(v2Sources).count)")
        for s in v.lecture.sections { print("  § \(s.title ?? "—") (\(s.blocks.count))") }
        for b in v.lecture.blocks where b.text.contains("GDP") && (b.type == .formula || b.latex != nil) {
            print("  GDP-FORMULA from \(b.sources.count) sources: \(b.text) ⟨\(b.latex ?? "")⟩")
        }
        for e in v.enrichment.blocks.prefix(8) { print("  ✦ \(e.text)") }
        #expect(v.createdBy == .cortana)
        #expect(v1Sources.subtracting(v2Sources).isEmpty)
    }
}
