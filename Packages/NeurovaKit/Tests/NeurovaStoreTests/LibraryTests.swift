import Foundation
import GRDB
import Testing
import NeurovaDomain
@testable import NeurovaStore

/// Builds Campus › Term › Subject › lessons and returns their ids.
private struct Fixture {
    let db: AppDatabase
    let repo: LibraryRepository
    let campus: Campus, term: Term, subject: Subject
    var lessons: [Lesson] = []

    init(lessonNumbers: [Int] = []) throws {
        db = try AppDatabase.inMemory()
        repo = LibraryRepository(db)
        campus = try repo.save(Campus(name: "Mehr Alborz"))
        term = try repo.save(Term(campusId: campus.id, name: "پاییز ۱۴۰۵"))
        subject = try repo.save(Subject(termId: term.id, name: "اقتصاد کلان", primaryLanguage: .persian))
        for n in lessonNumbers {
            lessons.append(try repo.save(Lesson(subjectId: subject.id, number: n, title: "جلسه \(n)")))
        }
    }
}

@Suite struct LibraryCRUDTests {
    @Test func createReadUpdate() throws {
        var f = try Fixture(lessonNumbers: [1, 2])
        var snapshot = try f.repo.snapshot()
        #expect(snapshot.counts == HierarchyCounts(campuses: 1, terms: 1, subjects: 1, lessons: 2))
        #expect(snapshot.campuses[0].terms[0].subjects[0].lessonCount == 2)

        var renamed = f.campus
        renamed.name = "  دانشگاه مهر البرز "
        try f.repo.save(renamed)
        f.lessons[0].title = "Intro to GDP"
        try f.repo.save(f.lessons[0])
        snapshot = try f.repo.snapshot()
        #expect(snapshot.campuses[0].campus.name == "دانشگاه مهر البرز")
        #expect(try f.repo.subjectDetail(f.subject.id)?.lessons.first?.title == "Intro to GDP")
    }

    @Test func invalidInputIsRejectedAndNothingWritten() throws {
        let f = try Fixture()
        #expect(throws: ValidationError.emptyName) { try f.repo.save(Campus(name: "  ")) }
        #expect(throws: ValidationError.endBeforeStart) {
            try f.repo.save(Term(campusId: f.campus.id, name: "x", startsOn: .now, endsOn: .now.addingTimeInterval(-86_400)))
        }
        #expect(throws: ValidationError.invalidLessonNumber) {
            try f.repo.save(Lesson(subjectId: f.subject.id, number: 0, title: "bad"))
        }
        #expect(try f.repo.snapshot().counts == HierarchyCounts(campuses: 1, terms: 1, subjects: 1, lessons: 0))
    }

    @Test func newItemsAppendToTheEndAndCanBeReordered() throws {
        let f = try Fixture()
        let b = try f.repo.save(Campus(name: "Sharif"))
        let c = try f.repo.save(Campus(name: "German B2"))
        #expect(try f.repo.snapshot().campuses.map(\.campus.name) == ["Mehr Alborz", "Sharif", "German B2"])
        try f.repo.move(.campus, orderedIds: [c.id, f.campus.id, b.id])
        #expect(try f.repo.snapshot().campuses.map(\.campus.name) == ["German B2", "Mehr Alborz", "Sharif"])
    }

    @Test func persistsAcrossReopen() throws {
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("lib-\(UUID().uuidString)"))
        do {
            let (db, _) = try AppDatabase.open(paths: paths)
            let repo = LibraryRepository(db)
            let c = try repo.save(Campus(name: "Sharif"))
            let t = try repo.save(Term(campusId: c.id, name: "Spring"))
            let s = try repo.save(Subject(termId: t.id, name: "فیزیک ۱"))
            try repo.save(Lesson(subjectId: s.id, number: 1, title: "Kinematics", lectureDate: .now))
            try repo.save(CalendarItem(subjectId: s.id, title: "Midterm", dueAt: .now.addingTimeInterval(86_400 * 7)))
            try db.close()
        }
        let (db, _) = try AppDatabase.open(paths: paths)
        let snapshot = try LibraryRepository(db).snapshot()
        #expect(snapshot.counts == HierarchyCounts(campuses: 1, terms: 1, subjects: 1, lessons: 1))
        #expect(snapshot.upcoming.map(\.item.title) == ["Midterm"])
        #expect(snapshot.campuses[0].terms[0].subjects[0].nextExam?.title == "Midterm")
    }
}

