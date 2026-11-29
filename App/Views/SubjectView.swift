import NeurovaDomain
import NeurovaStore
import SwiftUI

/// A subject's lesson library: chronological lesson "path", exam dates, and lesson management.
struct SubjectView: View {
    let subjectId: String
    var onGone: () -> Void
    var onOpenLesson: (String) -> Void = { _ in }
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var detail: SubjectDetail?
    @State private var loaded = false
    @State private var showChat = false

    var body: some View {
        // Plain side panel, not `.inspector` (see LessonReaderView: the inspector caused a layout loop and crash).
        HStack(spacing: 0) {
            Group {
                if let detail {
                    content(detail)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            if showChat {
                Divider()
                ChatPanel(scope: .subject(subjectId), onCite: { c in
                    model.pendingAnchor = AppModel.anchor(for: c)
                    onOpenLesson(c.lessonId)
                }, compact: true)
                .frame(width: 370)
            }
        }
        .background(Palette.background)
        .navigationTitle(detail?.subject.name ?? "")
        .task(id: subjectId) {
            if model.pendingSubjectId == subjectId, model.pendingLessonId == nil { model.pendingSubjectId = nil }
            await observe()
        }
    }

    private func observe() async {
        guard let repo = model.libraryRepository else { return }
        do {
            for try await value in repo.observeSubject(subjectId) {
                if value == nil, loaded { onGone(); return }   // trashed or deleted while open
                detail = value
                loaded = true
            }
        } catch {
            model.alertMessage = s("error.loadFailed")
        }
    }

    private func content(_ d: SubjectDetail) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.xl) {
                header(d)
                exams(d)
                lessons(d)
                StudySection(subjectId: d.subject.id, subjectName: d.subject.name)
            }
            .padding(Metrics.xxl)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
    }

    private func header(_ d: SubjectDetail) -> some View {
        let colors = Palette.accent(named: d.subject.color)
        return HStack(spacing: Metrics.l) {
            IconBadge(systemName: d.subject.icon, fill: colors.fill, lip: colors.lip, size: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text(d.subject.name).nFont(.display).foregroundStyle(Palette.textPrimary)
                Text(s.path([d.campus.name, d.term.name])).nFont(.callout).foregroundStyle(Palette.textSecondary)
            }
            Spacer()
            Button { showChat.toggle() } label: { Label(s("chat.ask"), systemImage: "bubble.left.and.text.bubble.right.fill") }
                .buttonStyle(ClaySecondaryButtonStyle())
                .help(s("chat.ask.subject"))
            Menu {
                Button(s("common.edit")) { model.editor = .subject(d.subject, isNew: false) }
                Divider()
                Button(s("trash.move"), role: .destructive) { model.requestTrash(.subject, id: d.subject.id, name: d.subject.name) }
            } label: { Image(systemName: "ellipsis.circle").font(.title2) }
                .menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel(s("common.more"))
        }
    }

    // MARK: Exams

