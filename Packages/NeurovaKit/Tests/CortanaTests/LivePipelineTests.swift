import ClaudeEngine
import Foundation
import NeurovaDomain
import NeurovaReader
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
            for b in d.transcriptions[s.id]?[0] ?? [] { print("  settled \(b.id): \(b.text)\(b.latex.map { "  ⟨\($0)⟩" } ?? "")") }
        }
        for f in d.flags { print("  FLAG \(f.status.rawValue) \(f.kind.rawValue) \(f.blockId ?? "-"): \(f.explanation) → \(f.resolution ?? "kept first reading")") }
        #expect(d.item.status == .approved && d.openFlagCount == 0)   // filed without questions
    }
}

/// Passes calls through to the real CLI, but cuts the last letter off one Persian word of the first reading and
/// marks it uncertain, so the settle pass must decide it from the real image.
private final class DoubtInjector: StructuredAI {
    let real: any StructuredAI
    init(_ real: any StructuredAI) { self.real = real }
    func structured(model: String, system: String, content: [ContentPart], schema: String,
                    workingDirectory: URL, timeout: TimeInterval) async throws -> (json: Data, model: String?) {
        let out = try await real.structured(model: model, system: system, content: content, schema: schema,
                                            workingDirectory: workingDirectory, timeout: timeout)
        guard system == Prompts.transcribeSystem,
              var root = try JSONSerialization.jsonObject(with: out.json) as? [String: Any],
              var blocks = root["blocks"] as? [[String: Any]],
              let i = blocks.firstIndex(where: { ($0["lang"] as? String) == "fa" && (($0["text"] as? String)?.split(separator: " ").contains { $0.count >= 4 } ?? false) }),
              let text = blocks[i]["text"] as? String,
              let word = text.split(separator: " ").first(where: { $0.count >= 4 }) else { return out }
        let cut = String(word.dropLast())
        print("LIVE injected doubt: «\(String(word))» → «\(cut)»")
        blocks[i]["text"] = text.replacingOccurrences(of: String(word), with: cut)
        blocks[i]["confidence"] = 0.6
        blocks[i]["uncertainties"] = [["fragment": cut, "reason": "end of the word is unclear", "kind": "illegible", "alternatives": [String]()]]
        root["blocks"] = blocks
        return (try JSONSerialization.data(withJSONObject: root), out.model)
    }
}

@Suite(.enabled(if: ProcessInfo.processInfo.environment["NEUROVA_LIVE_CLAUDE"] == "1"
                && ProcessInfo.processInfo.environment["NEUROVA_LIVE_FILE"] != nil), .timeLimit(.minutes(20)))
struct LiveSettleTests {
    @Test func cortanaSettlesAnInjectedDoubtFromTheImage() async throws {
        let env = ProcessInfo.processInfo.environment
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID().uuidString)"))
        let (db, _) = try AppDatabase.open(paths: paths)
        let lib = LibraryRepository(db)
        let c = try lib.save(Campus(name: "دانشگاه"))
        let t = try lib.save(Term(campusId: c.id, name: "پاییز"))
        let s = try lib.save(Subject(termId: t.id, name: "اقتصاد", primaryLanguage: .persian))
        let engine = ClaudeEngine(executable: try #require(ClaudeLocator.locate()))
        let model = env["NEUROVA_LIVE_MODEL"] ?? "claude-opus-5-5"
        let pipeline = ImportPipeline(database: db, paths: paths, ai: DoubtInjector(engine), modelProvider: { model })
        let imports = ImportRepository(db)
        let item = try imports.enqueue(fileAt: URL(fileURLWithPath: env["NEUROVA_LIVE_FILE"]!))
        try imports.setDestination(item.id, .newLesson(subjectId: s.id, number: 1, title: "جلسه ۱"))
        while true {
            await pipeline.runUntilIdle()
            let st = try #require(try imports.item(item.id)).status
            if st != .transcribing && st != .waitingForAI { break }
            try await Task.sleep(for: .seconds(5))
        }
        let d = try #require(try imports.detail(item.id))
        for f in d.flags { print("LIVE FLAG \(f.status.rawValue) \(f.kind.rawValue) \(f.blockId ?? "-"): \(f.explanation) → \(f.resolution ?? "kept")") }
        for seg in d.segments {
            for b in d.transcriptions[seg.id]?[0] ?? [] where d.flags.contains(where: { $0.blockId == b.id }) { print("LIVE settled \(b.id): \(b.text)") }
        }
        #expect(d.item.status == .approved && d.openFlagCount == 0)
        #expect(d.flags.contains { $0.status == .resolved })
    }
}

