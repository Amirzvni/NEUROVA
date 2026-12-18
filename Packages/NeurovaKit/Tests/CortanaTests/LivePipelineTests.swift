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

/// Opt-in: teaching pass, refresh after an edit, and a comprehension quiz on a real lesson.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NEUROVA_LIVE_CLAUDE"] == "1"
                && ProcessInfo.processInfo.environment["NEUROVA_LIVE_FILE"] != nil), .timeLimit(.minutes(40)))
struct LiveTeachingTests {
    @Test func cortanaTeachesRefreshesAndQuizzesForUnderstanding() async throws {
        let env = ProcessInfo.processInfo.environment
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID().uuidString)"))
        let (db, _) = try AppDatabase.open(paths: paths)
        let lib = LibraryRepository(db)
        let c = try lib.save(Campus(name: "دانشگاه"))
        let t = try lib.save(Term(campusId: c.id, name: "پاییز"))
        let s = try lib.save(Subject(termId: t.id, name: "مدیریت سرمایه‌گذاری", primaryLanguage: .persian))
        let engine = ClaudeEngine(executable: try #require(ClaudeLocator.locate()))
        let model = env["NEUROVA_LIVE_MODEL"] ?? "claude-opus-5-5"
        let pipeline = ImportPipeline(database: db, paths: paths, ai: engine, modelProvider: { model }, replyLanguage: { "Persian" })
        let imports = ImportRepository(db)
        let item = try imports.enqueue(fileAt: URL(fileURLWithPath: env["NEUROVA_LIVE_FILE"]!))
        try imports.setDestination(item.id, .newLesson(subjectId: s.id, number: 1, title: "جلسه ۱"))
        let lessons = LessonContentRepository(db)
        var lessonId = ""
        let start = Date()
        for _ in 0..<120 {
            await pipeline.runUntilIdle()
            if let id = try imports.item(item.id)?.lessonId, try lessons.current(id)?.note == "teach" { lessonId = id; break }
            try await Task.sleep(for: .seconds(5))
        }
        let v = try #require(try lessons.current(lessonId))
        print("LIVE taught after \(Int(Date().timeIntervalSince(start)))s: \(v.enrichment.blocks.count) items, \(v.enrichment.wordCount) words (notes: \(v.lecture.wordCount) words)")
        for step in v.enrichment.design?.roadmap ?? [] { print("LIVE roadmap • \(step.title) — \(step.detail ?? "")") }
        for e in v.enrichment.blocks { print("LIVE teach [\(e.kind.rawValue)] \(e.text.prefix(160).replacingOccurrences(of: "\n", with: " ⏎ "))") }
        #expect(v.enrichment.wordCount > v.lecture.wordCount)              // goes well beyond the notes
        #expect(Set(v.enrichment.blocks.map(\.kind)).count >= 4)

        // Edit a block that CORTANA made visuals from; her work about it must follow.
        let design = try #require(v.enrichment.design)
        let anchor = try #require(design.visuals.first?.anchorBlockId ?? v.lecture.blocks.first?.id)
        var block = try #require(v.lecture.blocks.first { $0.id == anchor })
        block.text += " (اصلاح: تحلیل تکنیکال فقط زمان ورود و خروج را مشخص می‌کند)"
        try lessons.updateLectureBlock(lessonId: lessonId, block)
        try await Task.sleep(for: .seconds(9))
        await pipeline.runUntilIdle()
        let r = try #require(try lessons.current(lessonId))
        print("LIVE after edit: version by \(r.createdBy) note=\(r.note ?? "-"); stale now: \(r.enrichment.design?.staleBlockIds(in: r.lecture).count ?? -1)")
        for vis in r.enrichment.design?.visuals.filter({ $0.anchorBlockId == anchor }) ?? [] {
            print("LIVE refreshed visual \(vis.kind) «\(vis.title ?? "")»: \(vis.items.map(\.label))")
        }
        #expect(r.note == "refresh" && r.enrichment.design?.staleBlockIds(in: r.lecture).isEmpty == true)

        // A comprehension quiz.
        let learning = LearningRepository(db)
        let quizId = try learning.requestQuiz(subjectId: s.id, lessonIds: [lessonId], title: "Quiz", questionCount: 8)
        await pipeline.runUntilIdle()
        let qs = try learning.questions(quizId: quizId)
        for q in qs {
            print("LIVE Q [\(q.skill?.rawValue ?? "-")/\(q.kind.rawValue)] \(q.prompt)")
            if !q.options.isEmpty { print("      options: \(q.options) ✓\(q.answerIndex ?? -1)") }
            if let a = q.answerText { print("      answer: \(a)") }
        }
        #expect(qs.count >= 5)
        #expect(qs.filter { $0.skill == .recall }.count * 3 <= qs.count)  // mostly beyond recall
    }
}

