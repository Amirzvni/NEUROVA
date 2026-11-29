import NeurovaDomain
import NeurovaStore
import SwiftUI

/// Choose lessons, then ask CORTANA for flashcards or a practice quiz. The work runs as a task during her shift.
struct GenerateSheet: View {
    let subjectId: String
    let preselected: [String]
    @State var kind: GenerateKind

    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.dismiss) private var dismiss
    @State private var lessons: [(lesson: Lesson, hasContent: Bool)] = []
    @State private var selected: Set<String> = []
    @State private var count = 8
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.l) {
            Text(s("generate.title")).nFont(.title)
            Picker("", selection: $kind) {
                Text(s("generate.cards")).tag(GenerateKind.cards)
                Text(s("generate.quiz")).tag(GenerateKind.quiz)
            }
            .labelsHidden().pickerStyle(.segmented)
            Text(kind == .cards ? s("generate.cards.help") : s("generate.quiz.help"))
                .nFont(.callout).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)

            HStack {
                Text(s("generate.lessons")).nFont(.headline)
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
            if kind == .quiz {
                Stepper(value: $count, in: 3...20) { Text(s("generate.count", s.number(count))).nFont(.body) }
            }
            if !model.isOnShift {
                Label(s("generate.offShift"), systemImage: "moon.zzz.fill").nFont(.callout).foregroundStyle(Palette.textSecondary)
            }
            if let error { Text(error).nFont(.callout).foregroundStyle(Palette.coral) }
            HStack {
                Spacer()
                Button(s("common.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(kind == .cards ? s("generate.makeCards") : s("generate.makeQuiz")) { make() }
                    .buttonStyle(ClayButtonStyle()).keyboardShortcut(.defaultAction).disabled(selected.isEmpty)
            }
        }
        .padding(Metrics.xl)
        .frame(width: 520)
        .task { load() }
    }

    private var usable: [Lesson] { lessons.filter(\.hasContent).map(\.lesson) }

    private func load() {
        guard let db = model.database, let detail = try? LibraryRepository(db).subjectDetail(subjectId) else { return }
        let content = LessonContentRepository(db)
        lessons = detail.lessons.map { ($0, (try? content.current($0.id)) != nil) }
        let wanted = preselected.isEmpty ? Set(usable.map(\.id)) : Set(preselected)
        selected = wanted.intersection(usable.map(\.id))
    }

    private func make() {
        let ids = lessons.map(\.lesson.id).filter(selected.contains)       // keep lesson order
        let numbers = lessons.filter { selected.contains($0.lesson.id) }.map { s.number($0.lesson.number) }
        let title = s("quiz.defaultTitle", s.list(numbers))
        if let e = model.generate(kind, subjectId: subjectId, lessonIds: ids, questionCount: count, title: title) { error = e; return }
        dismiss()
    }
}
