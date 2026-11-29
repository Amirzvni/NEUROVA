import Foundation
import GRDB
import NeurovaDomain
import NeurovaLearning
import Synchronization
import Testing
@testable import NeurovaStore

/// A library with one item of every searchable kind, each containing a unique marker word.
private struct SearchEnv {
    let db: AppDatabase
    let subject: Subject
    let lesson: Lesson

    init() throws {
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("search-\(UUID().uuidString)"))
        (db, _) = try AppDatabase.open(paths: paths)
        let lib = LibraryRepository(db)
        let c = try lib.save(Campus(name: "دانشگاه campusmarker"))
        let t = try lib.save(Term(campusId: c.id, name: "Fall termmarker"))
        subject = try lib.save(Subject(termId: t.id, name: "اقتصاد subjectmarker"))
        lesson = try lib.save(Lesson(subjectId: subject.id, number: 3, title: "تورم lessonmarker"))
        let blocks = [
            LectureBlock(id: "b1", type: .paragraph, lang: .fa, text: "كتاب تورم در سال ۱۴۰۳ blockmarker", sources: []),   // Arabic ك and Persian digits
            LectureBlock(id: "b2", type: .paragraph, lang: .fa, text: "قیمت‌ها بالا می‌رود", sources: []),
            LectureBlock(id: "b3", type: .formula, lang: .math, text: "GDP", latex: "GDP = C + I + G", sources: []),
        ]
        try db.writer.write { d in
            try LessonContentRepository.addVersion(d, lessonId: lesson.id, lecture: LectureLayer(sections: [LessonSection(id: "s", title: nil, blocks: blocks)]),
                                                   enrichment: EnrichmentLayer(blocks: [EnrichmentBlock(id: "e1", anchorBlockId: "b1", kind: .explanation, text: "enrichmentmarker")]),
                                                   by: .import)
            _ = try LearningRepository.insertCards(d, subjectId: subject.id, [
                NewCard(source: StudySource(lessonId: lesson.id, blockId: "b1"), front: "cardmarker?", back: "x", topic: nil),
            ], origin: .cortana, taskId: nil, now: .now)
        }
        _ = try LessonContentRepository(db).saveNote(lessonId: lesson.id, anchorBlockId: "b1", body: "notemarker")
        let quizId = try LearningRepository(db).requestQuiz(subjectId: subject.id, lessonIds: [lesson.id], title: "Quiz")
        try db.writer.write { d in
            try LearningRepository.saveQuestions(d, quizId: quizId, subjectId: subject.id, [
                NewQuestion(kind: .trueFalse, prompt: "questionmarker", answerBool: true, explanation: "", source: StudySource(lessonId: lesson.id, blockId: "b1"), topic: nil),
            ])
        }
        let chats = ChatRepository(db)
        let thread = try chats.thread(for: .lesson(lesson.id))
        let (_, reply) = try chats.addExchange(threadId: thread.id, text: "chatmarker question")
        try chats.complete(reply.id, segments: [ChatSegment(text: "answer", citations: [], outsideNotes: false)], proposals: [], model: nil)
        try AgentRepository(db).saveMemory(MemoryItem(kind: .goal, content: "memorymarker", source: .user))
        _ = try lib.save(CalendarItem(subjectId: subject.id, kind: .assignment, title: "calendarmarker", dueAt: .now.addingTimeInterval(86_400)))
        _ = try ImportRepository(db).enqueue(text: "x", title: "importmarker.txt")
        _ = try ExamPrepRepository(db).create(subjectId: subject.id, examId: nil, title: "prepmarker", lessonIds: [lesson.id])
        try SearchRepository(db).rebuild()
    }

    func kinds(_ text: String) throws -> Set<SearchKind> { Set(try SearchRepository(db).search(.plain(text)).map(\.kind)) }
}

