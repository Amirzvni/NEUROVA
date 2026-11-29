import NeurovaDomain
import NeurovaStore
import SwiftUI

/// Start preparing for an exam: which exam (optional) and which lessons it covers.
struct NewExamPrepSheet: View {
    let subjectId: String
    let examId: String?

    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.dismiss) private var dismiss
    @State private var exams: [CalendarItem] = []
    @State private var exam: String?
    @State private var title = ""
    @State private var lessons: [(lesson: Lesson, hasContent: Bool)] = []
    @State private var selected: Set<String> = []
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.l) {
            Text(s("prep.new.title")).nFont(.title)
            Text(s("prep.new.body")).nFont(.callout).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            if !exams.isEmpty {
                Picker(s("prep.exam"), selection: $exam) {
                    Text(s("prep.noExam")).tag(String?.none)
                    ForEach(exams) { e in Text(s.isolate(e.title) + " · " + s.date(e.dueAt, time: .omitted)).tag(Optional(e.id)) }
                }
                .onChange(of: exam) { _, id in if let e = exams.first(where: { $0.id == id }) { title = e.title } }
            }
            TextField(s("prep.titleField"), text: $title).textFieldStyle(.roundedBorder)
            HStack {
                Text(s("prep.scope")).nFont(.headline)
                Spacer()
                Button(selected.count == usable.count ? s("generate.none") : s("generate.all")) {
                    selected = selected.count == usable.count ? [] : Set(usable.map(\.id))
                }
                .buttonStyle(.borderless)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(lessons, id: \.lesson.id) { item in
                        Toggle(isOn: Binding(get: { selected.contains(item.lesson.id) },
                                             set: { on in if on { selected.insert(item.lesson.id) } else { selected.remove(item.lesson.id) } })) {
                            HStack {
                                Text(s("reader.lessonLine", s.number(item.lesson.number)) + " · " + s.isolate(item.lesson.title)).nFont(.body)
                                if !item.hasContent { Text(s("generate.noContent")).nFont(.caption).foregroundStyle(Palette.textSecondary) }
                            }
                        }
                        .toggleStyle(.checkbox)
                        .disabled(!item.hasContent)
                    }
                }
            }
            .frame(minHeight: 120, maxHeight: 260)
            if !model.isOnShift {
                Label(s("generate.offShift"), systemImage: "moon.zzz.fill").nFont(.callout).foregroundStyle(Palette.textSecondary)
            }
            if let error { Text(error).nFont(.callout).foregroundStyle(Palette.coral) }
            HStack {
                Spacer()
                Button(s("common.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(s("prep.start")) { create() }
                    .buttonStyle(ClayButtonStyle()).keyboardShortcut(.defaultAction)
                    .disabled(selected.isEmpty || title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(Metrics.xl)
        .frame(width: 540)
        .task { load() }
    }

    private var usable: [Lesson] { lessons.filter(\.hasContent).map(\.lesson) }

    private func load() {
        guard let db = model.database, let detail = try? LibraryRepository(db).subjectDetail(subjectId) else { return }
        exams = detail.calendarItems.filter { $0.kind == .exam }.sorted { $0.dueAt < $1.dueAt }
        let content = LessonContentRepository(db)
        lessons = detail.lessons.map { ($0, (try? content.current($0.id)) != nil) }
        selected = Set(usable.map(\.id))
        exam = examId ?? exams.first { $0.dueAt >= Calendar.current.startOfDay(for: .now) }?.id
        title = exams.first { $0.id == exam }?.title ?? s("prep.defaultTitle", detail.subject.name)
    }

    private func create() {
        let ids = lessons.map(\.lesson.id).filter(selected.contains)
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let e = model.createExamPrep(subjectId: subjectId, examId: exam, title: name, lessonIds: ids) { error = e }
    }
}
