import ClaudeEngine
import Foundation
import NeurovaDomain
import NeurovaStore
import Testing
@testable import Cortana

/// Opt-in end-to-end run on the user's real notes with the real Claude Code CLI.
/// NEUROVA_LIVE_CLAUDE=1 NEUROVA_LIVE_FILE=/path/to/note swift test --filter LivePipelineTests
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NEUROVA_LIVE_CLAUDE"] == "1"
                && ProcessInfo.processInfo.environment["NEUROVA_LIVE_FILE"] != nil), .timeLimit(.minutes(60)))
struct LivePipelineTests {
    @Test func realNoteEndToEnd() async throws {
        let env = ProcessInfo.processInfo.environment
        let file = URL(fileURLWithPath: env["NEUROVA_LIVE_FILE"]!)
        let model = env["NEUROVA_LIVE_MODEL"] ?? "claude-opus-5-5"
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID().uuidString)"))
        let (db, _) = try AppDatabase.open(paths: paths)
        let lib = LibraryRepository(db)
        let c = try lib.save(Campus(name: "دانشگاه مهر البرز"))
        let t = try lib.save(Term(campusId: c.id, name: "پاییز ۱۴۰۵"))
        let econ = try lib.save(Subject(termId: t.id, name: "اقتصاد کلان", primaryLanguage: .persian))
        _ = try lib.save(Subject(termId: t.id, name: "فیزیک ۱", primaryLanguage: .persian))
        try lib.save(Lesson(subjectId: econ.id, number: 1, title: "مقدمه"))
        try lib.save(Lesson(subjectId: econ.id, number: 2, title: "تولید ناخالص داخلی"))

        let engine = ClaudeEngine(executable: try #require(ClaudeLocator.locate()))
        let pipeline = ImportPipeline(database: db, paths: paths, ai: engine, modelProvider: { model })
        let imports = ImportRepository(db)
        let item = try imports.enqueue(fileAt: file)
        let start = Date()
        await pipeline.runUntilIdle()
        let routed = try #require(try imports.item(item.id))
        print("LIVE status=\(routed.status) error=\(routed.error ?? "-")")
        print("LIVE suggestion subject=\(routed.suggestion?.subjectId == econ.id ? "اقتصاد کلان ✓" : String(describing: routed.suggestion?.subjectId)) number=\(String(describing: routed.suggestion?.lessonNumber)) title=\(routed.suggestion?.title ?? "-") conf=\(routed.suggestion?.confidence ?? 0)\n  reason=\(routed.suggestion?.reason ?? "-")")
        #expect(routed.status == .awaitingDestination)

        try imports.setDestination(item.id, .newLesson(subjectId: econ.id, number: 3, title: routed.suggestion?.title ?? "جلسه ۳"))
        while true {
            await pipeline.runUntilIdle()
            let s = try #require(try imports.item(item.id)).status
            if s != .transcribing && s != .waitingForAI { break }
            try await Task.sleep(for: .seconds(5))
        }
        let d = try #require(try imports.detail(item.id))
        print("LIVE final status=\(d.item.status) segments=\(d.segments.count) time=\(Int(Date().timeIntervalSince(start)))s")
        for s in d.segments {
            for b in d.transcriptions[s.id]?[1] ?? [] {
                print("  [\(b.id) \(b.type.rawValue)/\(b.lang.rawValue) \(Int(b.confidence * 100))%] \(b.text)\(b.latex.map { "  ⟨\($0)⟩" } ?? "")")
                for u in b.uncertainties { print("      ? «\(u.fragment)» \(u.reason) alt=\(u.alternatives)") }
            }
            for b in d.transcriptions[s.id]?[2] ?? [] { print("  2nd read \(b.id): \(b.text)") }
        }
        for f in d.flags { print("  FLAG \(f.kind.rawValue) \(f.blockId ?? "-"): \(f.explanation) \(f.candidates)") }
        #expect(d.item.status == .awaitingReview)
    }
}
