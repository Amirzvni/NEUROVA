import NeurovaDomain
import NeurovaStore
import SwiftUI

/// A learning space: its terms (as chips) and the selected term's subjects (as cards).
struct CampusView: View {
    let campusId: String
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var selectedTermId: String?
    @State private var path = NavigationPath()

    struct SubjectRoute: Hashable { let id: String }
    struct LessonRoute: Hashable { let id: String }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let node = model.library.campus(campusId) {
                    content(node)
                } else {
                    Color.clear
                }
            }
            .navigationDestination(for: SubjectRoute.self) { route in
                SubjectView(subjectId: route.id, onGone: { path = NavigationPath() },
                            onOpenLesson: { path.append(LessonRoute(id: $0)) })
            }
            .navigationDestination(for: LessonRoute.self) { route in
                LessonReaderView(lessonId: route.id)
            }
        }
        .task { await Task.yield(); try? await Task.sleep(for: .milliseconds(50)); openPendingSubject() }   // NavigationStack ignores path changes in its first onAppear
        .onChange(of: model.pendingSubjectId) { _, new in
            guard new != nil else { return }
            Task { try? await Task.sleep(for: .milliseconds(50)); openPendingSubject() }
        }
    }

    /// After approving an import, jump straight to the lesson's subject.
    private func openPendingSubject() {
        // Idempotent: the pending route is cleared only when the destination actually appears
        // (SubjectView / LessonReaderView), because early path changes can be dropped while the stack settles.
        guard let id = model.pendingSubjectId, let node = model.library.campus(campusId) else { return }
        if let term = node.terms.first(where: { $0.subjects.contains { $0.id == id } }) { selectedTermId = term.id }
        var newPath = NavigationPath()
        newPath.append(SubjectRoute(id: id))
        if let lesson = model.pendingLessonId { newPath.append(LessonRoute(id: lesson)) }
        path = newPath
    }

    private func content(_ node: CampusNode) -> some View {
        let term = node.terms.first { $0.id == selectedTermId } ?? node.terms.first
        return ScrollView {
            VStack(alignment: .leading, spacing: Metrics.xl) {
                header(node)
                if node.terms.isEmpty {
                    EmptyState(title: s("term.empty.title"), message: s("term.empty.body"),
                               actionTitle: s("term.new")) { model.presentNewTerm(campusId: node.id) }
                } else {
                    termChips(node, selected: term?.id)
                    if let term { termSection(term, campus: node) }
                }
            }
            .padding(Metrics.xxl)
            .frame(maxWidth: 1100)
            .frame(maxWidth: .infinity)
        }
        .background(Palette.background)
    }

    private func header(_ node: CampusNode) -> some View {
        let colors = Palette.accent(named: node.campus.color)
        return HStack(spacing: Metrics.l) {
            IconBadge(systemName: node.campus.icon, fill: colors.fill, lip: colors.lip, size: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text(node.campus.name).nFont(.display).foregroundStyle(Palette.textPrimary)
                let subjects = node.terms.reduce(0) { $0 + $1.subjects.count }
                Text(s("campus.summary", s.number(node.terms.count), s.number(subjects)))
                    .nFont(.callout).foregroundStyle(Palette.textSecondary)
            }
            Spacer()
            Menu {
                Button(s("common.edit")) { model.editor = .campus(node.campus, isNew: false) }
                Divider()
                Button(s("trash.move"), role: .destructive) {
                    model.requestTrash(.campus, id: node.id, name: node.campus.name)
                }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title2)
            }
            .menuStyle(.borderlessButton).fixedSize()
            .accessibilityLabel(s("common.more"))
        }
    }

    private func termChips(_ node: CampusNode, selected: String?) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Metrics.s) {
                ForEach(node.terms) { t in
                    let isOn = t.id == selected
                    Button { selectedTermId = t.id } label: {
                        Text(t.term.name).nFont(.headline)
                    }
                    .buttonStyle(isOn ? AnyButtonStyle(ClayButtonStyle()) : AnyButtonStyle(ClaySecondaryButtonStyle()))
                    .contextMenu { termMenu(t, campus: node) }
                }
                Button { model.presentNewTerm(campusId: node.id) } label: {
                    Label(s("term.new"), systemImage: "plus")
                }
                .buttonStyle(ClaySecondaryButtonStyle())
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func termMenu(_ t: TermNode, campus: CampusNode) -> some View {
        Button(s("common.edit")) { model.editor = .term(t.term, isNew: false) }
        Button(s("common.moveEarlier")) { model.moveTerm(t.id, in: campus, by: -1) }
        Button(s("common.moveLater")) { model.moveTerm(t.id, in: campus, by: 1) }
        Divider()
        Button(s("trash.move"), role: .destructive) { model.requestTrash(.term, id: t.id, name: t.term.name) }
    }

    private func termSection(_ t: TermNode, campus: CampusNode) -> some View {
        VStack(alignment: .leading, spacing: Metrics.l) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.term.name).nFont(.title).foregroundStyle(Palette.textPrimary)
                    if let range = dateRange(t.term) {
                        Text(range).nFont(.callout).foregroundStyle(Palette.textSecondary)
                    }
                }
                Spacer()
                Menu { termMenu(t, campus: campus) } label: { Image(systemName: "ellipsis.circle").font(.title3) }
                    .menuStyle(.borderlessButton).fixedSize()
                    .accessibilityLabel(s("common.more"))
            }
            let columns = [GridItem(.adaptive(minimum: 220), spacing: Metrics.l)]
            LazyVGrid(columns: columns, alignment: .leading, spacing: Metrics.l) {
                ForEach(t.subjects) { summary in
                    Button { path.append(SubjectRoute(id: summary.id)) } label: { SubjectCard(summary: summary) }
                        .buttonStyle(PressableCardStyle())
                        .contextMenu {
                            Button(s("common.edit")) { model.editor = .subject(summary.subject, isNew: false) }
                            Button(s("common.moveEarlier")) { model.moveSubject(summary.id, in: t, by: -1) }
                            Button(s("common.moveLater")) { model.moveSubject(summary.id, in: t, by: 1) }
                            Divider()
                            Button(s("trash.move"), role: .destructive) {
                                model.requestTrash(.subject, id: summary.id, name: summary.subject.name)
                            }
                        }
                }
                Button { model.presentNewSubject(termId: t.id) } label: { AddCard(title: s("subject.new")) }
                    .buttonStyle(PressableCardStyle())
            }
        }
    }

    private func dateRange(_ term: Term) -> String? {
        switch (term.startsOn, term.endsOn) {
        case let (a?, b?): "\(s.date(a, time: .omitted)) – \(s.date(b, time: .omitted))"
        case let (a?, nil): s.date(a, time: .omitted)
        case let (nil, b?): s.date(b, time: .omitted)
        default: nil
        }
    }
}