@Suite struct LessonLibraryTests {
    @Test func nextNumberHandlesGapsAndIgnoresTrash() throws {
        let f = try Fixture(lessonNumbers: [1, 2, 5])
        #expect(try f.repo.nextLessonNumber(subjectId: f.subject.id) == 6)
        try f.repo.trash(.lesson, id: f.lessons[2].id)
        #expect(try f.repo.nextLessonNumber(subjectId: f.subject.id) == 3)
        #expect(try f.repo.subjectDetail(f.subject.id)?.suggestedNextNumber == 3)
    }

    @Test func libraryIsChronologicalAndFlagsDuplicates() throws {
        let f = try Fixture(lessonNumbers: [3, 1, 2, 2])
        let detail = try #require(try f.repo.subjectDetail(f.subject.id))
        #expect(detail.lessons.map(\.number) == [1, 2, 2, 3])
        #expect(detail.duplicateNumbers == [2])
    }

    @Test func reorderRenumbers() throws {
        let f = try Fixture(lessonNumbers: [1, 2, 3])
        let ids = f.lessons.map(\.id)
        try f.repo.reorderLessons(subjectId: f.subject.id, orderedIds: [ids[2], ids[0], ids[1]])
        let detail = try #require(try f.repo.subjectDetail(f.subject.id))
        #expect(detail.lessons.map(\.title) == ["جلسه 3", "جلسه 1", "جلسه 2"])
        #expect(detail.lessons.map(\.number) == [1, 2, 3])
    }

    @Test func examDatesAreOrderedAndDeletable() throws {
        let f = try Fixture()
        let later = try f.repo.save(CalendarItem(subjectId: f.subject.id, title: "Final", dueAt: .now.addingTimeInterval(86_400 * 30)))
        try f.repo.save(CalendarItem(subjectId: f.subject.id, title: "Midterm", dueAt: .now.addingTimeInterval(86_400 * 5)))
        try f.repo.save(CalendarItem(subjectId: f.subject.id, title: "Old quiz", dueAt: .now.addingTimeInterval(-86_400 * 5)))
        #expect(try f.repo.subjectDetail(f.subject.id)?.calendarItems.map(\.title) == ["Old quiz", "Midterm", "Final"])
        #expect(try f.repo.snapshot().upcoming.map(\.item.title) == ["Midterm", "Final"])
        try f.repo.deleteCalendarItem(id: later.id)
        #expect(try f.repo.snapshot().upcoming.map(\.item.title) == ["Midterm"])
    }
}

@Suite struct TrashTests {
    @Test func trashingHidesDescendantsAndRestoreBringsThemBack() throws {
        let f = try Fixture(lessonNumbers: [1, 2])
        try f.repo.save(CalendarItem(subjectId: f.subject.id, title: "Midterm", dueAt: .now.addingTimeInterval(86_400)))
        try f.repo.trash(.campus, id: f.campus.id)
        var s = try f.repo.snapshot()
        #expect(s.counts == HierarchyCounts())
        #expect(s.upcoming.isEmpty)          // exams of hidden subjects are hidden too
        #expect(s.trashCount == 1)
        #expect(try f.repo.subjectDetail(f.subject.id) == nil)

        try f.repo.restore(.campus, id: f.campus.id)
        s = try f.repo.snapshot()
        #expect(s.counts == HierarchyCounts(campuses: 1, terms: 1, subjects: 1, lessons: 2))
        #expect(s.trashCount == 0)
    }

    @Test func restoringAChildAlsoRestoresTrashedAncestors() throws {
        let f = try Fixture(lessonNumbers: [1])
        try f.repo.trash(.lesson, id: f.lessons[0].id)
        try f.repo.trash(.campus, id: f.campus.id)
        try f.repo.restore(.lesson, id: f.lessons[0].id)
        #expect(try f.repo.snapshot().counts == HierarchyCounts(campuses: 1, terms: 1, subjects: 1, lessons: 1))
    }

