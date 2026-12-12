import NeurovaDomain
import NeurovaStore
import SwiftUI

/// Several files at once: usually the pages of one session. Choose the lesson once and every page goes into it, in
/// order (by file name, the way a camera or scanner numbers them). Or import them separately as before.
struct SessionImportSheet: View {
    let urls: [URL]
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.strings) private var s

    @State private var oneSession = true
    @State private var subjectId = ""
    @State private var addToExisting = false
    @State private var number = 1
    @State private var title = ""
    @State private var lessonId = ""
    @State private var lessons: [Lesson] = []
    @State private var error: String?

    /// Page order: natural file-name order (IMG_2 before IMG_10).
    static func ordered(_ urls: [URL]) -> [URL] {
        urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private var subjects: [DestinationSheet.SubjectOption] {
        model.library.campuses.flatMap { c in c.terms.flatMap { t in t.subjects.map {
            DestinationSheet.SubjectOption(id: $0.id, label: s.path([c.campus.name, t.term.name, $0.subject.name]))
        } } }
    }

    var body: some View {
        FormChrome(title: s("session.title", s.number(urls.count)), error: error, onSave: save) {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(Self.ordered(urls).enumerated()), id: \.offset) { i, url in
                        Label("\(s.number(i + 1)). \(s.isolate(url.lastPathComponent))", systemImage: "doc.richtext")
                            .nFont(.callout).foregroundStyle(Palette.textSecondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 120)
            Picker("", selection: $oneSession) {
                Text(s("session.one")).tag(true)
                Text(s("session.separate")).tag(false)
            }
            .labelsHidden().pickerStyle(.segmented)
            if oneSession {
                if subjects.isEmpty {
                    Text(s("dest.noSubjects")).nFont(.body).foregroundStyle(Palette.textSecondary)
                } else {
                    FieldLabel(text: s("kind.subject"))
                    Picker("", selection: $subjectId) { ForEach(subjects) { Text($0.label).tag($0.id) } }.labelsHidden()
                    Picker("", selection: $addToExisting) {
                        Text(s("dest.newLesson")).tag(false)
                        Text(s("dest.existingLesson")).tag(true)
                    }
                    .labelsHidden().pickerStyle(.segmented).disabled(lessons.isEmpty)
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
                    }
                }
                Text(s("session.body")).nFont(.caption).foregroundStyle(Palette.textSecondary)
            } else {
                Text(s("session.separateBody")).nFont(.caption).foregroundStyle(Palette.textSecondary)
            }
        }
        .frame(width: 560).background(Palette.background)
        .onAppear {
            subjectId = model.subjectList.first?.id ?? subjects.first?.id ?? ""
            loadLessons()
        }
        .onChange(of: subjectId) { _, _ in loadLessons() }
    }

    private func loadLessons() {
        guard !subjectId.isEmpty, let detail = try? model.libraryRepository?.subjectDetail(subjectId) else { lessons = []; return }
        lessons = detail.lessons
        number = detail.suggestedNextNumber
        if title.isEmpty { title = s("lesson.defaultTitle", s.number(number)) }
        if !lessons.contains(where: { $0.id == lessonId }) { lessonId = lessons.last?.id ?? "" }
        if lessons.isEmpty { addToExisting = false }
    }

    private func save() {
        let files = Self.ordered(urls)
        guard oneSession else { model.importFiles(files); dismiss(); return }
        guard !subjectId.isEmpty, let library = model.libraryRepository else { error = s("dest.noSubjects"); return }
        do {
            let target: String
            if addToExisting, !lessonId.isEmpty {
                target = lessonId
            } else {
                // The lesson exists right away (empty), so every page can be filed into it as it finishes.
                target = try library.save(Lesson(subjectId: subjectId, number: number, title: title)).id
            }
            model.importFiles(files, intoLesson: target)
            model.openLesson(target)
            dismiss()
        } catch let e as ValidationError {
            error = model.describe(e)
        } catch {
            self.error = s("error.saveFailed")
        }
    }
}
