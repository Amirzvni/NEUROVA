import NeurovaDomain
import NeurovaLearning
import NeurovaStore
import SwiftUI

/// Takes a quiz: one question at a time, instant feedback with a short explanation and a link to the notes.
/// Closed questions are graded locally; short answers by CORTANA, or by the student when CORTANA isn't available.
struct QuizSessionView: View {
    let quizId: String

    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.dismiss) private var dismiss
    @State private var quiz: Quiz?
    @State private var questions: [QuizQuestion] = []
    @State private var attemptId: String?
    @State private var index = 0
    @State private var answers: [String: QuizAnswer] = [:]
    @State private var draft = ""
    @State private var grading = false
    @State private var selfGrade: String?          // question waiting for the student's own verdict
    @State private var error: String?
    @State private var finished = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Group {
                if finished { summary }
                else if index < questions.count { questionView(questions[index]) }
                else { ProgressView() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 660, idealWidth: 780, minHeight: 600, idealHeight: 680)
        .background(Palette.background)
        .task { start() }
    }

    private func start() {
        guard let learning = model.learning else { return }
        do {
            quiz = try learning.quiz(quizId)
            questions = try learning.questions(quizId: quizId)
            attemptId = try learning.startAttempt(quizId: quizId)
        } catch { self.error = s("error.loadFailed") }
    }

    private var header: some View {
        HStack(spacing: Metrics.m) {
            IconBadge(systemName: "checklist", fill: Palette.sky, lip: Palette.skyLip, size: 34)
            VStack(alignment: .leading, spacing: 0) {
                Text(quiz?.title ?? s("quiz.title")).nFont(.headline).foregroundStyle(Palette.textPrimary).lineLimit(1)
                Text(quiz?.kind == .practiceExam ? s("exam.practiceLabel") : s("quiz.practiceNote")).nFont(.caption)
                    .foregroundStyle(quiz?.kind == .practiceExam ? Palette.coral : Palette.textSecondary)
            }
            Spacer()
            if !finished, !questions.isEmpty {
                Text(s("quiz.progress", s.number(min(index + 1, questions.count)), s.number(questions.count)))
                    .nFont(.callout).foregroundStyle(Palette.textSecondary)
            }
            Button(finished ? s("common.done") : s("quiz.stop")) { close() }.keyboardShortcut(.cancelAction)
        }
        .padding(Metrics.l)
    }

    private func close() {
        // An unfinished attempt is kept as is (its answers happened) but doesn't count as a finished quiz.
        if finished, let attemptId { try? model.learning?.finishAttempt(attemptId) }
        dismiss()
    }

    // MARK: Question

    private func questionView(_ q: QuizQuestion) -> some View {
        let answer = answers[q.id]
        return ScrollView {
            VStack(alignment: .leading, spacing: Metrics.l) {
                if let topic = q.topic { Text(topic).nFont(.caption).foregroundStyle(Palette.textSecondary) }
                RichText(text: q.prompt, size: 20, weight: .semibold).frame(maxWidth: .infinity, alignment: .leading)
                switch q.kind {
                case .multipleChoice:
                    ForEach(Array(q.options.enumerated()), id: \.offset) { i, option in
                        optionButton(text: option, chosen: answer?.response == "\(i)", correct: answer != nil && q.answerIndex == i,
                                     disabled: answer != nil) { submit(q, response: "\(i)") }
                    }
                case .trueFalse:
                    HStack(spacing: Metrics.m) {
                        ForEach([("true", s("quiz.true")), ("false", s("quiz.false"))], id: \.0) { value, label in
                            optionButton(text: label, chosen: answer?.response == value,
                                         correct: answer != nil && (q.answerBool == true) == (value == "true"), disabled: answer != nil) {
                                submit(q, response: value)
                            }
                        }
                    }
                case .shortAnswer:
                    shortAnswer(q, answer)
                }
                if let answer { feedback(q, answer) }
                if let error { Text(error).nFont(.callout).foregroundStyle(Palette.coral) }
            }
            .padding(Metrics.xl)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .id(q.id)
    }

    private func optionButton(text: String, chosen: Bool, correct: Bool, disabled: Bool, action: @escaping () -> Void) -> some View {
        let color: Color = correct ? Palette.teal : (chosen ? Palette.coral : Palette.stroke)
        return Button(action: action) {
            HStack {
                RichText(text: text, size: 16).frame(maxWidth: .infinity, alignment: .leading)
                if disabled && (correct || chosen) {
                    Image(systemName: correct ? "checkmark.circle.fill" : "xmark.circle.fill").foregroundStyle(color)
                }
            }
            .padding(Metrics.m)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.surface))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(color, lineWidth: disabled && (correct || chosen) ? 2.5 : 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableCardStyle())
        .disabled(disabled)
        .accessibilityValue(disabled ? (correct ? s("quiz.correct") : chosen ? s("quiz.wrong") : "") : "")
    }

    @ViewBuilder private func shortAnswer(_ q: QuizQuestion, _ answer: QuizAnswer?) -> some View {
        if let answer {
            Text(answer.response).nFont(.body).padding(Metrics.m).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12).fill(Palette.surface))
        } else if selfGrade == q.id {
            VStack(alignment: .leading, spacing: Metrics.s) {
                Text(s("quiz.selfGrade")).nFont(.callout).foregroundStyle(Palette.textSecondary)
                Text(s("quiz.expected")).nFont(.caption).foregroundStyle(Palette.textSecondary)
                RichText(text: q.answerText ?? "", size: 16, weight: .semibold)
                HStack {
                    Button(s("quiz.self.right")) { record(q, response: draft, score: 1, feedback: nil, by: .self) }.buttonStyle(ClayButtonStyle(fill: Palette.teal, lip: Palette.tealLip))
                    Button(s("quiz.self.partly")) { record(q, response: draft, score: 0.5, feedback: nil, by: .self) }.buttonStyle(ClaySecondaryButtonStyle())
                    Button(s("quiz.self.wrong")) { record(q, response: draft, score: 0, feedback: nil, by: .self) }.buttonStyle(ClayButtonStyle(fill: Palette.coral, lip: Palette.coralLip))
                }
            }
        } else {
            HStack(alignment: .bottom) {
                TextField(s("quiz.answerPlaceholder"), text: $draft, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(1...4)
                Button(s("quiz.check")) { checkShort(q) }
                    .buttonStyle(ClayButtonStyle())
                    .disabled(grading || draft.trimmingCharacters(in: .whitespaces).isEmpty)
                if grading { ProgressView().controlSize(.small) }
            }
        }
    }

    private func feedback(_ q: QuizQuestion, _ a: QuizAnswer) -> some View {
        let (label, color): (String, Color) = a.score >= 1 ? (s("quiz.correct"), Palette.teal) : a.score > 0 ? (s("quiz.partly"), Palette.sun) : (s("quiz.wrong"), Palette.coral)
        return VStack(alignment: .leading, spacing: Metrics.s) {
            Label(label, systemImage: a.score >= 1 ? "checkmark.seal.fill" : a.score > 0 ? "circle.lefthalf.filled" : "xmark.seal.fill")
                .nFont(.headline).foregroundStyle(color)
            if let fb = a.feedback, !fb.isEmpty { RichText(text: fb, size: 15) }
            if a.score < 1, q.kind == .shortAnswer || q.kind == .trueFalse {
                HStack(spacing: 4) {
                    Text(s("quiz.expected")).nFont(.caption).foregroundStyle(Palette.textSecondary)
                    RichText(text: q.kind == .trueFalse ? (q.answerBool == true ? s("quiz.true") : s("quiz.false")) : (q.answerText ?? ""), size: 15, weight: .semibold)
                }
            }
            if !q.explanation.isEmpty { RichText(text: q.explanation, size: 15) }
            HStack {
                Button { model.openSource(q.source) } label: { Label(s("review.source"), systemImage: "doc.text.magnifyingglass") }
                    .buttonStyle(.borderless)
                Spacer()
                Button(index + 1 < questions.count ? s("quiz.next") : s("quiz.finish")) { next() }
                    .buttonStyle(ClayButtonStyle()).keyboardShortcut(.defaultAction)
            }
        }
        .padding(Metrics.l)
        .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(color.opacity(0.1)))
    }

    // MARK: Answering

    private func submit(_ q: QuizQuestion, response: String) {
        guard answers[q.id] == nil, let score = QuizGrading.grade(q, response: response) else { return }
        record(q, response: response, score: score, feedback: nil, by: .auto)
    }

    private func checkShort(_ q: QuizQuestion) {
        let response = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let score = QuizGrading.grade(q, response: response) { record(q, response: response, score: score, feedback: nil, by: .auto); return }
        guard let grader = model.grader else { selfGrade = q.id; return }
        grading = true
        let source = model.sourceText(q.source)
        Task {
            do {
                let r = try await grader.grade(q, response: response, sourceText: source)
                record(q, response: response, score: r.score, feedback: r.feedback, by: .cortana)
            } catch {
                selfGrade = q.id                                   // CORTANA unavailable: the student judges
            }
            grading = false
        }
    }

    private func record(_ q: QuizQuestion, response: String, score: Double, feedback: String?, by: AnswerEvaluator) {
        guard let attemptId, let learning = model.learning else { return }
        do {
            answers[q.id] = try learning.answer(attemptId: attemptId, questionId: q.id, response: response, score: score,
                                                feedback: feedback, evaluatedBy: by)
            selfGrade = nil
            error = nil
        } catch {
            self.error = s("error.saveFailed")
        }
    }

    private func next() {
        draft = ""
        if index + 1 < questions.count { index += 1 } else {
            if let attemptId { try? model.learning?.finishAttempt(attemptId) }
            finished = true
        }
    }

    // MARK: Summary

    private var summary: some View {
        let total = Double(max(1, questions.count))
        let score = answers.values.reduce(0) { $0 + $1.score } / total
        let missedTopics = Set(questions.filter { (answers[$0.id]?.score ?? 0) < 1 }.compactMap(\.topic)).sorted()
        return VStack(spacing: Metrics.l) {
            MascotView(mood: score >= 0.7 ? .happy : .thinking).frame(width: 120, height: 120)
            Text(s("quiz.score", s.number(Int((score * 100).rounded())))).nFont(.display).foregroundStyle(Palette.textPrimary)
            Text(score >= 0.7 ? s("quiz.great") : s("quiz.keepGoing")).nFont(.body).foregroundStyle(Palette.textSecondary)
            if !missedTopics.isEmpty {
                Text(s("quiz.review", s.list(missedTopics))).nFont(.callout).foregroundStyle(Palette.textSecondary)
                    .multilineTextAlignment(.center).frame(maxWidth: 460)
            }
            skillBreakdown
            Button(s("common.done")) { dismiss() }.buttonStyle(ClayButtonStyle()).keyboardShortcut(.defaultAction)
        }
        .padding(Metrics.xl)
    }

    /// How the student did per kind of thinking (D67), and the weakest one named as the gap to work on.
    @ViewBuilder private var skillBreakdown: some View {
        let rows: [(skill: QuestionSkill, score: Double, total: Int)] = QuestionSkill.allCases.compactMap { skill in
            let qs = questions.filter { $0.skill == skill }
            guard !qs.isEmpty else { return nil }
            return (skill, qs.reduce(0) { $0 + (answers[$1.id]?.score ?? 0) }, qs.count)
        }
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: Metrics.s) {
                Text(s("quiz.skills")).nFont(.headline).foregroundStyle(Palette.textPrimary)
                ForEach(rows, id: \.skill) { row in
                    let ratio = row.score / Double(row.total)
                    HStack(spacing: Metrics.m) {
                        Text(s("quiz.skill.\(row.skill.rawValue)")).nFont(.callout).frame(width: 110, alignment: .leading)
                        ProgressView(value: ratio).tint(ratio >= 0.7 ? Palette.teal : ratio >= 0.4 ? Palette.sun : Palette.coral)
                        Text(s("quiz.skillScore", s.number(Int(row.score.rounded())), s.number(row.total)))
                            .nFont(.caption).foregroundStyle(Palette.textSecondary).frame(width: 50, alignment: .trailing)
                    }
                }
                if let weakest = rows.min(by: { $0.score / Double($0.total) < $1.score / Double($1.total) }),
                   weakest.score / Double(weakest.total) < 0.7 {
                    Label(s("quiz.gap.\(weakest.skill.rawValue)"), systemImage: "scope").nFont(.callout).foregroundStyle(Palette.coral)
                        .padding(.top, 4)
                }
            }
            .padding(Metrics.l).frame(maxWidth: 460)
            .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Palette.surface))
        }
    }
}