    @Test func permanentDeleteRequiresTrashAndCascades() throws {
        let f = try Fixture(lessonNumbers: [1, 2])
        #expect(throws: LibraryError.notInTrash) { try f.repo.deletePermanently(.campus, id: f.campus.id) }
        #expect(try f.repo.contents(of: .campus, id: f.campus.id) == HierarchyCounts(terms: 1, subjects: 1, lessons: 2))

        try f.repo.trash(.campus, id: f.campus.id)
        try f.repo.deletePermanently(.campus, id: f.campus.id)
        let remaining = try f.db.writer.read { db in
            try ["campus", "term", "subject", "lesson"].map { try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \($0)") ?? -1 }
        }
        #expect(remaining == [0, 0, 0, 0])
        #expect(throws: LibraryError.notFound) { try f.repo.deletePermanently(.campus, id: f.campus.id) }
    }

    @Test func trashListShowsPathsNewestFirst() throws {
        let f = try Fixture(lessonNumbers: [1])
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        try f.repo.trash(.lesson, id: f.lessons[0].id, now: t0)
        try f.repo.trash(.term, id: f.term.id, now: t0.addingTimeInterval(60))
        let items = try f.repo.trashedItems()
        #expect(items.map(\.kind) == [.term, .lesson])
        #expect(items[1].path == "Mehr Alborz › پاییز ۱۴۰۵ › اقتصاد کلان")
        #expect(items[1].name == "جلسه 1")
        #expect(items[0].path == "Mehr Alborz")
    }

    @Test func emptyTrashOnlyRemovesTrashed() throws {
        let f = try Fixture(lessonNumbers: [1, 2])
        try f.repo.trash(.lesson, id: f.lessons[0].id)
        #expect(try f.repo.emptyTrash() == 1)
        #expect(try f.repo.snapshot().counts.lessons == 1)
    }

    @Test func trashingTwiceKeepsOriginalTimestampAndUnknownIdFails() throws {
        let f = try Fixture()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        try f.repo.trash(.subject, id: f.subject.id, now: t0)
        try f.repo.trash(.subject, id: f.subject.id, now: t0.addingTimeInterval(500))
        #expect(try f.repo.trashedItems().first?.trashedAt == t0)
        #expect(throws: LibraryError.notFound) { try f.repo.trash(.subject, id: "nope") }
    }
}

@Suite struct MigrationV2Tests {
    @Test func upgradingAV1DatabaseKeepsDataAndBacksUpFirst() throws {
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("mig-\(UUID().uuidString)"))
        try paths.ensureDirectories()
        // Build a database exactly as Phase 1 shipped it (v1 only) with real data.
        do {
            let pool = try DatabasePool(path: paths.database.path)
            try AppDatabase.migrator.migrate(pool, upTo: "v1_hierarchy_settings")
            try pool.write { db in
                try Campus(id: "c1", name: "Sharif").insert(db)
                try Term(id: "t1", campusId: "c1", name: "Fall").insert(db)
            }
            try pool.close()
        }
        let (db, report) = try AppDatabase.open(paths: paths)
        #expect(report.appliedMigrations == Array(AppDatabase.migrator.migrations.dropFirst()))
        let backup = try #require(report.preMigrationBackup)
        let backedUp = try DatabaseQueue(path: backup.path).read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM term") }
        #expect(backedUp == 1)
        let repo = LibraryRepository(db)
        #expect(try repo.snapshot().counts == HierarchyCounts(campuses: 1, terms: 1))
        let s = try repo.save(Subject(termId: "t1", name: "Physics"))
        try repo.save(Lesson(subjectId: s.id, number: 1, title: "Intro"))
        #expect(try repo.snapshot().counts.lessons == 1)
    }
}