    private func exams(_ d: SubjectDetail) -> some View {
        VStack(alignment: .leading, spacing: Metrics.m) {
            HStack {
                Text(s("exam.section")).nFont(.title).foregroundStyle(Palette.textPrimary)
                Spacer()
                Button { model.presentNewExam(subjectId: d.subject.id) } label: { Label(s("exam.new"), systemImage: "plus") }
                    .buttonStyle(ClaySecondaryButtonStyle())
            }
            if d.calendarItems.isEmpty {
                Text(s("exam.empty")).nFont(.callout).foregroundStyle(Palette.textSecondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Metrics.m) {
                        ForEach(d.calendarItems) { item in
                            Button { model.editor = .calendarItem(item, isNew: false) } label: { ExamCard(item: item) }
                                .buttonStyle(PressableCardStyle())
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    // MARK: Lessons

    private func lessons(_ d: SubjectDetail) -> some View {
        VStack(alignment: .leading, spacing: Metrics.l) {
            HStack {
                Text(s("lesson.section")).nFont(.title).foregroundStyle(Palette.textPrimary)
                Spacer()
                Button { model.presentNewLesson(in: d) } label: {
                    Label(s("lesson.new", s.number(d.suggestedNextNumber)), systemImage: "plus")
                }
                .buttonStyle(ClayButtonStyle())
            }
            if !d.duplicateNumbers.isEmpty {
                Label(s("lesson.duplicates", d.duplicateNumbers.sorted().map(s.number).joined(separator: s("list.separator"))),
                      systemImage: "exclamationmark.triangle.fill")
                    .nFont(.callout).foregroundStyle(Palette.sunLip)
                    .padding(Metrics.m)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Palette.sun.opacity(0.15)))
            }
            if d.lessons.isEmpty {
                EmptyState(mood: .happy, title: s("lesson.empty.title"), message: s("lesson.empty.body"),
                           actionTitle: s("lesson.new", s.number(1))) { model.presentNewLesson(in: d) }
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(d.lessons.enumerated()), id: \.element.id) { index, lesson in
                        Button { onOpenLesson(lesson.id) } label: {
                            LessonPathRow(lesson: lesson, accent: d.subject.color, isFirst: index == 0,
                                          isLast: index == d.lessons.count - 1,
                                          duplicate: d.duplicateNumbers.contains(lesson.number))
                        }
                        .buttonStyle(PressableCardStyle())
                        .contextMenu {
                                Button(s("reader.open")) { onOpenLesson(lesson.id) }
                                Button(s("lesson.editDetails")) { model.presentEdit(lesson, in: d) }
                                Button(s("common.moveEarlier")) { model.moveLesson(lesson.id, in: d, by: -1) }
                                    .disabled(index == 0)
                                Button(s("common.moveLater")) { model.moveLesson(lesson.id, in: d, by: 1) }
                                    .disabled(index == d.lessons.count - 1)
                                Divider()
                                Button(s("trash.move"), role: .destructive) {
                                    model.requestTrash(.lesson, id: lesson.id, name: lesson.title)
                                }
                            }
                    }
                }
            }
        }
    }
}

/// One stop on the lesson path: a numbered clay bubble connected to its neighbours, plus a lesson card.
struct LessonPathRow: View {
    let lesson: Lesson
    let accent: String
    let isFirst: Bool
    let isLast: Bool
    let duplicate: Bool
    @Environment(\.strings) private var s
    @State private var hovering = false

    var body: some View {
        let colors = Palette.accent(named: accent)
        HStack(alignment: .center, spacing: Metrics.l) {
            ZStack {
                VStack(spacing: 0) {
                    Rectangle().fill(isFirst ? .clear : Palette.stroke).frame(width: 4)
                    Rectangle().fill(isLast ? .clear : Palette.stroke).frame(width: 4)
                }
                ZStack {
                    Circle().fill(colors.lip).offset(y: 4)
                    Circle().fill(colors.fill)
                    Circle().fill(.white.opacity(0.25)).frame(width: 26, height: 9).offset(y: -15)
                    Text(s.number(lesson.number))
                        .font(.system(size: 20, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                }
                .frame(width: 54, height: 54)
                .scaleEffect(hovering ? 1.08 : 1)
            }
            .frame(width: 60)

            VStack(alignment: .leading, spacing: 4) {
                Text(lesson.title).nFont(.headline).foregroundStyle(Palette.textPrimary).lineLimit(2)
                HStack(spacing: Metrics.s) {
                    if let date = lesson.lectureDate {
                        Label(s.date(date, time: .omitted), systemImage: "calendar").labelStyle(.titleAndIcon)
                    }
                    StatusPill(text: s("lesson.status.\(lesson.status.rawValue)"), kind: lesson.status == .published ? .good : .neutral)
                    if duplicate {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.sunLip)
                            .accessibilityLabel(s("lesson.duplicateOne"))
                    }
                }
                .nFont(.callout).foregroundStyle(Palette.textSecondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward").foregroundStyle(Palette.textSecondary.opacity(0.6))
        }
        .padding(.vertical, Metrics.s)
        .padding(.horizontal, Metrics.m)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(hovering ? Palette.surface : .clear)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(Motion.pop, value: hovering)
        .accessibilityElement(children: .combine)
    }
}

struct ExamCard: View {
    let item: CalendarItem
    @Environment(\.strings) private var s

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: icon).foregroundStyle(Palette.coral)
                Text(item.title).nFont(.headline).foregroundStyle(Palette.textPrimary).lineLimit(1)
            }
            Text(s.date(item.dueAt, style: .abbreviated, time: .shortened)).nFont(.callout).foregroundStyle(Palette.textSecondary)
            ExamCountdownChip(item: item)
        }
        .frame(minWidth: 180, alignment: .leading)
        .clayCard(tint: Palette.coral, padding: Metrics.l)
    }

    private var icon: String {
        switch item.kind {
        case .exam: "flag.checkered"; case .assignment: "doc.text.fill"; case .goal: "target"; case .event: "star.fill"
        }
    }
}
