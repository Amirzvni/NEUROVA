import Foundation
import GRDB
import NeurovaDomain
import NeurovaStore
import Testing
@testable import Cortana

/// Imports a PNG, reviews it, approves it, and returns (env, pipeline, lessonId).
private func approvedLesson(compose: String? = nil, composeFailures: [ClaudeFailureStub] = []) async throws -> (Env, ImportPipeline, String) {
    let env = try Env()
    env.ai.configure {
        $0.transcribeJSON = twoBlocks
        $0.verifyReadings = ["s0-b1": "GDP = C + I + G + (X - M)"]
        $0.composeJSON = compose
        $0.failures["compose"] = composeFailures.map(\.failure)
    }
    let item = try env.imports.enqueue(fileAt: try env.makePNG())
    try env.imports.setDestination(item.id, env.newLesson())
    let p = env.pipeline()
    await p.setStepBudget(8)            // the 8 import steps only: stop before CORTANA composes
    await p.runUntilIdle()
    await p.setStepBudget(nil)
    let lessonId = try #require(try env.imports.item(item.id)?.lessonId)   // filed automatically
    return (env, p, lessonId)
}

import ClaudeEngine
struct ClaudeFailureStub { var failure: ClaudeFailure }

let composeJSON = #"""
{"sections":[{"title":"تولید ناخالص داخلی","blocks":[
  {"type":"heading","lang":"fa","text":"تولید ناخالص داخلی","from":["u1"]},
  {"type":"formula","lang":"math","text":"GDP = C + I + G + (X − M)","latex":"GDP = C + I + G + (X - M)","from":["u2"]}]}],
 "enrichment":[{"anchor":"u2","kind":"explanation","text":"X − M یعنی خالص صادرات.","latex":null}]}