/// Opt-in: builds a demo library from synthetic (non-personal) course notes, processed by the real CORTANA,
/// for README screenshots. NEUROVA_LIVE_CLAUDE=1 NEUROVA_DEMO_ROOT=/path swift test --filter DemoLibrary
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NEUROVA_LIVE_CLAUDE"] == "1"
                && ProcessInfo.processInfo.environment["NEUROVA_DEMO_ROOT"] != nil), .timeLimit(.minutes(60)))
struct DemoLibrary {
    static let notes: [(subject: Int, title: String, text: String)] = [
        (0, "تولید ناخالص داخلی", """
        تولید ناخالص داخلی (GDP)
        تعریف: ارزش بازاری همه‌ی کالاها و خدمات نهایی که در یک دوره‌ی زمانی معین در داخل کشور تولید می‌شود.
        کالای واسطه‌ای حساب نمی‌شود، چون ارزشش در کالای نهایی آمده (جلوگیری از حساب دوباره).
        روش هزینه‌ای: GDP = C + I + G + (X − M)
        C مصرف خانوارها، I سرمایه‌گذاری، G مخارج دولت، X − M خالص صادرات
        روش درآمدی: جمع دستمزد + اجاره + بهره + سود
        GDP اسمی با قیمت‌های همان سال، GDP واقعی با قیمت‌های سال پایه
        شاخص ضمنی = (GDP اسمی ÷ GDP واقعی) × ۱۰۰
        جریان دایره‌ای: خانوار ← عوامل تولید → بنگاه ← کالا و خدمات → خانوار
        """),
        (0, "تورم و شاخص قیمت", """
        تورم
        تعریف: افزایش مداوم و همه‌جانبه‌ی سطح عمومی قیمت‌ها
        نرخ تورم = (CPI امسال − CPI پارسال) ÷ CPI پارسال × ۱۰۰
        CPI: قیمت یک سبد ثابت از کالاهای مصرفی خانوار
        انواع: تورم ناشی از فشار تقاضا، تورم ناشی از فشار هزینه
        رابطه‌ی فیشر: نرخ بهره‌ی واقعی ≈ نرخ بهره‌ی اسمی − نرخ تورم
        اثرات: کاهش قدرت خرید، ضرر پس‌اندازکنندگان و طلبکاران، سود بدهکاران
        بانک مرکزی برای مهار تورم نرخ بهره را بالا می‌برد
        """),
        (1, "Supply and Demand", """
        Supply and Demand
        Law of demand: when price rises, quantity demanded falls (ceteris paribus).
        Law of supply: when price rises, quantity supplied rises.
        Equilibrium: Qd = Qs. Example: Qd = 100 − 2P, Qs = 20 + 2P
        Shifts vs movements: a change in price moves along the curve; income, tastes, prices of related goods shift it.
        Price ceiling below equilibrium → shortage. Price floor above equilibrium → surplus.
        Price elasticity of demand = %ΔQd / %ΔP
        """),
    ]