/// Opt-in: import → file → CORTANA composes and designs the lesson; dumps the reader page to NEUROVA_LIVE_HTML.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NEUROVA_LIVE_CLAUDE"] == "1"
                && ProcessInfo.processInfo.environment["NEUROVA_LIVE_FILE"] != nil), .timeLimit(.minutes(30)))
struct LiveDesignTests {
    @Test func cortanaDesignsARealLesson() async throws {
        let env = ProcessInfo.processInfo.environment
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID().uuidString)"))
        let (db, _) = try AppDatabase.open(paths: paths)
        let lib = LibraryRepository(db)
        let c = try lib.save(Campus(name: "دانشگاه"))
        let t = try lib.save(Term(campusId: c.id, name: "پاییز"))
        let s = try lib.save(Subject(termId: t.id, name: "اقتصاد کلان", primaryLanguage: .persian))
        let engine = ClaudeEngine(executable: try #require(ClaudeLocator.locate()))
        let model = env["NEUROVA_LIVE_MODEL"] ?? "claude-opus-5-5"
        let pipeline = ImportPipeline(database: db, paths: paths, ai: engine, modelProvider: { model }, replyLanguage: { "Persian" })
        let imports = ImportRepository(db)
        let item = try imports.enqueue(fileAt: URL(fileURLWithPath: env["NEUROVA_LIVE_FILE"]!))
        try imports.setDestination(item.id, .newLesson(subjectId: s.id, number: 1, title: "جلسه ۱"))
        let start = Date()
        for _ in 0..<60 {
            await pipeline.runUntilIdle()
            if let id = try imports.item(item.id)?.lessonId, try LessonContentRepository(db).current(id)?.createdBy == .cortana { break }
            try await Task.sleep(for: .seconds(5))
        }
        let lessonId = try #require(try imports.item(item.id)?.lessonId)
        let v = try #require(try LessonContentRepository(db).current(lessonId))
        print("LIVE design after \(Int(Date().timeIntervalSince(start)))s by=\(v.createdBy) report=\(String(describing: v.report))")
        let design = try #require(v.enrichment.design)
        for (id, st) in design.sections { print("LIVE level \(id): \(st.art) \(st.accent) — \(st.goal ?? "-")") }
        for vis in design.visuals { print("LIVE visual \(vis.kind) «\(vis.title ?? vis.text ?? "")» items=\(vis.items.count)") }
        for cp in design.checkpoints { print("LIVE checkpoint «\(cp.question)» \(cp.options) ✓\(cp.answer)") }
        #expect(!design.visuals.isEmpty && !design.sections.isEmpty)
        if let out = env["NEUROVA_LIVE_HTML"] {
            let html = LessonHTML.render(title: "جلسه ۱", subtitle: "اقتصاد کلان", lecture: v.lecture, enrichment: v.enrichment, notes: [],
                                         highlighted: [], labels: .init(cortana: "CORTANA", yourNote: "یادداشت من", source: "منبع",
                                                                        addNote: "یادداشت", highlight: "هایلایت", definition: "تعریف",
                                                                        example: "مثال", diagram: "نمودار"),
                                         prefs: ReaderPreferences(), uiRightToLeft: true,
                                         gameLabels: GameLabels(level: "مرحله", xp: "امتیاز", checkpoint: "ایستگاه", correct: "درسته! 🎉",
                                                                wrong: "نه دقیقاً. دلیلش:", finishTitle: "درس تموم شد!",
                                                                finishBody: "همه‌ی مرحله‌ها رو رد کردی. آفرین!", keyIdea: "نکته‌ی کلیدی",
                                                                examTip: "نکته‌ی امتحانی", mistake: "اشتباه رایج"))
            try html.write(toFile: out, atomically: true, encoding: .utf8)
        }
    }
}