"""#

@Suite(.timeLimit(.minutes(1))) struct LessonContentTests {
    @Test func approvalCreatesReadableVersionThenCortanaOrganizes() async throws {
        let (env, p, lessonId) = try await approvedLesson(compose: composeJSON)
        let lessons = LessonContentRepository(env.db)
        var reading = try #require(try lessons.reading(lessonId))
        #expect(reading.version?.createdBy == .import)                       // readable immediately, no AI needed
        #expect(reading.version?.lecture.blocks.map(\.text) == ["تولید ناخالص داخلی", "GDP = C + I + G + (X − M)"])
        #expect(reading.composing)

        await p.runUntilIdle()
        reading = try #require(try lessons.reading(lessonId))
        let v = try #require(reading.version)
        // v2: CORTANA organized it; v3: she added the teaching layer on top (D65), with the lecture unchanged.
        #expect(v.createdBy == .cortana && v.number == 3 && v.note == "teach")
        let composed = try #require(try lessons.versions(lessonId).first { $0.number == 2 })
        #expect(composed.createdBy == .cortana && composed.lecture == v.lecture)
        #expect(composed.report?.isClean == true)
        #expect(v.lecture.sections.first?.title == "تولید ناخالص داخلی")
        #expect(v.enrichment.blocks.map(\.text) == ["X − M یعنی خالص صادرات."])
        #expect(v.lecture.blocks.allSatisfy { !$0.sources.isEmpty })        // every lecture block traces to handwriting
        #expect(!reading.composing)
        #expect(reading.lesson.status == .inReview)                          // user publishes after reading
        try lessons.publish(lessonId)
        #expect(try lessons.reading(lessonId)?.lesson.status == .published)
    }

    @Test func offlineComposeKeepsFaithfulVersion() async throws {
        let (env, p, lessonId) = try await approvedLesson(compose: composeJSON, composeFailures: [ClaudeFailureStub(failure: .offline)])
        await p.runUntilIdle()
        let reading = try #require(try LessonContentRepository(env.db).reading(lessonId))
        #expect(reading.version?.createdBy == .import)
        #expect(reading.composing)                                           // waiting, will retry
        env.advance(120)
        await p.runUntilIdle()
        #expect(try LessonContentRepository(env.db).reading(lessonId)?.version?.createdBy == .cortana)
    }

    @Test func userEditsAreNeverOverwrittenByLateComposition() async throws {
        let (env, p, lessonId) = try await approvedLesson(compose: composeJSON)
        let lessons = LessonContentRepository(env.db)
        var block = try #require(try lessons.current(lessonId)?.lecture.blocks.last)
        let sources = block.sources
        block.text = "GDP = C + I + G + NX"
        block.sources = []
        try lessons.updateLectureBlock(lessonId: lessonId, block)
        await p.runUntilIdle()
        let v = try #require(try lessons.current(lessonId))
        // CORTANA organizes the student's version (D73), but a corrected line is kept exactly as they wrote it.
        #expect(v.createdBy == .cortana)
        #expect(v.lecture.blocks.last?.text == "GDP = C + I + G + NX")
        #expect(v.lecture.blocks.last?.sources == sources)                   // sources can't be edited away
    }

    @Test func versionsAreImmutableAndRestoreAddsANewOne() async throws {
        let (env, p, lessonId) = try await approvedLesson(compose: composeJSON)
        await p.runUntilIdle()
        let lessons = LessonContentRepository(env.db)
        let all = try lessons.versions(lessonId)
        #expect(all.map(\.number) == [3, 2, 1])
        try lessons.restore(all[2].id)
        let now = try lessons.versions(lessonId)
        #expect(now.map(\.number) == [4, 3, 2, 1])
        #expect(now[0].createdBy == .restore && now[0].lecture == all[2].lecture)
        #expect(now[1].lecture == all[0].lecture)                            // v3 untouched
    }

    @Test func personalLayerAndReadingAids() async throws {
        let (env, _, lessonId) = try await approvedLesson()
        let lessons = LessonContentRepository(env.db)
        let anchor = try #require(try lessons.current(lessonId)?.lecture.blocks.first?.id)
        let noteId = try lessons.saveNote(lessonId: lessonId, anchorBlockId: anchor, body: "  حتماً امتحان میاد  ")
        try lessons.saveNote(id: noteId, lessonId: lessonId, anchorBlockId: anchor, body: "حتماً امتحان میاد!")
        #expect(throws: ValidationError.self) { try lessons.saveNote(lessonId: lessonId, anchorBlockId: nil, body: "  ") }
        #expect(try lessons.toggleHighlight(lessonId: lessonId, blockId: anchor))
        try lessons.addBookmark(lessonId: lessonId, blockId: anchor, label: "GDP")
        var r = try #require(try lessons.reading(lessonId))
        #expect(r.notes.map(\.body) == ["حتماً امتحان میاد!"])
        #expect(r.highlights.map(\.blockId) == [anchor])
        #expect(r.bookmarks.map(\.label) == ["GDP"])
        #expect(try !lessons.toggleHighlight(lessonId: lessonId, blockId: anchor))
        try lessons.deleteNote(noteId)
        r = try #require(try lessons.reading(lessonId))
        #expect(r.notes.isEmpty && r.highlights.isEmpty)
    }

    @Test func sourceLookupFindsTheHandwriting() async throws {
        let (env, _, lessonId) = try await approvedLesson()
        let lessons = LessonContentRepository(env.db)
        let ref = try #require(try lessons.current(lessonId)?.lecture.blocks.last?.sources.first)
        let loc = try #require(try lessons.source(for: ref))
        #expect(loc.segment.id == ref.segmentId)
        #expect(loc.blockRegion == NormalizedRect(x: 0.1, y: 0.3, w: 0.8, h: 0.1))
    }

    @Test func addingToExistingLessonAppends() async throws {
        let (env, p, lessonId) = try await approvedLesson()
        await p.runUntilIdle()
        let second = try env.imports.enqueue(fileAt: try env.makePNG(name: "two.png", seed: 3))
        try env.imports.setDestination(second.id, .existingLesson(lessonId: lessonId))
        await p.setStepBudget(8)
        await p.runUntilIdle()
        let v = try #require(try LessonContentRepository(env.db).current(lessonId))
        #expect(v.createdBy == .import)
        #expect(v.lecture.blocks.count == 4)
        #expect(Set(v.lecture.blocks.flatMap(\.sources).map(\.importId)).count == 2)
    }
}

@Suite(.timeLimit(.minutes(1))) struct LessonDesignTests {
    static let designedCompose = #"""
    {"sections":[{"title":"تولید ناخالص داخلی","style":{"art":"chartUp","accent":"blue","goal":"اجزای GDP را بشناسی."},"blocks":[
      {"type":"heading","lang":"fa","text":"تولید ناخالص داخلی","from":["u1"]},
      {"type":"formula","lang":"math","text":"GDP = C + I + G + (X − M)","latex":"GDP = C + I + G + (X - M)","from":["u2"]}]}],
     "enrichment":[],
     "visuals":[
      {"anchor":"u2","kind":"formulaParts","title":"اجزا","latex":"GDP = C + I + G + (X - M)",
       "items":[{"label":"مصرف","latex":"C"},{"label":"سرمایه‌گذاری","latex":"I"}]},
      {"anchor":"u2","kind":"cycle","items":[{"label":"a"},{"label":"b"}]},
      {"anchor":"nope","kind":"keyIdea","text":"x"},
      {"anchor":"u1","kind":"keyIdea","text":"GDP همه‌ی تولید نهایی است."}],
     "checkpoints":[
      {"anchor":"u2","question":"X − M چیست؟","options":["خالص صادرات","مصرف"],"answer":0,"explanation":"صادرات منهای واردات."},
      {"anchor":"u2","question":"bad","options":["a","b"],"answer":5,"explanation":""}]}
    """#

    @Test func composeStoresAValidatedDesign() async throws {
        let env = try Env()
        env.ai.configure { $0.transcribeJSON = twoBlocks; $0.composeJSON = Self.designedCompose }
        let item = try env.imports.enqueue(fileAt: try env.makePNG())
        try env.imports.setDestination(item.id, env.newLesson())
        await env.pipeline().runUntilIdle()
        let lessonId = try #require(try env.imports.item(item.id)?.lessonId)
        let v = try #require(try LessonContentRepository(env.db).current(lessonId))
        #expect(v.createdBy == .cortana)
        let design = try #require(v.enrichment.design)
        #expect(design.sections.values.first?.art == .chartUp)
        #expect(design.visuals.map(\.kind) == [.formulaParts, .keyIdea])      // 2-item cycle and unknown anchor dropped
        #expect(design.checkpoints.count == 1 && design.checkpoints[0].answer == 0)
        let blockIds = Set(v.lecture.blocks.map(\.id))
        #expect(design.visuals.allSatisfy { blockIds.contains($0.anchorBlockId) })
        // The design never touches the student's words.
        #expect(v.lecture.blocks.map(\.text) == ["تولید ناخالص داخلی", "GDP = C + I + G + (X − M)"])
    }

    /// A lesson as older versions of NEUROVA left it: organized by CORTANA, but with no design at all.
    static func legacyLesson(_ env: Env, _ p: ImportPipeline, seed: Int = 0) async throws -> String {
        let item = try env.imports.enqueue(fileAt: try env.makePNG(name: "legacy\(seed).png", seed: seed))
        try env.imports.setDestination(item.id, env.newLesson())
        await p.runUntilIdle()
        let lessonId = try #require(try env.imports.item(item.id)?.lessonId)
        let current = try #require(try LessonContentRepository(env.db).current(lessonId))
        try await env.db.writer.write { db in
            try LessonContentRepository.addVersion(db, lessonId: lessonId, lecture: current.lecture, enrichment: EnrichmentLayer(), by: .cortana)
        }
        return lessonId
    }

    @Test func lessonsWithoutADesignGetOneOnce() async throws {
        let env = try Env()
        env.ai.configure { $0.transcribeJSON = twoBlocks }
        let p = env.pipeline()
        let lessonId = try await Self.legacyLesson(env, p)
        #expect(try await p.designLegacyLessons() == 1)
        #expect(try await p.designLegacyLessons() == 0)                         // queued already
        env.ai.configure { $0.composeJSON = Self.designedCompose }
        await p.runUntilIdle()
        #expect(try LessonContentRepository(env.db).current(lessonId)?.enrichment.design?.visuals.isEmpty == false)
        #expect(try await p.designLegacyLessons() == 0)                         // designed now
        #expect(try await p.teachLegacyLessons() == 0)                          // and taught right after compose
    }
}

@Suite(.timeLimit(.minutes(1))) struct TeachingTests {
    static let teachJSON = #"""
    {"roadmap":[{"title":"اجزای GDP","detail":"می‌توانی GDP را حساب کنی.","section":0},{"title":"بعدی: تورم"}],
     "teaching":[
      {"anchor":"k1","kind":"overview","text":"در این بخش می‌فهمیم **GDP** چیست و چرا مهم است."},
      {"anchor":"k2","kind":"workedExample","text":"۱. C = 50\n۲. I = 20\n۳. GDP = 50 + 20 = 70","latex":"GDP = 70"},
      {"anchor":"k2","kind":"pitfall","text":"خالص صادرات می‌تواند منفی باشد."},
      {"anchor":"k99","kind":"summary","text":"نامعتبر"},
      {"anchor":"k2","kind":"poem","text":"نوع ناشناخته"}]}
    """#

    @Test func cortanaTeachesBeyondTheNotesWithoutTouchingThem() async throws {
        let env = try Env()
        env.ai.configure { $0.transcribeJSON = twoBlocks; $0.composeJSON = LessonDesignTests.designedCompose; $0.teachJSON = Self.teachJSON }
        let item = try env.imports.enqueue(fileAt: try env.makePNG())
        try env.imports.setDestination(item.id, env.newLesson())
        await env.pipeline().runUntilIdle()
        let lessonId = try #require(try env.imports.item(item.id)?.lessonId)
        let lessons = LessonContentRepository(env.db)
        let v = try #require(try lessons.current(lessonId))
        let composed = try #require(try lessons.versions(lessonId).first { $0.number == 2 })
        #expect(v.note == "teach" && v.lecture == composed.lecture)            // the student's words are untouched
        #expect(v.enrichment.blocks.map(\.kind) == [.overview, .workedExample, .pitfall])   // unknown key/kind dropped
        let design = try #require(v.enrichment.design)
        #expect(design.generation == 2)
        #expect(design.roadmap?.map(\.title) == ["اجزای GDP", "بعدی: تورم"])
        #expect(design.roadmap?.first?.sectionId == v.lecture.sections.first?.id && design.roadmap?.last?.sectionId == nil)
        #expect(design.visuals == composed.enrichment.design?.visuals)          // compose's visuals kept
        #expect(env.ai.calls("teach") == 1)
    }

    @Test func editingABlockRefreshesOnlyWhatCortanaMadeFromIt() async throws {
        let env = try Env()
        env.ai.configure { $0.transcribeJSON = twoBlocks; $0.composeJSON = LessonDesignTests.designedCompose; $0.teachJSON = Self.teachJSON }
        let item = try env.imports.enqueue(fileAt: try env.makePNG())
        try env.imports.setDestination(item.id, env.newLesson())
        let p = env.pipeline()
        await p.runUntilIdle()
        let lessonId = try #require(try env.imports.item(item.id)?.lessonId)
        let lessons = LessonContentRepository(env.db)
        let before = try #require(try lessons.current(lessonId))
        let formula = try #require(before.lecture.blocks.last)
        let heading = try #require(before.lecture.blocks.first)
        let headingVisuals = before.enrichment.design?.visuals.filter { $0.anchorBlockId == heading.id }

        // The student fixes the formula. CORTANA's work about the formula is now out of date; the rest is not.
        var edited = formula
        edited.text = "GDP = C + I + G + NX"; edited.latex = "GDP = C + I + G + NX"
        try lessons.updateLectureBlock(lessonId: lessonId, edited)
        #expect(try lessons.current(lessonId)?.enrichment.design?.staleBlockIds(in: try #require(try lessons.current(lessonId)).lecture) == [formula.id])
        env.ai.configure {
            $0.refreshJSON = #"""
            {"visuals":[{"anchor":"k2","kind":"formulaParts","title":"اجزا","latex":"GDP = C + I + G + NX",
               "items":[{"label":"مصرف","latex":"C"},{"label":"خالص صادرات","latex":"NX"}]},
              {"anchor":"k1","kind":"keyIdea","text":"must be ignored: not a target"}],
             "checkpoints":[{"anchor":"k2","question":"NX چیست؟","options":["خالص صادرات","مصرف"],"answer":0,"explanation":"صادرات منهای واردات."}],
             "teaching":[{"anchor":"k2","kind":"workedExample","text":"۱. NX = X − M"}]}
            """#
        }
        env.advance(10)                                                       // past the short refresh delay
        await p.runUntilIdle()
        let after = try #require(try lessons.current(lessonId))
        #expect(after.createdBy == .cortana && after.note == "refresh")
        #expect(after.lecture.blocks.last?.text == "GDP = C + I + G + NX")      // the student's edit stays
        let design = try #require(after.enrichment.design)
        #expect(design.staleBlockIds(in: after.lecture).isEmpty)
        #expect(design.visuals.filter { $0.anchorBlockId == formula.id }.map(\.latex) == ["GDP = C + I + G + NX"])
        #expect(design.visuals.filter { $0.anchorBlockId == heading.id } == headingVisuals)   // untouched
        #expect(design.checkpoints.map(\.question) == ["NX چیست؟"])
        #expect(after.enrichment.blocks.filter { $0.anchorBlockId == formula.id }.map(\.text) == ["۱. NX = X − M"])
        #expect(after.enrichment.blocks.contains { $0.anchorBlockId == heading.id && $0.kind == .overview })
        #expect(env.ai.calls("refresh") == 1)
    }

    @Test func theStudentCanAskCortanaToFixOneVisual() async throws {
        let env = try Env()
        env.ai.configure { $0.transcribeJSON = twoBlocks; $0.composeJSON = LessonDesignTests.designedCompose }
        let item = try env.imports.enqueue(fileAt: try env.makePNG())
        try env.imports.setDestination(item.id, env.newLesson())
        let p = env.pipeline()
        await p.runUntilIdle()
        let lessonId = try #require(try env.imports.item(item.id)?.lessonId)
        let lessons = LessonContentRepository(env.db)
        let before = try #require(try lessons.current(lessonId)?.enrichment.design)
        let target = try #require(before.visuals.first { $0.kind == .formulaParts })
        env.ai.configure {
            $0.refreshJSON = #"{"visuals":[{"anchor":"k2","kind":"formulaParts","title":"درست‌شده","latex":"GDP = C + I + G + (X - M)","items":[{"label":"مصرف","latex":"C"},{"label":"واردات","latex":"M"}]}],"checkpoints":[],"teaching":[]}"#
        }
        try await p.requestVisualFix(lessonId: lessonId, visualId: target.id, note: "M را جا انداختی")
        await p.runUntilIdle()
        let after = try #require(try lessons.current(lessonId)?.enrichment.design)
        #expect(after.visuals.count == before.visuals.count)
        let i = try #require(before.visuals.firstIndex { $0.id == target.id })
        #expect(after.visuals[i].title == "درست‌شده")                           // replaced in place
        #expect(after.checkpoints == before.checkpoints)
        let request = env.ai.state.withLock { $0.lastContent["refresh"] }?.compactMap { if case .text(let t) = $0 { t } else { nil } }.joined() ?? ""
        #expect(request.contains("<request>M را جا انداختی</request>"))
    }

    @Test func aNewImportRunsBeforeTheUpgradeBacklog() async throws {
        let env = try Env()
        env.ai.configure { $0.transcribeJSON = twoBlocks }
        let p = env.pipeline()
        _ = try await LessonDesignTests.legacyLesson(env, p)
        _ = try await LessonDesignTests.legacyLesson(env, p, seed: 2)
        // Simulate a backlog queued by 0.9.0 at normal priority.
        try await env.db.writer.write { db in
            try db.execute(sql: "DELETE FROM agent_task WHERE kind IN ('teach', 'compose') AND status = 'pending'")
        }
        #expect(try await p.teachLegacyLessons() == 2)
        try await env.db.writer.write { try $0.execute(sql: "UPDATE agent_task SET priority = 0 WHERE kind = 'teach'") }
        env.advance(60)
        let item = try env.imports.enqueue(fileAt: try env.makePNG(name: "new.png", seed: 5))
        try env.imports.setDestination(item.id, env.newLesson())
        #expect(try await p.teachLegacyLessons() == 0)                          // demotes the old backlog
        let next = try #require(try TaskRepository(env.db).claimNext(now: env.clock.now()))
        #expect(next.kind == "import")
    }

    @Test func manualVisualEditsAreTheStudentsVersion() async throws {
        let env = try Env()
        env.ai.configure { $0.transcribeJSON = twoBlocks; $0.composeJSON = LessonDesignTests.designedCompose }
        let item = try env.imports.enqueue(fileAt: try env.makePNG())
        try env.imports.setDestination(item.id, env.newLesson())
        await env.pipeline().runUntilIdle()
        let lessonId = try #require(try env.imports.item(item.id)?.lessonId)
        let lessons = LessonContentRepository(env.db)
        var visual = try #require(try lessons.current(lessonId)?.enrichment.design?.visuals.first)
        visual.title = "عنوان من"
        try lessons.updateVisual(lessonId: lessonId, visual, removing: visual.id)
        let v = try #require(try lessons.current(lessonId))
        #expect(v.createdBy == .user && v.enrichment.design?.visuals.first?.title == "عنوان من")
        try lessons.updateVisual(lessonId: lessonId, nil, removing: visual.id)
        #expect(try lessons.current(lessonId)?.enrichment.design?.visuals.contains { $0.id == visual.id } == false)
        #expect(try lessons.versions(lessonId).count == 5)                      // import, compose, teach, edit, remove
    }
}
