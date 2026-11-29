import Foundation
import NeurovaDomain
import NeurovaStore

/// Top-level navigation destinations (sidebar).
enum Route: Hashable {
    case dashboard, inbox, cortana, search, planner, review(String), campus(String), examPrep(String), trash, settings
}

enum CortanaTab: String, CaseIterable, Hashable {
    case overview, chat, tasks, memory, shifts
}

/// Which editor sheet is open, and whether it creates or edits.
enum EditorRoute: Identifiable {
    case campus(Campus, isNew: Bool)
    case term(Term, isNew: Bool)
    case subject(Subject, isNew: Bool)
    case lesson(Lesson, isNew: Bool, existingNumbers: [Int])
    case calendarItem(CalendarItem, isNew: Bool)

    var id: String {
        switch self {
        case .campus(let c, _): "campus-\(c.id)"
        case .term(let t, _): "term-\(t.id)"
        case .subject(let s, _): "subject-\(s.id)"
        case .lesson(let l, _, _): "lesson-\(l.id)"
        case .calendarItem(let i, _): "item-\(i.id)"
        }
    }
}

/// A trash request waiting for the user's confirmation.
struct PendingTrash: Identifiable {
    let id = UUID()
    let kind: LibraryKind
    let itemId: String
    let name: String
    let contents: HierarchyCounts
}

extension AppModel {
    var libraryRepository: LibraryRepository? { database.map(LibraryRepository.init) }

    // MARK: Presenting editors

    func presentNewCampus() {
        editor = .campus(Campus(name: ""), isNew: true)
    }

    func presentNewTerm(campusId: String) {
        editor = .term(Term(campusId: campusId, name: ""), isNew: true)
    }

    func presentNewSubject(termId: String) {
        editor = .subject(Subject(termId: termId, name: ""), isNew: true)
    }

    func presentNewLesson(in detail: SubjectDetail) {
        let n = detail.suggestedNextNumber
        let lesson = Lesson(subjectId: detail.subject.id, number: n, title: strings("lesson.defaultTitle", strings.number(n)),
                            lectureDate: Calendar.current.startOfDay(for: .now))
        editor = .lesson(lesson, isNew: true, existingNumbers: detail.lessons.map(\.number))
    }

    func presentEdit(_ lesson: Lesson, in detail: SubjectDetail) {
        let others = detail.lessons.filter { $0.id != lesson.id }.map(\.number)
        editor = .lesson(lesson, isNew: false, existingNumbers: others)
    }

    func presentNewExam(subjectId: String) {
        let due = Calendar.current.date(byAdding: .day, value: 7, to: Calendar.current.startOfDay(for: .now))!
            .addingTimeInterval(9 * 3600)
        editor = .calendarItem(CalendarItem(subjectId: subjectId, kind: .exam, title: strings("exam.defaultTitle"), dueAt: due), isNew: true)
    }

    // MARK: Saving (returns a user-facing error message, or nil on success)

    func save(_ campus: Campus, isNew: Bool) -> String? {
        attempt {
            let saved = try $0.save(campus)
            if isNew { route = .campus(saved.id) }
        }
    }

    func save(_ term: Term) -> String? { attempt { try $0.save(term) } }
    func save(_ subject: Subject) -> String? { attempt { try $0.save(subject) } }
    func save(_ lesson: Lesson) -> String? { attempt { try $0.save(lesson) } }
    func save(_ item: CalendarItem) -> String? { attempt { try $0.save(item) } }

    func deleteCalendarItem(_ item: CalendarItem) -> String? {
        attempt { try $0.deleteCalendarItem(id: item.id) }
    }

    func moveCampuses(from source: IndexSet, to destination: Int) {
        var ids = library.campuses.map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        report(attempt { try $0.move(.campus, orderedIds: ids) })
    }

    func moveTerm(_ termId: String, in campus: CampusNode, by offset: Int) {
        var ids = campus.terms.map(\.id)
        guard let i = ids.firstIndex(of: termId), ids.indices.contains(i + offset) else { return }
        ids.swapAt(i, i + offset)
        report(attempt { try $0.move(.term, orderedIds: ids) })
    }

    func moveSubject(_ subjectId: String, in term: TermNode, by offset: Int) {
        var ids = term.subjects.map(\.id)
        guard let i = ids.firstIndex(of: subjectId), ids.indices.contains(i + offset) else { return }
        ids.swapAt(i, i + offset)
        report(attempt { try $0.move(.subject, orderedIds: ids) })
    }

    /// Moves a lesson up/down in the library and renumbers 1...n to match.
    func moveLesson(_ lessonId: String, in detail: SubjectDetail, by offset: Int) {
        var ids = detail.lessons.map(\.id)
        guard let i = ids.firstIndex(of: lessonId), ids.indices.contains(i + offset) else { return }
        ids.swapAt(i, i + offset)
        report(attempt { try $0.reorderLessons(subjectId: detail.subject.id, orderedIds: ids) })
    }

    // MARK: Trash

    func requestTrash(_ kind: LibraryKind, id: String, name: String) {
        guard let repo = libraryRepository else { return }
        let contents = (try? repo.contents(of: kind, id: id)) ?? HierarchyCounts()
        pendingTrash = PendingTrash(kind: kind, itemId: id, name: name, contents: contents)
    }

    func confirmTrash(_ pending: PendingTrash) {
        report(attempt { try $0.trash(pending.kind, id: pending.itemId) })
        pendingTrash = nil
    }

    func restore(_ item: TrashedItem) {
        report(attempt { try $0.restore(item.kind, id: item.id) })
    }

    func deleteForever(_ item: TrashedItem) {
        report(attempt { try $0.deletePermanently(item.kind, id: item.id) })
    }

    func emptyTrash() {
        report(attempt { try $0.emptyTrash() })
    }

    /// Plain-language description of what a trash action will hide.
    func trashMessage(_ p: PendingTrash) -> String {
        let c = p.contents
        var parts: [String] = []
        if c.terms > 0 { parts.append(strings("count.terms", strings.number(c.terms))) }
        if c.subjects > 0 { parts.append(strings("count.subjects", strings.number(c.subjects))) }
        if c.lessons > 0 { parts.append(strings("count.lessons", strings.number(c.lessons))) }
        let inside = parts.isEmpty ? "" : strings("trash.includes", parts.joined(separator: strings("list.separator"))) + " "
        return inside + strings("trash.recoverable")
    }

    // MARK: Helpers

    private func attempt(_ body: (LibraryRepository) throws -> Void) -> String? {
        guard let repo = libraryRepository else { return strings("startup.failed") }
        do {
            try body(repo)
            return nil
        } catch let e as ValidationError {
            return describe(e)
        } catch LibraryError.notInTrash {
            return strings("error.notInTrash")
        } catch LibraryError.notFound {
            return strings("error.notFound")
        } catch {
            return strings("error.saveFailed")
        }
    }

    private func report(_ message: String?) {
        if let message { alertMessage = message }
    }

    func describe(_ e: ValidationError) -> String {
        switch e {
        case .emptyName: strings("validation.emptyName")
        case .nameTooLong(let max): strings("validation.tooLong", strings.number(max))
        case .endBeforeStart: strings("validation.endBeforeStart")
        case .invalidLessonNumber: strings("validation.lessonNumber")
        }
    }
}