@Suite struct SearchTests {
    @Test func everyEntityTypeIsSearchable() throws {
        let env = try SearchEnv()
        let expected: [String: SearchKind] = [
            "campusmarker": .campus, "termmarker": .term, "subjectmarker": .subject, "lessonmarker": .lesson, "blockmarker": .block,
            "enrichmentmarker": .enrichment, "notemarker": .note, "cardmarker": .card, "questionmarker": .question, "chatmarker": .chat,
            "memorymarker": .memory, "calendarmarker": .calendar, "importmarker": .importItem, "prepmarker": .examPrep,
        ]
        for (marker, kind) in expected { #expect(try env.kinds(marker) == [kind], "\(marker)") }
        #expect(Set(expected.values) == Set(SearchKind.allCases))
    }

    @Test func persianNormalization() throws {
        let env = try SearchEnv()
        #expect(try env.kinds("کتاب").contains(.block))                    // ك in the notes, ک typed
        #expect(try env.kinds("كتاب").contains(.block))                    // and the other way round
        #expect(try env.kinds("1403").contains(.block))                    // Latin digits find Persian digits
        #expect(try env.kinds("۱۴۰۳").contains(.block))
        #expect(try env.kinds("١٤٠٣").contains(.block))                    // Arabic-Indic digits too
        #expect(try env.kinds("قیمت ها").contains(.block))                 // ZWNJ as space
        #expect(try env.kinds("قیمت‌ها").contains(.block))                 // ZWNJ typed
        #expect(try env.kinds("قیمتها").contains(.block))                  // ZWNJ omitted
        #expect(try env.kinds("تور").contains(.lesson))                    // prefix
        #expect(try env.kinds("gdp").contains(.block))                     // case-insensitive, LaTeX searchable
        #expect(try SearchRepository(env.db).search(.plain("   ")).isEmpty)
        #expect(try SearchRepository(env.db).search(.plain("\"*)(")).isEmpty) // FTS syntax is neutralized, no error
    }

    @Test func snippetsKeepTheOriginalTextAndMarkMatches() throws {
        let env = try SearchEnv()
        let hit = try #require(try SearchRepository(env.db).search(.plain("کتاب")).first { $0.kind == .block })
        #expect(hit.snippet.map(\.text).joined() == "كتاب تورم در سال ۱۴۰۳ blockmarker")   // shown as written
        #expect(hit.snippet.first { $0.match }?.text.hasPrefix("كتاب") == true)
        #expect(hit.title == env.lesson.title && hit.lessonId == env.lesson.id && hit.lessonNumber == 3)
    }

    @Test func trashedThingsAreNotFound() throws {
        let env = try SearchEnv()
        try LibraryRepository(env.db).trash(.subject, id: env.subject.id)
        try SearchRepository(env.db).rebuild()
        #expect(try env.kinds("blockmarker").isEmpty)
        #expect(try env.kinds("subjectmarker").isEmpty)
        #expect(try env.kinds("campusmarker") == [.campus])
    }

    @Test func alternativesAndFilters() throws {
        let env = try SearchEnv()
        let repo = SearchRepository(env.db)
        let either = try repo.search(SearchQuery(groups: [["cardmarker"], ["notemarker"]]))
        #expect(Set(either.map(\.kind)) == [.card, .note])
        #expect(try repo.search(SearchQuery(groups: [["cardmarker"], ["notemarker"]], kinds: [.note])).map(\.kind) == [.note])
        #expect(try repo.search(SearchQuery(groups: [["blockmarker"]], subjectId: "other")).isEmpty)
    }

    @Test func relatedLessonsShareDistinctiveWords() throws {
        let env = try SearchEnv()
        let lib = LibraryRepository(env.db)
        func lesson(_ n: Int, _ texts: [String]) throws -> String {
            let l = try lib.save(Lesson(subjectId: env.subject.id, number: n, title: "L\(n)"))
            try env.db.writer.write { d in
                try LessonContentRepository.addVersion(d, lessonId: l.id, lecture: LectureLayer(sections: [LessonSection(id: "s", title: nil,
                    blocks: texts.enumerated().map { LectureBlock(id: "l\(n)-\($0.offset)", type: .paragraph, lang: .fa, text: $0.element, sources: []) })]),
                    enrichment: EnrichmentLayer(), by: .import)
            }
            return l.id
        }
        let a = try lesson(10, ["نرخ بهره بانک مرکزی", "نرخ بهره و تورم", "سیاست انبساطی بانک مرکزی"])
        let b = try lesson(11, ["بانک مرکزی نرخ بهره را بالا برد", "سیاست انبساطی"])
        _ = try lesson(12, ["فیزیک حرکت جسم", "شتاب و نیرو"])
        try SearchRepository(env.db).rebuild()
        let related = try SearchRepository(env.db).relatedLessons(a)
        #expect(related.first?.lessonId == b)
        #expect(related.allSatisfy { $0.title != "L12" })
        #expect(related.first.map { Set($0.sharedTerms).isSuperset(of: ["بهره"]) } == true)
    }

    @Test func indexRebuildIsIdempotent() throws {
        let env = try SearchEnv()
        let n1 = try SearchRepository(env.db).rebuild()
        let n2 = try SearchRepository(env.db).rebuild()
        #expect(n1 == n2 && n1 > 14)
        #expect(try env.kinds("blockmarker") == [.block])
    }
}

final class FakeCalendar: ExternalCalendarWriter {
    let writes = Mutex<[String]>([])
    func addEvent(title: String, start: Date, end: Date, notes: String) async throws -> String {
        writes.withLock { $0.append("event:\(title)"); return "ev-\($0.count)" }
    }
    func addReminder(title: String, due: Date, notes: String) async throws -> String {
        writes.withLock { $0.append("reminder:\(title)"); return "rm-\($0.count)" }
    }
    var count: Int { writes.withLock { $0.count } }
}

@Suite struct CalendarExportTests {
    @Test func onlyAnApprovalWritesAndNeverTwice() async throws {
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString)"))
        let (db, _) = try AppDatabase.open(paths: paths)
        let lib = LibraryRepository(db)
        let c = try lib.save(Campus(name: "C")); let t = try lib.save(Term(campusId: c.id, name: "T"))
        let s = try lib.save(Subject(termId: t.id, name: "S"))
        let exam = try lib.save(CalendarItem(subjectId: s.id, title: "Midterm", dueAt: .now.addingTimeInterval(5 * 86_400)))
        let fake = FakeCalendar()
        let exporter = CalendarExporter(db, writer: fake)