struct SubjectCard: View {
    let summary: SubjectSummary
    @Environment(\.strings) private var s

    var body: some View {
        let colors = Palette.accent(named: summary.subject.color)
        VStack(alignment: .leading, spacing: Metrics.m) {
            HStack {
                IconBadge(systemName: summary.subject.icon, fill: colors.fill, lip: colors.lip, size: 50)
                Spacer()
                if let exam = summary.nextExam {
                    ExamCountdownChip(item: exam)
                }
            }
            Text(summary.subject.name).nFont(.headline).foregroundStyle(Palette.textPrimary)
                .lineLimit(2).multilineTextAlignment(.leading)
            Text(s("subject.lessonCount", s.number(summary.lessonCount))).nFont(.callout).foregroundStyle(Palette.textSecondary)
        }
        .frame(maxWidth: .infinity, minHeight: 130, alignment: .topLeading)
        .clayCard(tint: colors.fill, padding: Metrics.l)
    }
}

struct AddCard: View {
    let title: String
    var body: some View {
        VStack(spacing: Metrics.s) {
            Image(systemName: "plus.circle.fill").font(.system(size: 30, weight: .bold)).foregroundStyle(Palette.primary)
            Text(title).nFont(.headline).foregroundStyle(Palette.primary)
        }
        .frame(maxWidth: .infinity, minHeight: 130)
        .padding(Metrics.l)
        .background {
            RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                .strokeBorder(Palette.primary.opacity(0.45), style: StrokeStyle(lineWidth: 2, dash: [7, 6]))
        }
        .padding(.bottom, Metrics.lip)
    }
}

/// Shows "in 5 days" / "today" for an upcoming exam.
struct ExamCountdownChip: View {
    let item: CalendarItem
    @Environment(\.strings) private var s

    var body: some View {
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: .now),
                                                   to: Calendar.current.startOfDay(for: item.dueAt)).day ?? 0
        let urgent = days <= 7
        HStack(spacing: 4) {
            Image(systemName: "flag.checkered")
            Text(countdown(days))
        }
        .nFont(.caption)
        .foregroundStyle(urgent ? Palette.coral : Palette.textSecondary)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Capsule().fill((urgent ? Palette.coral : Palette.textSecondary).opacity(0.14)))
    }

    private func countdown(_ days: Int) -> String {
        switch days {
        case ..<0: s("exam.past")
        case 0: s("exam.today")
        case 1: s("exam.tomorrow")
        default: s("exam.inDays", s.number(days))
        }
    }
}

/// Cards that sink slightly when pressed.
struct PressableCardStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .offset(y: configuration.isPressed ? 2 : 0)
            .animation(Motion.press, value: configuration.isPressed)
            .contentShape(Rectangle())
    }
}

/// Type-erased ButtonStyle so a ternary can pick a style.
struct AnyButtonStyle: ButtonStyle {
    private let make: (Configuration) -> AnyView
    init<S: ButtonStyle>(_ style: S) { make = { AnyView(style.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}