@Suite struct MigrationV3Tests {
    @Test func upgradingAPhase2DatabaseKeepsLessonsAndAddsImportTables() throws {
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("mig3-\(UUID().uuidString)"))
        try paths.ensureDirectories()
        do {   // exactly what 0.2.0 shipped: v1 + v2, with a lesson
            let pool = try DatabasePool(path: paths.database.path)
            try AppDatabase.migrator.migrate(pool, upTo: "v2_lessons_calendar")
            try pool.write { db in
                try Campus(id: "c", name: "Mehr Alborz").insert(db)
                try Term(id: "t", campusId: "c", name: "Fall").insert(db)
                try Subject(id: "s", termId: "t", name: "اقتصاد کلان").insert(db)
                try Lesson(id: "l", subjectId: "s", number: 1, title: "جلسه ۱").insert(db)
            }
            try pool.close()
        }
        let (db, report) = try AppDatabase.open(paths: paths)
        #expect(report.appliedMigrations == Array(AppDatabase.migrator.migrations.dropFirst(2)))
        #expect(report.preMigrationBackup != nil)
        #expect(try LibraryRepository(db).subjectDetail("s")?.lessons.map(\.title) == ["جلسه ۱"])
        let item = try ImportRepository(db).enqueue(text: "GDP", title: "note")
        #expect(item.status == .queued)
        #expect(try TaskRepository(db).tasks().count == 1)
    }
}

@Suite struct MigrationV4Tests {
    @Test func approvedLessonsFromV3GetAReadableVersion() throws {
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("mig4-\(UUID().uuidString)"))
        try paths.ensureDirectories()
        do {   // what 0.3.0 shipped: an approved import linked to a lesson, but no versions
            let pool = try DatabasePool(path: paths.database.path)
            try AppDatabase.migrator.migrate(pool, upTo: "v3_import_pipeline")
            let blocks = [ExtractedBlock(id: "s0-b0", type: .heading, lang: .fa, text: "ساختار سرمایه‌گذاری", confidence: 0.9),
                          ExtractedBlock(id: "s0-b1", type: .listItem, lang: .fa, text: "تو کدوم بازار پول بریزیم؟ → اقتصاد کلان", confidence: 0.9)]
            let json = String(decoding: try JSONEncoder.neurova.encode(blocks), as: UTF8.self)
            try pool.write { db in
                try Campus(id: "c", name: "C").insert(db); try Term(id: "t", campusId: "c", name: "T").insert(db)
                try Subject(id: "s", termId: "t", name: "اقتصاد کلان").insert(db)
                try Lesson(id: "l", subjectId: "s", number: 4, title: "ساختار سرمایه‌گذاری", status: .inReview).insert(db)
                try db.execute(sql: "INSERT INTO source_document(id, sha256, format, original_filename, byte_size, page_count, stored_path, imported_at) VALUES ('d','h','jpeg','n.jpg',1,1,'o',?)", arguments: [Date()])
                try db.execute(sql: "INSERT INTO source_page(id, document_id, page_index, width_pt, height_pt) VALUES ('p','d',0,1,1)")
                try db.execute(sql: "INSERT INTO source_segment(id, page_id, segment_index, rect_x, rect_y, rect_w, rect_h, render_path, pixel_w, pixel_h) VALUES ('g','p',0,0,0,1,1,'r',1,1)")
                try db.execute(sql: "INSERT INTO import_item(id, document_id, status, display_name, lesson_id, created_at, updated_at) VALUES ('i','d','approved','n.jpg','l',?,?)", arguments: [Date(), Date()])
                try db.execute(sql: "INSERT INTO segment_transcription(id, import_item_id, segment_id, pass, blocks_json, created_at) VALUES ('x','i','g',1,?,?)", arguments: [json, Date()])
                try db.execute(sql: "INSERT INTO lesson_source(lesson_id, import_item_id) VALUES ('l','i')")
            }
            try pool.close()
        }
        let (db, report) = try AppDatabase.open(paths: paths)
        #expect(report.appliedMigrations.contains("v4_lesson_content"))
        let v = try #require(try LessonContentRepository(db).current("l"))
        #expect(v.createdBy == .import)
        #expect(v.lecture.blocks.map(\.text) == ["ساختار سرمایه‌گذاری", "تو کدوم بازار پول بریزیم؟ → اقتصاد کلان"])
        #expect(v.lecture.blocks.first?.sources == [SourceRef(importId: "i", segmentId: "g", blockId: "s0-b0")])
    }
}