        // Planning, adjusting and drafting never reach the calendar.
        let planner = PlannerRepository(db)
        try planner.setAvailability(Availability(minutes: [1: 60, 2: 60, 3: 60, 4: 60, 5: 60, 6: 60, 7: 60]))
        let plan = try planner.generate(today: .now, days: 7, calendar: Calendar(identifier: .gregorian))
        if let item = plan.items.first { try planner.setDone(item.id, true) }
        let draft = ExportDraft(target: .calendarEvent, source: .calendarItem(exam.id), title: "Midterm", start: exam.dueAt, end: nil, notes: "")
        #expect(fake.count == 0)

        let ref = try await exporter.export(ExportApproval(confirming: draft))
        #expect(fake.count == 1 && ref == "ev-1")
        #expect(try planner.assignments().first { $0.id == exam.id }?.externalRef == "ev-1")
        // A second approval for the same item returns the existing event instead of adding another.
        #expect(try await exporter.export(ExportApproval(confirming: draft)) == "ev-1")
        #expect(fake.count == 1)
        let missing = ExportDraft(target: .reminder, source: .calendarItem("nope"), title: "x", start: .now, end: nil, notes: "")
        await #expect(throws: CalendarExportError.sourceMissing) { _ = try await exporter.export(ExportApproval(confirming: missing)) }
        #expect(fake.count == 1)
    }
}

@Suite struct PlannerStoreTests {
    @Test func planFromTheLibraryCanBeAdjustedWithinDeadlines() throws {
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("plan-\(UUID().uuidString)"))
        let (db, _) = try AppDatabase.open(paths: paths)
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Asia/Tehran")!
        let today = cal.date(from: DateComponents(year: 2027, month: 1, day: 16, hour: 8))!
        let lib = LibraryRepository(db)
        let c = try lib.save(Campus(name: "C")); let t = try lib.save(Term(campusId: c.id, name: "T"))
        let s = try lib.save(Subject(termId: t.id, name: "Macro"))
        for n in 1...3 {
            let l = try lib.save(Lesson(subjectId: s.id, number: n, title: "L\(n)"))
            try db.writer.write { d in
                try LessonContentRepository.addVersion(d, lessonId: l.id, lecture: LectureLayer(sections: []), enrichment: EnrichmentLayer(), by: .import)
            }
        }
        let exam = try lib.save(CalendarItem(subjectId: s.id, kind: .exam, title: "Midterm", dueAt: cal.date(byAdding: .day, value: 4, to: today)!))
        let hw = try lib.save(CalendarItem(subjectId: s.id, kind: .assignment, title: "HW", dueAt: cal.date(byAdding: .day, value: 2, to: today)!))
        let done = try lib.save(CalendarItem(subjectId: s.id, kind: .assignment, title: "Done HW", dueAt: cal.date(byAdding: .day, value: 1, to: today)!))
        let repo = PlannerRepository(db)
        try repo.setEstimate(hw.id, minutes: 90)
        try repo.setCompleted(done.id, true)
        #expect(throws: PlannerError.invalidMinutes) { try repo.setEstimate(hw.id, minutes: 0) }
        try repo.setAvailability(Availability(minutes: [1: 120, 2: 120, 3: 120, 4: 120, 5: 120, 6: 120, 7: 120]))

        let input = try repo.input(today: today, days: 7, calendar: cal)
        #expect(input.deadlines.first { $0.id == exam.id }?.minutes == 3 * 30 + 45)   // 3 lessons with notes + practice exam
        #expect(input.deadlines.first { $0.id == hw.id }?.minutes == 90)
        #expect(!input.deadlines.contains { $0.id == done.id })                     // finished work isn't planned

        let first = try repo.generate(today: today, days: 7, calendar: cal)
        #expect(first.items.contains { $0.kind == .practiceExam })
        let examItem = try #require(first.items.first { $0.refId == exam.id })
        #expect(throws: PlannerError.afterDeadline) { try repo.move(examItem.id, toDay: "2027-01-20") }   // exam day itself
        let used = try repo.move(examItem.id, toDay: "2027-01-16")
        #expect(used > 0)
        try repo.setMinutes(examItem.id, 25)
        try repo.setDone(examItem.id, true)
        let adjusted = try #require(try repo.activePlan())
        let moved = try #require(adjusted.items.first { $0.id == examItem.id })
        #expect(moved.day == "2027-01-16" && moved.minutes == 25 && moved.done)

        let second = try repo.generate(today: today, days: 7, calendar: cal)
        #expect(second.id != first.id)
        let archived = try db.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM study_plan WHERE status = 'archived'") }
        #expect(archived == 1)                                                    // old plan kept, not deleted
    }
}
