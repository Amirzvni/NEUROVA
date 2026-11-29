import Foundation
import Testing
@testable import NeurovaLearning

@Suite struct PlannerTests {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Asia/Tehran")!; return c }()
    /// Saturday 2027-01-16, 08:00 Tehran.
    var today: Date { cal.date(from: DateComponents(year: 2027, month: 1, day: 16, hour: 8))! }
    func day(_ n: Int, hour: Int = 9) -> Date { cal.date(byAdding: .day, value: n, to: cal.date(bySettingHour: hour, minute: 0, second: 0, of: today)!)! }

    /// Weekdays: Sat 120, Sun 90, Mon 0, Tue 60, Wed 0, Thu 180, Fri 30.
    let availability = Availability(minutes: [7: 120, 1: 90, 2: 0, 3: 60, 4: 0, 5: 180, 6: 30])

    func check(_ r: PlanResult, _ input: PlanInput) {
        for d in 0..<input.days { #expect(r.used(day: d) <= r.capacity[d], "day \(d) over capacity") }
        for item in r.items {
            if let dl = input.deadlines.first(where: { $0.id == item.refId }) {
                let dueDay = cal.dateComponents([.day], from: cal.startOfDay(for: input.today), to: cal.startOfDay(for: dl.due)).day!
                if dl.kind == .exam { #expect(item.day < dueDay, "exam work on/after exam day") } else { #expect(item.day <= dueDay) }
            }
        }
    }

    @Test func respectsAvailabilityAndDeadlines() {
        let input = PlanInput(today: today, days: 14, availability: availability, deadlines: [
            PlanDeadline(id: "exam", kind: .exam, subjectId: "macro", title: "Macro midterm", due: day(6), minutes: 240),   // 450 free − 38 reviews − 150 homework = 262 ≥ 240
            PlanDeadline(id: "hw", kind: .assignment, subjectId: "stats", title: "Stats HW", due: day(2, hour: 23), minutes: 150),
        ], reviews: [0: ["macro": 20], 1: ["macro": 10], 3: ["stats": 8]])
        let r = StudyPlanner.plan(input, calendar: cal)
        check(r, input)
        #expect(r.capacity.prefix(7) == [120, 90, 0, 60, 0, 180, 30])
        #expect(r.items.filter { $0.day == 2 || $0.day == 4 }.isEmpty)          // no time declared → nothing planned
        #expect(r.items.first?.kind == .review)                                     // reviews come first each day
        #expect(r.items.filter { $0.refId == "hw" }.reduce(0) { $0 + $1.minutes } == 150)
        #expect(r.items.filter { $0.refId == "exam" }.reduce(0) { $0 + $1.minutes } == 240)
        let practice = r.items.first { $0.kind == .practiceExam }
        #expect(practice?.day == 5)                                                 // the last free day before the exam
        #expect(r.shortfalls.isEmpty)
        #expect(StudyPlanner.plan(input, calendar: cal) == r)                       // deterministic
    }

    @Test func reportsWhatDoesNotFit() {
        let input = PlanInput(today: today, days: 7, availability: Availability(minutes: [7: 60, 1: 30]), deadlines: [
            PlanDeadline(id: "exam", kind: .exam, subjectId: "m", title: "Final", due: day(2), minutes: 200),
        ])
        let r = StudyPlanner.plan(input, calendar: cal)
        check(r, input)
        #expect(r.items.reduce(0) { $0 + $1.minutes } == 90)
        #expect(r.shortfalls == [PlanShortfall(deadlineId: "exam", title: "Final", missingMinutes: 110)])
    }

    @Test func noAvailabilityMeansNoPlanButHonestShortfalls() {
        let input = PlanInput(today: today, days: 7, availability: Availability(), deadlines: [
            PlanDeadline(id: "a", kind: .assignment, subjectId: nil, title: "Essay", due: day(3), minutes: 60),
        ], reviews: [0: ["x": 30]])
        let r = StudyPlanner.plan(input, calendar: cal)
        #expect(r.items.isEmpty)
        #expect(r.shortfalls.map(\.missingMinutes) == [60])
    }

    @Test func examTodayHasNoStudyDaysLeft() {
        let input = PlanInput(today: today, days: 7, availability: availability, deadlines: [
            PlanDeadline(id: "e", kind: .exam, subjectId: nil, title: "Quiz", due: day(0, hour: 14), minutes: 60),
        ])
        let r = StudyPlanner.plan(input, calendar: cal)
        #expect(r.items.allSatisfy { $0.refId != "e" })
        #expect(r.shortfalls.map(\.deadlineId) == ["e"])
    }

    @Test func earlierDeadlinesGetTimeFirstAndLeftoverTimeReadsLessons() {
        let input = PlanInput(today: today, days: 4, availability: Availability(minutes: [7: 60, 1: 60, 2: 60, 3: 60]), deadlines: [
            PlanDeadline(id: "late", kind: .assignment, subjectId: nil, title: "Late", due: day(3), minutes: 60),
            PlanDeadline(id: "early", kind: .assignment, subjectId: nil, title: "Early", due: day(0, hour: 22), minutes: 60),
        ], unread: [(subjectId: "s", lessonId: "l1", title: "Lesson 1")])
        let r = StudyPlanner.plan(input, calendar: cal)
        check(r, input)
        #expect(r.items.first { $0.refId == "early" }?.day == 0)
        #expect(r.items.first { $0.refId == "late" }?.day == 1)
        #expect(r.items.first { $0.kind == .readLesson }?.day == 2)
    }
}
