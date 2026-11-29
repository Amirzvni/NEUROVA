import NeurovaDomain
import NeurovaLearning
import NeurovaReader
import NeurovaStore
import SwiftUI
import UniformTypeIdentifiers

/// Exam preparation: what to do next, topic priorities from real results (with reasons), the revision guide built
/// from the student's own lines, and practice exams (always labeled as practice).
struct ExamPrepView: View {
    let prepId: String

    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var prep: ExamPrep?
    @State private var priorities: [TopicPriority] = []
    @State private var exams: [Quiz] = []
    @State private var due = 0
    @State private var controller = ReaderController()
    @State private var confirmDelete = false
    @State private var exporting = false

    var body: some View {
        Group {
            if let prep { content(prep) } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .background(Palette.background)
        .task(id: prepId) { await observe() }
        .task(id: prepId) { await observeExams() }
        .onChange(of: model.studyRoute) { _, new in if new == nil { refresh() } }
        .confirmationDialog(s("prep.delete.confirm"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(s("prep.delete"), role: .destructive) { model.deleteExamPrep(prepId) }
            Button(s("common.cancel"), role: .cancel) {}
        } message: { Text(s("prep.delete.body")) }
    }

    // MARK: Layout

    private func content(_ prep: ExamPrep) -> some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.l) {
                    header(prep)
                    recommendations(prep)
                    priorityList
                    practiceExams(prep)
                }
                .padding(Metrics.l)
            }
            .frame(width: 380)
            Divider()
            document(prep)
        }
    }

    private func header(_ prep: ExamPrep) -> some View {
        VStack(alignment: .leading, spacing: Metrics.s) {
            HStack {
                IconBadge(systemName: "graduationcap.fill", fill: Palette.coral, lip: Palette.coralLip, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(prep.title).nFont(.title).foregroundStyle(Palette.textPrimary).lineLimit(2)
                    Text(s.isolate(prep.subjectName) + " · " + s("prep.lessons", s.number(prep.lessonIds.count)))
                        .nFont(.caption).foregroundStyle(Palette.textSecondary)
                }
                Spacer()
                Menu {
                    Button(s("prep.regenerate")) { model.regenerateRevision(prep.id) }
                    Divider()
                    Button(s("prep.delete"), role: .destructive) { confirmDelete = true }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize().accessibilityLabel(s("common.more"))
            }
            if let exam = prep.exam { ExamCountdownChip(item: exam) }
        }
    }

    private func recommendations(_ prep: ExamPrep) -> some View {
        let recs = ExamAdvice.recommendations(daysUntilExam: daysUntil(prep.exam), dueCards: due, priorities: priorities,
                                              practiceExamsTaken: exams.filter { $0.attempts > 0 }.count,
                                              bestPracticeScore: exams.compactMap(\.bestScore).max(), hasRevision: prep.ready != nil)
        return VStack(alignment: .leading, spacing: Metrics.s) {
            Text(s("prep.next")).nFont(.headline).foregroundStyle(Palette.textPrimary)
            if recs.isEmpty { Text(s("prep.next.none")).nFont(.callout).foregroundStyle(Palette.textSecondary) }
            ForEach(Array(recs.enumerated()), id: \.offset) { _, r in recommendationRow(r, prep) }
        }
        .clayCard(padding: Metrics.m)
    }

    @ViewBuilder private func recommendationRow(_ r: ExamRecommendation, _ prep: ExamPrep) -> some View {
        switch r {
        case .examSoon(let d):
            Label(d == 0 ? s("prep.rec.today") : s("prep.rec.soon", s.number(d)), systemImage: "flag.checkered").nFont(.callout).foregroundStyle(Palette.coral)
        case .reviewDue(let n):
            rec("rectangle.stack.fill", s("prep.rec.review", s.number(n)), s("study.review")) {
                model.studyRoute = .review(subjectIds: [prep.subjectId], title: prep.subjectName)
            }
        case .practiceWeak(let topics):
            rec("exclamationmark.circle.fill", s("prep.rec.weak", s.list(topics)), s("prep.practice")) { startPractice(prep) }
        case .makeCards(let n):
            rec("rectangle.stack.badge.plus", s("prep.rec.cards", s.number(n)), s("generate.cards")) {
                model.studyRoute = .generate(subjectId: prep.subjectId, lessonIds: prep.lessonIds, kind: .cards)
            }
        case .readRevision:
            Label(s("prep.rec.read"), systemImage: "book.fill").nFont(.callout).foregroundStyle(Palette.textPrimary)
        case .takePracticeExam:
            rec("checklist", s("prep.rec.exam"), s("prep.practice")) { startPractice(prep) }
        case .retakePracticeExam(let best):
            rec("arrow.clockwise", s("prep.rec.retake", s.number(Int((best * 100).rounded()))), s("prep.practice")) { startPractice(prep) }
        }
    }

    private func rec(_ icon: String, _ text: String, _ action: String, _ run: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Label(text, systemImage: icon).nFont(.callout).foregroundStyle(Palette.textPrimary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action, action: run).buttonStyle(.borderless)
        }
    }

    private var priorityList: some View {
        VStack(alignment: .leading, spacing: Metrics.s) {
            Text(s("prep.priorities")).nFont(.headline).foregroundStyle(Palette.textPrimary)
            Text(s("prep.priorities.help")).nFont(.caption).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            if priorities.isEmpty { Text(s("prep.priorities.waiting")).nFont(.callout).foregroundStyle(Palette.textSecondary) }
            ForEach(priorities) { p in
                Button { controller.scrollTo(p.topicId) } label: {
                    HStack(alignment: .top, spacing: Metrics.s) {
                        Circle().fill(color(level(p.reason))).frame(width: 9, height: 9).padding(.top, 6)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(s.isolate(p.title)).nFont(.body).foregroundStyle(Palette.textPrimary).multilineTextAlignment(.leading)
                            Text(reasonText(p.reason)).nFont(.caption).foregroundStyle(Palette.textSecondary).multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .clayCard(padding: Metrics.m)
    }

    private func practiceExams(_ prep: ExamPrep) -> some View {
        VStack(alignment: .leading, spacing: Metrics.s) {
            HStack {
                Text(s("prep.exams")).nFont(.headline).foregroundStyle(Palette.textPrimary)
                Spacer()
                Button(s("prep.newExam")) { startPractice(prep) }.buttonStyle(ClaySecondaryButtonStyle())
            }
            Label(s("prep.practiceDisclaimer"), systemImage: "info.circle").nFont(.caption).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(exams) { q in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(q.title).nFont(.body).foregroundStyle(Palette.textPrimary).lineLimit(2)
                        Text(examLine(q)).nFont(.caption).foregroundStyle(Palette.textSecondary)
                    }
                    Spacer()
                    if q.status == .ready {
                        Button(q.attempts == 0 ? s("quiz.take") : s("quiz.retake")) { model.studyRoute = .quiz(q.id) }.buttonStyle(ClaySecondaryButtonStyle())
                    } else if q.status == .generating {
                        ProgressView().controlSize(.small)
                    }
                }
            }
        }
        .clayCard(padding: Metrics.m)
    }

    private func examLine(_ q: Quiz) -> String {
        switch q.status {
        case .generating: model.isOnShift ? s("quiz.generating") : s("generate.offShift")
        case .failed: s("generate.quiz.failed")
        case .ready: [s("quiz.questions", s.number(q.questionCount)), q.bestScore.map { s("quiz.best", s.number(Int(($0 * 100).rounded()))) }]
            .compactMap { $0 }.joined(separator: " · ")
        }
    }

    @ViewBuilder private func document(_ prep: ExamPrep) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(s("prep.revision")).nFont(.headline)
                if let v = prep.ready, let doc = v.doc {
                    Text(s("prep.coverage", s.number(Int((doc.coverage * 100).rounded())))).nFont(.caption).foregroundStyle(Palette.textSecondary)
                }
                Spacer()
                if prep.latest?.status == .generating { ProgressView().controlSize(.small); Text(s("prep.generating")).nFont(.caption).foregroundStyle(Palette.textSecondary) }
                if let latest = prep.latest, latest.status == .failed {
                    Text(s("prep.failed")).nFont(.caption).foregroundStyle(Palette.coral)
                    Button(s("import.retry")) { model.retryRevision(latest.id) }.buttonStyle(.borderless)
                }
                Button { exportPDF(prep) } label: { Image(systemName: exporting ? "hourglass" : "square.and.arrow.up") }
                    .buttonStyle(.borderless).disabled(prep.ready == nil || exporting).accessibilityLabel(s("reader.exportPDF"))
            }
            .padding(.horizontal, Metrics.l).padding(.vertical, Metrics.s)
            Divider()
            if let doc = prep.ready?.doc {
                ReaderWebView(html: html(prep, doc, forPrint: false), controller: controller) { action in
                    if case .source(let block) = action, let e = doc.topics.flatMap(\.excerpts).first(where: { $0.source.blockId == block }) {
                        model.openSource(e.source)
                    }
                }
                .background(Palette.surface)
            } else {
                VStack(spacing: Metrics.m) {
                    MascotView(mood: prep.latest?.status == .failed ? .sleepy : .thinking).frame(width: 110, height: 110)
                    Text(prep.latest?.status == .failed ? s("prep.failed.body") : (model.isOnShift ? s("prep.writing") : s("generate.offShift")))
                        .nFont(.body).foregroundStyle(Palette.textSecondary).multilineTextAlignment(.center).frame(maxWidth: 380)
                    if !model.isOnShift && prep.latest?.status == .generating { ShiftButton(compact: true) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: Words

    private enum Level { case high, medium, low }

    private func level(_ r: PriorityReason) -> Level {
        switch r {
        case .weak: .high
        case .notPracticedYet, .noPractice, .littleData: .medium
        case .strong: .low
        }
    }

    private func color(_ l: Level) -> Color {
        switch l { case .high: Palette.coral; case .medium: Palette.sun; case .low: Palette.teal }
    }

    private func reasonText(_ r: PriorityReason) -> String {
        switch r {
        case .weak(let m, let a): s("prio.weak", s.number(m), s.number(a))
        case .notPracticedYet(let c): s("prio.notYet", s.number(c))
        case .noPractice: s("prio.none")
        case .littleData(let a, let m): s("prio.little", s.number(a), s.number(m))
        case .strong(let a, let m): s("prio.strong", s.number(a - m), s.number(a))
        }
    }

    private func html(_ prep: ExamPrep, _ doc: RevisionDoc, forPrint: Bool) -> String {
        var prefs = model.readerPreferences
        if forPrint { prefs.theme = .light }
        var prio: [String: (text: String, level: RevisionLabels.Level)] = [:]
        for p in priorities {
            let l: RevisionLabels.Level = switch level(p.reason) { case .high: .high; case .medium: .medium; case .low: .low }
            prio[p.topicId] = (reasonText(p.reason), l)
        }
        let labels = RevisionLabels(
            title: prep.title,
            subtitle: s("prep.docSubtitle", prep.subjectName, s.date(prep.ready?.createdAt ?? .now, time: .omitted)),
            cortana: "CORTANA", yourNote: s("reader.yourNote"), fromNotes: s("prep.fromNotes"),
            coverage: s("prep.coverageLine", s.number(doc.linesIncluded), s.number(doc.linesTotal)),
            priorities: prio, lessonChip: { [s] in s("chat.citeLesson", s.number($0)) }, sourceHelp: s("chat.citationHelp"))
        return RevisionHTML.render(doc, order: priorities.map(\.topicId), labels: labels, prefs: prefs,
                                   uiRightToLeft: s.language.isRightToLeft, forPrint: forPrint)
    }

    // MARK: Actions & data

    private func startPractice(_ prep: ExamPrep) {
        let focus = priorities.filter {
            switch $0.reason { case .weak, .noPractice, .notPracticedYet: true; default: false }
        }.map(\.title)
        model.requestPracticeExam(prep, focus: focus, number: exams.count + 1)
    }

    private func exportPDF(_ prep: ExamPrep) {
        guard let doc = prep.ready?.doc else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "\(prep.title).pdf"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let page = html(prep, doc, forPrint: true)
        exporting = true
        Task {
            let ok = await PDFExporter.export(html: page, to: url)
            exporting = false
            if ok { NSWorkspace.shared.activateFileViewerSelecting([url]) } else { model.alertMessage = s("reader.exportFailed") }
        }
    }

    private func daysUntil(_ exam: CalendarItem?) -> Int? {
        guard let exam else { return nil }
        return Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: .now), to: Calendar.current.startOfDay(for: exam.dueAt)).day
    }

    private func refresh() {
        guard let prep, let repo = model.examPreps else { return }
        due = (try? model.learning?.dueCount(subjectIds: [prep.subjectId], newLimit: AppModel.newCardsPerSession)) ?? 0
        guard let doc = prep.ready?.doc else { priorities = []; return }
        let blocks = Set(doc.topics.flatMap(\.excerpts).map(\.source.blockId))
        guard let data = try? repo.practiceData(subjectId: prep.subjectId, blockIds: blocks) else { return }
        priorities = ExamPriorities.rank(doc.topics, events: data.events, cardsPerBlock: data.cardsPerBlock, now: .now)
    }

    private func observe() async {
        guard let repo = model.examPreps else { return }
        do {
            for try await p in repo.observePrep(prepId) {
                guard let p else { model.route = .dashboard; return }
                prep = p
                refresh()
            }
        } catch {}
    }

    private func observeExams() async {
        guard let repo = model.examPreps else { return }
        do { for try await list in repo.observePracticeExams(prepId: prepId) { exams = list; refresh() } } catch {}
    }
}