    @Test func build() async throws {
        let env = ProcessInfo.processInfo.environment
        let paths = AppPaths(root: URL(fileURLWithPath: env["NEUROVA_DEMO_ROOT"]!))
        let (db, _) = try AppDatabase.open(paths: paths)
        let lib = LibraryRepository(db)
        let c = try lib.save(Campus(name: "دانشگاه نمونه"))
        let t = try lib.save(Term(campusId: c.id, name: "پاییز ۱۴۰۵"))
        let subjects = [try lib.save(Subject(termId: t.id, name: "اقتصاد کلان", primaryLanguage: .persian)),
                        try lib.save(Subject(termId: t.id, name: "Microeconomics", primaryLanguage: .english))]
        let engine = ClaudeEngine(executable: try #require(ClaudeLocator.locate()))
        let model = env["NEUROVA_LIVE_MODEL"] ?? "claude-opus-5-5"
        let pipeline = ImportPipeline(database: db, paths: paths, ai: engine, modelProvider: { model }, replyLanguage: { "Persian" })
        let imports = ImportRepository(db)
        var numbers: [String: Int] = [:]
        for n in Self.notes {
            let sid = subjects[n.subject].id
            numbers[sid, default: 0] += 1
            let item = try imports.enqueue(text: n.text, title: n.title)
            try imports.setDestination(item.id, .newLesson(subjectId: sid, number: numbers[sid]!, title: n.title))
        }
        for _ in 0..<200 {
            await pipeline.runUntilIdle()
            let open = try await db.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM agent_task WHERE status NOT IN ('completed','cancelled')") ?? 0 }
            if open == 0 { break }
            try await Task.sleep(for: .seconds(5))
        }
        let lessons = try await db.writer.read { try String.fetchAll($0, sql: "SELECT id FROM lesson ORDER BY created_at") }
        for id in lessons {
            let v = try #require(try LessonContentRepository(db).current(id))
            print("DEMO lesson \(id.prefix(6)) note=\(v.note ?? "-") teaching=\(v.enrichment.blocks.count) visuals=\(v.enrichment.design?.visuals.count ?? 0)")
            try LessonContentRepository(db).publish(id)
        }
        let learning = LearningRepository(db)
        _ = try learning.requestQuiz(subjectId: subjects[0].id, lessonIds: Array(lessons.prefix(2)), title: "آزمون جلسه ۱ و ۲", questionCount: 8)
        _ = try learning.requestCards(subjectId: subjects[0].id, lessonIds: Array(lessons.prefix(2)))
        await pipeline.runUntilIdle()
        print("DEMO cards=\(try learning.cards(subjectId: subjects[0].id).count)")
    }
}

/// Opt-in: how long organizing takes on a text-heavy lesson (D72). NEUROVA_LIVE_CLAUDE=1 NEUROVA_LIVE_FILE=x
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NEUROVA_LIVE_CLAUDE"] == "1"
                && ProcessInfo.processInfo.environment["NEUROVA_LIVE_FILE"] != nil), .timeLimit(.minutes(20)))
struct LiveComposeTiming {
    @Test func organizingIsQuick() async throws {
        let env = ProcessInfo.processInfo.environment
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID().uuidString)"))
        let (db, _) = try AppDatabase.open(paths: paths)
        let lib = LibraryRepository(db)
        let c = try lib.save(Campus(name: "دانشگاه"))
        let t = try lib.save(Term(campusId: c.id, name: "پاییز"))
        let s = try lib.save(Subject(termId: t.id, name: "اقتصاد کلان", primaryLanguage: .persian))
        let engine = ClaudeEngine(executable: try #require(ClaudeLocator.locate()))
        let pipeline = ImportPipeline(database: db, paths: paths, ai: engine, modelProvider: { env["NEUROVA_LIVE_MODEL"] ?? "claude-opus-5-5" })
        let imports = ImportRepository(db)
        let text = DemoLibrary.notes.map(\.text).joined(separator: "\n") + "\n" + DemoLibrary.notes.map(\.text).joined(separator: "\n")
        let item = try imports.enqueue(text: text, title: "long")
        try imports.setDestination(item.id, .newLesson(subjectId: s.id, number: 1, title: "long"))
        await pipeline.setStepBudget(8)
        await pipeline.runUntilIdle()                                     // read + file only
        await pipeline.setStepBudget(nil)
        let lessonId = try #require(try imports.item(item.id)?.lessonId)
        let before = try #require(try LessonContentRepository(db).current(lessonId))
        let start = Date()
        let compose = try #require(try TaskRepository(db).claimNext(now: Date(), kinds: ["compose"]))
        await pipeline.run(compose)
        let secs = Int(Date().timeIntervalSince(start))
        let after = try #require(try LessonContentRepository(db).current(lessonId))
        print("LIVE compose: \(secs)s, \(before.lecture.blocks.count) units → \(after.lecture.sections.count) sections, \(after.lecture.blocks.count) blocks; report=\(String(describing: after.report))")
        print("LIVE sections: \(after.lecture.sections.map { $0.title ?? "-" })")
        #expect(after.createdBy == .cortana)
        #expect(Set(after.lecture.blocks.flatMap(\.sources)) == Set(before.lecture.blocks.flatMap(\.sources)))   // nothing lost
    }
}
