import NeurovaDomain
import NeurovaLearning
import NeurovaStore
import SwiftUI

/// The "Study" part of a subject: review due cards, make cards or quizzes, quizzes, progress and weak topics.
struct StudySection: View {
    let subjectId: String
    let subjectName: String

    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var due = 0
    @State private var cardCount = 0
    @State private var quizzes: [Quiz] = []
    @State private var generations: [GenerationStatus] = []
    @State private var stats = ProgressStats()
    @State private var preps: [ExamPrep] = []

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.l) {
            HStack {
                Text(s("study.title")).nFont(.title).foregroundStyle(Palette.textPrimary)
                Spacer()
                Button { model.studyRoute = .generate(subjectId: subjectId, lessonIds: [], kind: .quiz) } label: {
                    Label(s("generate.quiz"), systemImage: "checklist")
                }
                .buttonStyle(ClaySecondaryButtonStyle())
                Button { model.studyRoute = .generate(subjectId: subjectId, lessonIds: [], kind: .cards) } label: {
                    Label(s("generate.cards"), systemImage: "rectangle.stack.badge.plus")
                }
                .buttonStyle(ClaySecondaryButtonStyle())
            }
            reviewCard
            examPrepCard
            ForEach(generations.filter(showGeneration)) { generationRow($0) }
            if !quizzes.isEmpty { quizList }
            if stats.cards > 0 || stats.quizAnswers30d > 0 || stats.lessonsRead > 0 {
                VStack(alignment: .leading, spacing: Metrics.l) {
                    ProgressCard(stats: stats)
                    Divider()
                    WeakTopicsView(topics: stats.weakTopics)
                }
                .clayCard()
            }
        }
        .task(id: subjectId) { await observeCards() }
        .task(id: subjectId) { await observeQuizzes() }
        .task(id: subjectId) { await observeGenerations() }
        .task(id: subjectId) {
            guard let repo = model.examPreps else { return }
            do { for try await list in repo.observePreps(subjectId: subjectId) { preps = list } } catch {}
        }
        .onChange(of: model.studyRoute) { _, new in if new == nil { refresh() } }
    }

    private var reviewCard: some View {
        HStack(spacing: Metrics.l) {
            IconBadge(systemName: "rectangle.stack.fill", fill: Palette.violet, lip: Palette.violetLip, size: 50)
            VStack(alignment: .leading, spacing: 2) {
                Text(due > 0 ? s("study.due", s.number(due)) : s("study.noneDue")).nFont(.headline).foregroundStyle(Palette.textPrimary)
                Text(cardCount == 0 ? s("study.noCards") : s("study.cardCount", s.number(cardCount)))
                    .nFont(.callout).foregroundStyle(Palette.textSecondary)
            }
            Spacer()
            if cardCount > 0 {
                Button(s("study.allCards")) { model.studyRoute = .cards(subjectId: subjectId) }.buttonStyle(.borderless)
            }
            Button { model.studyRoute = .review(subjectIds: [subjectId], title: subjectName) } label: {
                Label(s("study.review"), systemImage: "play.fill")
            }
            .buttonStyle(ClayButtonStyle(fill: Palette.violet, lip: Palette.violetLip))
            .disabled(due == 0)
        }
        .clayCard(tint: Palette.violet)
    }

    private var examPrepCard: some View {
        VStack(alignment: .leading, spacing: Metrics.s) {
            HStack(spacing: Metrics.l) {
                IconBadge(systemName: "graduationcap.fill", fill: Palette.coral, lip: Palette.coralLip, size: 50)
                VStack(alignment: .leading, spacing: 2) {
                    Text(s("prep.card.title")).nFont(.headline).foregroundStyle(Palette.textPrimary)
                    Text(s("prep.card.body")).nFont(.callout).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button { model.studyRoute = .newExamPrep(subjectId: subjectId, examId: nil) } label: {
                    Label(s("prep.new"), systemImage: "plus")
                }
                .buttonStyle(ClayButtonStyle(fill: Palette.coral, lip: Palette.coralLip))
            }
            ForEach(preps) { p in
                Button { model.route = .examPrep(p.id) } label: {
                    HStack {
                        Image(systemName: "doc.text.fill").foregroundStyle(Palette.coral)
                        Text(p.title).nFont(.body).foregroundStyle(Palette.textPrimary)
                        if let e = p.exam { Text("· " + s.date(e.dueAt, time: .omitted)).nFont(.caption).foregroundStyle(Palette.textSecondary) }
                        Spacer()
                        if p.latest?.status == .generating { ProgressView().controlSize(.small) }
                        Image(systemName: "chevron.forward").foregroundStyle(Palette.textSecondary)
                    }
                    .padding(Metrics.s)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .clayCard(tint: Palette.coral)
    }

    private func showGeneration(_ g: GenerationStatus) -> Bool {
        // Running ones, failures, and ones finished in the last hour (so the result is visible).
        g.finishedAt == nil || (g.finishedAt.map { Date().timeIntervalSince($0) < 3600 } ?? false)
    }

    private func generationRow(_ g: GenerationStatus) -> some View {
        let failed = g.taskStatus == .blocked
        let running = g.finishedAt == nil && !failed
        return HStack(spacing: Metrics.m) {
            if running { ProgressView().controlSize(.small) } else {
                Image(systemName: failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").foregroundStyle(failed ? Palette.coral : Palette.teal)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title(g, running: running, failed: failed)).nFont(.body).foregroundStyle(Palette.textPrimary)
                if !running, !failed, g.report.rejected > 0 {
                    Text(s("generate.skipped", s.number(g.report.rejected))).nFont(.caption).foregroundStyle(Palette.textSecondary)
                        .help(s("generate.skipped.help", s.number(g.report.rejectedSource), s.number(g.report.rejectedUngrounded),
                                s.number(g.report.rejectedDuplicate), s.number(g.report.rejectedInvalid)))
                }
                if running, !model.isOnShift {
                    Text(s("generate.offShift")).nFont(.caption).foregroundStyle(Palette.textSecondary)
                }
                if failed, let e = g.lastError { Text(e).nFont(.caption).foregroundStyle(Palette.coral).lineLimit(2) }
            }
            Spacer()
            if failed { Button(s("import.retry")) { model.retryGeneration(g.taskId) }.buttonStyle(ClaySecondaryButtonStyle()) }
            if running, !model.isOnShift { ShiftButton(compact: true) }
        }
        .padding(Metrics.m)
        .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Palette.surface))
    }

    private func title(_ g: GenerationStatus, running: Bool, failed: Bool) -> String {
        if failed { return g.kind == "cards" ? s("generate.cards.failed") : s("generate.quiz.failed") }
        if running { return g.kind == "cards" ? s("generate.cards.running") : s("generate.quiz.running") }
        return g.kind == "cards" ? s("generate.cards.done", s.number(g.report.made)) : s("generate.quiz.done", s.number(g.report.made))
    }

    private var quizList: some View {
        VStack(alignment: .leading, spacing: Metrics.s) {
            Text(s("quiz.list")).nFont(.headline).foregroundStyle(Palette.textPrimary)
            ForEach(quizzes) { q in
                HStack(spacing: Metrics.m) {
                    Image(systemName: "checklist").foregroundStyle(Palette.sky)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(q.title).nFont(.body).foregroundStyle(Palette.textPrimary).lineLimit(1)
                        Text(quizLine(q)).nFont(.caption).foregroundStyle(Palette.textSecondary)
                    }
                    Spacer()
                    if q.status == .ready {
                        Button(q.attempts == 0 ? s("quiz.take") : s("quiz.retake")) { model.studyRoute = .quiz(q.id) }
                            .buttonStyle(ClaySecondaryButtonStyle())
                    }
                    Menu {
                        Button(s("quiz.delete"), role: .destructive) {
                            do { try model.learning?.deleteQuiz(q.id) } catch { model.alertMessage = s("error.saveFailed") }
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize().accessibilityLabel(s("common.more"))
                }
                .padding(Metrics.m)
                .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Palette.surface))
            }
        }
    }

    private func quizLine(_ q: Quiz) -> String {
        switch q.status {
        case .generating: return s("quiz.generating")
        case .failed: return s("generate.quiz.failed")
        case .ready:
            var parts = [s("quiz.questions", s.number(q.questionCount))]
            if let best = q.bestScore { parts.append(s("quiz.best", s.number(Int((best * 100).rounded())))) }
            return parts.joined(separator: " · ")
        }
    }

    // MARK: Data

    private func refresh() {
        guard let learning = model.learning else { return }
        stats = (try? learning.progress(subjectIds: [subjectId], now: .now, calendar: s.calendar)) ?? ProgressStats()
        due = (try? learning.dueCount(subjectIds: [subjectId], newLimit: AppModel.newCardsPerSession)) ?? 0
    }

    private func observeCards() async {
        guard let learning = model.learning else { return }
        refresh()
        do { for try await list in learning.observeCards(subjectId: subjectId) { cardCount = list.count; refresh() } } catch {}
    }

    private func observeQuizzes() async {
        guard let learning = model.learning else { return }
        do { for try await list in learning.observeQuizzes(subjectId: subjectId) { quizzes = list; refresh() } } catch {}
    }

    private func observeGenerations() async {
        guard let learning = model.learning else { return }
        do { for try await list in learning.observeGenerations(subjectId: subjectId) { generations = list } } catch {}
    }
}
