import Foundation
import Testing
@testable import NeurovaDomain

@Suite struct LessonNumberingTests {
    @Test func suggestsOneForEmptySubject() {
        #expect(LessonNumbering.suggestNext(existing: []) == 1)
    }

    @Test func suggestsAfterHighestEvenWithGaps() {
        #expect(LessonNumbering.suggestNext(existing: [1, 2, 3]) == 4)
        #expect(LessonNumbering.suggestNext(existing: [1, 2, 5]) == 6)   // a missed session stays missed
        #expect(LessonNumbering.suggestNext(existing: [4, 2, 7, 1]) == 8) // order doesn't matter
        #expect(LessonNumbering.suggestNext(existing: [3, 3]) == 4)
    }

    @Test func findsDuplicates() {
        #expect(LessonNumbering.duplicates(in: [1, 2, 2, 3, 3, 3]) == [2, 3])
        #expect(LessonNumbering.duplicates(in: [1, 2, 3]).isEmpty)
    }

    @Test func sortsByNumberThenDateThenCreation() {
        let d1 = Date(timeIntervalSince1970: 1_000), d2 = Date(timeIntervalSince1970: 2_000)
        let a = Lesson(subjectId: "s", number: 2, title: "a", createdAt: d1)
        let b = Lesson(subjectId: "s", number: 1, title: "b", lectureDate: d2)
        let c = Lesson(subjectId: "s", number: 1, title: "c", lectureDate: d1)
        let d = Lesson(subjectId: "s", number: 1, title: "d")
        #expect(LessonNumbering.sorted([a, b, c, d]).map(\.title) == ["c", "b", "d", "a"])
    }

    @Test func renumbersInGivenOrder() {
        let ls = [Lesson(subjectId: "s", number: 5, title: "x"), Lesson(subjectId: "s", number: 2, title: "y")]
        #expect(LessonNumbering.renumbered(ls).map(\.number) == [1, 2])
    }
}

@Suite struct ValidationTests {
    @Test func namesAreTrimmedAndRequired() throws {
        #expect(try Validation.name("  فیزیک ۱  ") == "فیزیک ۱")
        #expect(throws: ValidationError.emptyName) { try Validation.name("   \n") }
        #expect(throws: ValidationError.nameTooLong(max: 120)) { try Validation.name(String(repeating: "x", count: 121)) }
    }

    @Test func dateRangeAndLessonNumber() throws {
        let now = Date()
        #expect(throws: ValidationError.endBeforeStart) { try Validation.dateRange(now, now.addingTimeInterval(-1)) }
        try Validation.dateRange(now, nil)
        #expect(throws: ValidationError.invalidLessonNumber) { try Validation.lessonNumber(0) }
        try Validation.lessonNumber(12)
    }
}
