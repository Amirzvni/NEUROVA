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
        #expect(v.createdBy == .cortana && v.number == 2)
        #expect(v.report?.isClean == true)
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
        #expect(v.createdBy == .user)
        #expect(v.lecture.blocks.last?.text == "GDP = C + I + G + NX")
        #expect(v.lecture.blocks.last?.sources == sources)                   // sources can't be edited away
    }

    @Test func versionsAreImmutableAndRestoreAddsANewOne() async throws {
        let (env, p, lessonId) = try await approvedLesson(compose: composeJSON)
        await p.runUntilIdle()
        let lessons = LessonContentRepository(env.db)
        let all = try lessons.versions(lessonId)
        #expect(all.map(\.number) == [2, 1])
        try lessons.restore(all[1].id)
        let now = try lessons.versions(lessonId)
        #expect(now.map(\.number) == [3, 2, 1])
        #expect(now[0].createdBy == .restore && now[0].lecture == all[1].lecture)
        #expect(now[1].lecture == all[0].lecture)                            // v2 untouched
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

    @Test func lessonsWithoutADesignGetOneOnce() async throws {
        let env = try Env()
        env.ai.configure { $0.transcribeJSON = twoBlocks }                      // compose returns no design
        let item = try env.imports.enqueue(fileAt: try env.makePNG())
        try env.imports.setDestination(item.id, env.newLesson())
        let p = env.pipeline()
        await p.runUntilIdle()
        #expect(try await p.designLegacyLessons() == 1)
        #expect(try await p.designLegacyLessons() == 0)                         // queued already
        env.ai.configure { $0.composeJSON = Self.designedCompose.replacingOccurrences(of: "\"u1\"", with: "\"u1\"") }
        await p.runUntilIdle()
        let lessonId = try #require(try env.imports.item(item.id)?.lessonId)
        #expect(try LessonContentRepository(env.db).current(lessonId)?.enrichment.design != nil)
        #expect(try await p.designLegacyLessons() == 0)                         // designed now
    }
}
