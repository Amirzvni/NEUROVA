import NeurovaDomain
import NeurovaStore
import SwiftUI

/// Confirm or change where an import goes: subject, and a new lesson or an existing one.
struct DestinationSheet: View {
    let row: ImportSummary
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.strings) private var s

    @State private var subjectId: String = ""
    @State private var addToExisting = false
    @State private var number = 1
    @State private var title = ""
    @State private var lessonId: String = ""
    @State private var lessons: [Lesson] = []
    @State private var error: String?

    struct SubjectOption: Identifiable { var id: String; var label: String }

    private var subjects: [SubjectOption] {
        model.library.campuses.flatMap { c in c.terms.flatMap { t in t.subjects.map {
            SubjectOption(id: $0.id, label: s.path([c.campus.name, t.term.name, $0.subject.name]))
        } } }
    }

    var body: some View {
        FormChrome(title: s("dest.title"), error: error, onSave: save) {
            if let sug = row.item.suggestion { suggestionBanner(sug) }
            if !row.item.nearDuplicates.isEmpty {
                Label(s("import.nearDuplicate", row.item.nearDuplicates.map(\.displayName).joined(separator: s("list.separator"))),
                      systemImage: "square.on.square").nFont(.callout).foregroundStyle(Palette.sunLip)
            }
            if subjects.isEmpty {
                Text(s("dest.noSubjects")).nFont(.body).foregroundStyle(Palette.textSecondary)
            } else {
                FieldLabel(text: s("kind.subject"))
                Picker("", selection: $subjectId) {
                    ForEach(subjects) { Text($0.label).tag($0.id) }
                }
                .labelsHidden()
                Picker("", selection: $addToExisting) {
                    Text(s("dest.newLesson")).tag(false)
                    Text(s("dest.existingLesson")).tag(true)
                }
                .labelsHidden().pickerStyle(.segmented)
                .disabled(lessons.isEmpty)
                if addToExisting {
                    Picker(s("kind.lesson"), selection: $lessonId) {
                        ForEach(lessons) { Text("\(s.number($0.number)) · \($0.title)").tag($0.id) }
                    }
                } else {
                    HStack(alignment: .top, spacing: Metrics.l) {
                        VStack(alignment: .leading) {
                            FieldLabel(text: s("lesson.number"))
                            HStack {
                                TextField("", value: $number, format: .number).textFieldStyle(.roundedBorder).frame(width: 64)
                                    .environment(\.layoutDirection, .leftToRight)
                                Stepper("", value: $number, in: 1...999).labelsHidden()
                            }
                        }
                        VStack(alignment: .leading) {
                            FieldLabel(text: s("field.title"))
                            TextField(s("lesson.titlePlaceholder"), text: $title).textFieldStyle(.roundedBorder).nFont(.body)
                        }
                    }
                    if lessons.contains(where: { $0.number == number }) {
                        Label(s("lesson.numberTaken", s.number(number)), systemImage: "exclamationmark.triangle.fill")
                            .nFont(.callout).foregroundStyle(Palette.sunLip)
                    }
                }
                if row.segmentCount > 1 {
                    Text(s("import.estimate", s.number(row.segmentCount))).nFont(.caption).foregroundStyle(Palette.textSecondary)
                }
            }
        }
        .frame(width: 560)
        .background(Palette.background)
        .onAppear(perform: prefill)
        .onChange(of: subjectId) { _, _ in loadLessons(keepNumber: false) }
    }

    private func suggestionBanner(_ sug: DestinationSuggestion) -> some View {
        HStack(alignment: .top, spacing: Metrics.m) {
            MascotView(mood: .thinking, animated: false).frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text(s("dest.suggests", s.number(Int((sug.confidence * 100).rounded())))).nFont(.headline).foregroundStyle(Palette.textPrimary)
                Text(sug.reason).nFont(.callout).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                if sug.subjectId == nil, let name = sug.newSubjectName {
                    Text(s("dest.newSubjectHint", name)).nFont(.caption).foregroundStyle(Palette.textSecondary)
                }
            }
        }
        .padding(Metrics.m)
        .background(RoundedRectangle(cornerRadius: 14).fill(Palette.primary.opacity(0.1)))
    }

    private func prefill() {
        let sug = row.item.suggestion
        subjectId = sug?.subjectId ?? subjects.first?.id ?? ""
        title = sug.flatMap { $0.title.isEmpty ? nil : $0.title } ?? row.item.displayName
        loadLessons(keepNumber: false)
        if let n = sug?.lessonNumber { number = n }
        if let cont = sug?.continuesLessonId, lessons.contains(where: { $0.id == cont }) {
            addToExisting = true; lessonId = cont
        }
        if case .newLesson(let sid, let n, let t)? = row.item.destination { subjectId = sid; number = n; title = t; loadLessons(keepNumber: true) }
        if case .existingLesson(let lid)? = row.item.destination { addToExisting = true; lessonId = lid }
    }

    private func loadLessons(keepNumber: Bool) {
        guard !subjectId.isEmpty, let detail = try? model.libraryRepository?.subjectDetail(subjectId) else { lessons = []; return }
        lessons = detail.lessons
        if !keepNumber { number = detail.suggestedNextNumber }
        if !lessons.contains(where: { $0.id == lessonId }) { lessonId = lessons.last?.id ?? "" }
        if lessons.isEmpty { addToExisting = false }
    }

    private func save() {
        guard !subjectId.isEmpty else { error = s("dest.noSubjects"); return }
        let choice: DestinationChoice = addToExisting && !lessonId.isEmpty
            ? .existingLesson(lessonId: lessonId)
            : .newLesson(subjectId: subjectId, number: number, title: title)
        error = model.setDestination(row.id, choice)
        if error == nil { dismiss() }
    }
}
