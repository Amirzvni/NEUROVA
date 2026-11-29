import ClaudeEngine
import Cortana
import Foundation
import NeurovaDomain
import NeurovaLearning
import NeurovaStore

enum GenerateKind: String, Hashable { case cards, quiz }

/// Study sheets, opened from anywhere.
enum StudyRoute: Identifiable, Hashable {
    /// Review due cards of these subjects (nil = everything).
    case review(subjectIds: [String]?, title: String)
    case quiz(String)
    case cards(subjectId: String)
    case generate(subjectId: String, lessonIds: [String], kind: GenerateKind)
    case newExamPrep(subjectId: String, examId: String?)

    var id: String {
        switch self {
        case .review(let ids, _): "review-\(ids?.joined(separator: ",") ?? "all")"
        case .quiz(let id): "quiz-\(id)"
        case .cards(let id): "cards-\(id)"
        case .generate(let id, _, let kind): "gen-\(id)-\(kind.rawValue)"
        case .newExamPrep(let id, _): "prep-\(id)"
        }
    }
}

extension AppModel {
    var learning: LearningRepository? { database.map(LearningRepository.init) }
    var lessonContent: LessonContentRepository? { database.map(LessonContentRepository.init) }

    /// The scheduler used for every review (FSRS-6 defaults, desired retention 90%).
    var fsrs: FSRS { FSRS() }
    static let newCardsPerSession = 20

    /// Subject ids of a campus (for campus-wide progress and review).
    func subjectIds(ofCampus campusId: String) -> [String] {
        library.campus(campusId)?.terms.flatMap(\.subjects).map(\.id) ?? []
    }

    var allSubjectIds: [String] { library.campuses.flatMap(\.terms).flatMap(\.subjects).map(\.id) }

    // MARK: Generation

    /// Returns an error message, or nil when queued.
    func generate(_ kind: GenerateKind, subjectId: String, lessonIds: [String], questionCount: Int, title: String) -> String? {
        guard let learning else { return strings("error.saveFailed") }
        do {
            switch kind {
            case .cards: try learning.requestCards(subjectId: subjectId, lessonIds: lessonIds)
            case .quiz: try learning.requestQuiz(subjectId: subjectId, lessonIds: lessonIds, title: title, questionCount: questionCount)
            }
            return nil
        } catch LearningError.noLessons {
            return strings("study.pickLessons")
        } catch {
            return strings("error.saveFailed")
        }
    }

    func retryGeneration(_ taskId: String) {
        guard let pipeline else { return }
        Task {
            do { try await pipeline.retryStudy(taskId: taskId) } catch { alertMessage = strings("error.saveFailed") }
        }
    }

    // MARK: Reviews

    /// Records a rating. Returns the updated card, or nil (with an alert) if it couldn't be saved.
    func rate(_ card: StudyCard, _ rating: Rating, durationMs: Int?) -> StudyCard? {
        do { return try learning?.rate(cardId: card.id, rating: rating, at: .now, durationMs: durationMs, fsrs: fsrs) }
        catch { alertMessage = strings("error.saveFailed"); return nil }
    }

    /// "10 min", "3 h", "4 d", "2 mo" for the rating buttons.
    func intervalText(from now: Date, to due: Date) -> String {
        let seconds = max(0, due.timeIntervalSince(now))
        switch seconds {
        case ..<3600: return strings("interval.min", strings.number(max(1, Int((seconds / 60).rounded()))))
        case ..<86_400: return strings("interval.hour", strings.number(Int((seconds / 3600).rounded())))
        case ..<(30 * 86_400): return strings("interval.day", strings.number(Int((seconds / 86_400).rounded())))
        case ..<(365 * 86_400): return strings("interval.month", strings.number(Int((seconds / (30 * 86_400)).rounded())))
        default: return strings("interval.year", strings.number(max(1, Int((seconds / (365 * 86_400)).rounded()))))
        }
    }

    // MARK: Quiz

    var grader: ShortAnswerGrader? {
        guard let claudeAI, let paths else { return nil }
        return ShortAnswerGrader(ai: claudeAI, jobsRoot: paths.jobs, modelProvider: { [weak self] in await self?.modelForPipeline() })
    }

    /// The source line's text, for grading context and "see in notes".
    func sourceText(_ source: StudySource) -> String? {
        guard let database else { return nil }
        return (try? LessonContentRepository(database).current(source.lessonId))?.lecture.blocks.first { $0.id == source.blockId }?.text
    }

    func openSource(_ source: StudySource) {
        studyRoute = nil
        pendingAnchor = "b-\(source.blockId)"
        openLesson(source.lessonId)
    }

    // MARK: Exam preparation

    var examPreps: ExamPrepRepository? { database.map(ExamPrepRepository.init) }

    /// Returns an error message, or nil when created (and opened).
    func createExamPrep(subjectId: String, examId: String?, title: String, lessonIds: [String]) -> String? {
        guard let examPreps else { return strings("error.saveFailed") }
        do {
            let id = try examPreps.create(subjectId: subjectId, examId: examId, title: title, lessonIds: lessonIds)
            studyRoute = nil
            route = .examPrep(id)
            return nil
        } catch LearningError.noLessons {
            return strings("study.pickLessons")
        } catch {
            return strings("error.saveFailed")
        }
    }

    func regenerateRevision(_ prepId: String) {
        do { try examPreps?.regenerate(prepId: prepId) } catch { alertMessage = strings("error.saveFailed") }
    }

    func retryRevision(_ docId: String) {
        do { try examPreps?.retry(docId: docId) } catch { alertMessage = strings("error.saveFailed") }
    }

    /// A practice exam over the prep's lessons, weighted to the topics the student's results flag.
    func requestPracticeExam(_ prep: ExamPrep, focus: [String], number: Int) {
        do {
            try learning?.requestQuiz(subjectId: prep.subjectId, lessonIds: prep.lessonIds,
                                      title: strings("exam.practiceTitle", strings.number(number), prep.title),
                                      questionCount: 20, kind: .practiceExam, examPrepId: prep.id, focus: Array(focus.prefix(5)))
        } catch { alertMessage = strings("error.saveFailed") }
    }

    func deleteExamPrep(_ id: String) {
        do { try examPreps?.delete(id); route = .dashboard } catch { alertMessage = strings("error.saveFailed") }
    }

    func recordLessonRead(_ lessonId: String) {
        do { try learning?.recordLessonRead(lessonId: lessonId) } catch { /* progress only; never interrupt reading */ }
    }
}
