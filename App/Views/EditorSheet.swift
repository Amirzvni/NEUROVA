import NeurovaDomain
import SwiftUI

/// One sheet that hosts every create/edit form.
struct EditorSheet: View {
    let route: EditorRoute
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            switch route {
            case let .campus(c, isNew): CampusEditor(campus: c, isNew: isNew)
            case let .term(t, isNew): TermEditor(term: t, isNew: isNew)
            case let .subject(sub, isNew): SubjectEditor(subject: sub, isNew: isNew)
            case let .lesson(l, isNew, numbers): LessonEditor(lesson: l, isNew: isNew, otherNumbers: numbers)
            case let .calendarItem(i, isNew): CalendarItemEditor(item: i, isNew: isNew)
            }
        }
        .environment(model)
        .frame(width: 480)
        .background(Palette.background)
    }
}

/// Common form chrome: title, fields, inline error, Cancel / Save.
struct FormChrome<Fields: View>: View {
    let title: String
    let error: String?
    var destructiveTitle: String? = nil
    var onDestructive: (() -> Void)? = nil
    var saveTitle: String? = nil
    let onSave: () -> Void
    @ViewBuilder var fields: () -> Fields
    @Environment(\.dismiss) private var dismiss
    @Environment(\.strings) private var s

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.l) {
            Text(title).nFont(.title).foregroundStyle(Palette.textPrimary)
            fields()
            if let error {
                Label(error, systemImage: "exclamationmark.circle.fill").nFont(.callout).foregroundStyle(Palette.coral)
            }
            HStack {
                if let destructiveTitle, let onDestructive {
                    Button(destructiveTitle, role: .destructive, action: onDestructive)
                }
                Spacer()
                Button(s("common.cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(ClaySecondaryButtonStyle())
                Button(saveTitle ?? s("common.save"), action: onSave)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(ClayButtonStyle())
            }
            .padding(.top, Metrics.s)
        }
        .padding(Metrics.xl)
    }
}

struct FieldLabel: View {
    let text: String
    var body: some View { Text(text).nFont(.callout).foregroundStyle(Palette.textSecondary) }
}

/// Choose an SF Symbol from a curated set.
struct IconPicker: View {
    let options: [String]
    @Binding var selection: String
    let accent: String

    var body: some View {
        let colors = Palette.accent(named: accent)
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(40), spacing: 8), count: 8), alignment: .leading, spacing: 8) {
            ForEach(options, id: \.self) { icon in
                Button { selection = icon } label: {
                    Image(systemName: icon)
                        .font(.system(size: 17, weight: .bold))
                        .frame(width: 38, height: 38)
                        .foregroundStyle(selection == icon ? .white : colors.fill)
                        .background(Circle().fill(selection == icon ? colors.fill : colors.fill.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(icon)
                .accessibilityAddTraits(selection == icon ? .isSelected : [])
            }
        }
    }
}

struct ColorPickerRow: View {
    @Binding var selection: String
    static let options = ["blue", "sky", "teal", "violet", "coral", "sun"]

    var body: some View {
        HStack(spacing: 10) {
            ForEach(Self.options, id: \.self) { name in
                let colors = Palette.accent(named: name)
                Button { selection = name } label: {
                    ZStack {
                        Circle().fill(colors.lip).offset(y: 3)
                        Circle().fill(colors.fill)
                        if selection == name { Image(systemName: "checkmark").font(.system(size: 13, weight: .heavy)).foregroundStyle(.white) }
                    }
                    .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(name)
                .accessibilityAddTraits(selection == name ? .isSelected : [])
            }
        }
    }
}

// MARK: - Editors

struct CampusEditor: View {
    @State var campus: Campus
    let isNew: Bool
    @State private var error: String?
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.strings) private var s

    static let icons = ["building.columns.fill", "graduationcap.fill", "books.vertical.fill", "globe.europe.africa.fill",
                        "brain.head.profile", "lightbulb.fill", "star.fill", "house.fill", "flask.fill",
                        "chart.line.uptrend.xyaxis", "character.book.closed.fill", "music.note", "laptopcomputer",
                        "paintpalette.fill", "heart.fill", "airplane"]

    var body: some View {
        FormChrome(title: s(isNew ? "campus.new" : "campus.edit"), error: error, onSave: save) {
            FieldLabel(text: s("field.name"))
            TextField(s("campus.namePlaceholder"), text: $campus.name).textFieldStyle(.roundedBorder).nFont(.body)
            FieldLabel(text: s("field.color"))
            ColorPickerRow(selection: $campus.color)
            FieldLabel(text: s("field.icon"))
            IconPicker(options: Self.icons, selection: $campus.icon, accent: campus.color)
        }
    }

    private func save() {
        error = model.save(campus, isNew: isNew)
        if error == nil { dismiss() }
    }
}

struct TermEditor: View {
    @State var term: Term
    let isNew: Bool
    @State private var error: String?
    @State private var hasDates = false
    @State private var start = Date()
    @State private var end = Calendar.current.date(byAdding: .month, value: 4, to: .now)!
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.strings) private var s

    var body: some View {
        FormChrome(title: s(isNew ? "term.new" : "term.edit"), error: error, onSave: save) {
            FieldLabel(text: s("field.name"))
            TextField(s("term.namePlaceholder"), text: $term.name).textFieldStyle(.roundedBorder).nFont(.body)
            Toggle(s("term.hasDates"), isOn: $hasDates).nFont(.body)
            if hasDates {
                DatePicker(s("term.start"), selection: $start, displayedComponents: .date)
                DatePicker(s("term.end"), selection: $end, displayedComponents: .date)
            }
        }
        .onAppear {
            if let a = term.startsOn { start = a; hasDates = true }
            if let b = term.endsOn { end = b; hasDates = true }
        }
    }

    private func save() {
        var t = term
        t.startsOn = hasDates ? start : nil
        t.endsOn = hasDates ? end : nil
        error = model.save(t)
        if error == nil { dismiss() }
    }
}

struct SubjectEditor: View {
    @State var subject: Subject
    let isNew: Bool
    @State private var error: String?
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.strings) private var s

    static let icons = ["book.closed.fill", "function", "atom", "sum", "chart.bar.fill", "chart.line.uptrend.xyaxis",
                        "dollarsign.circle.fill", "banknote.fill", "scalemass.fill", "flask.fill", "leaf.fill", "cpu.fill",
                        "globe", "character.bubble.fill", "textformat.abc", "paintbrush.fill"]

    var body: some View {
        FormChrome(title: s(isNew ? "subject.new" : "subject.edit"), error: error, onSave: save) {
            FieldLabel(text: s("field.name"))
            TextField(s("subject.namePlaceholder"), text: $subject.name).textFieldStyle(.roundedBorder).nFont(.body)
            FieldLabel(text: s("subject.language"))
            Picker("", selection: $subject.primaryLanguage) {
                Text(verbatim: "فارسی").tag(ContentLanguage.persian)
                Text(verbatim: "English").tag(ContentLanguage.english)
                Text(s("subject.language.mixed")).tag(ContentLanguage.mixed)
            }
            .labelsHidden().pickerStyle(.segmented)
            FieldLabel(text: s("field.color"))
            ColorPickerRow(selection: $subject.color)
            FieldLabel(text: s("field.icon"))
            IconPicker(options: Self.icons, selection: $subject.icon, accent: subject.color)
        }
    }

    private func save() {
        error = model.save(subject)
        if error == nil { dismiss() }
    }
}

struct LessonEditor: View {
    @State var lesson: Lesson
    let isNew: Bool
    let otherNumbers: [Int]
    @State private var error: String?
    @State private var hasDate = true
    @State private var date = Date()
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.strings) private var s

    var body: some View {
        FormChrome(title: s(isNew ? "lesson.newTitle" : "lesson.edit"), error: error, onSave: save) {
            HStack(alignment: .top, spacing: Metrics.l) {
                VStack(alignment: .leading) {
                    FieldLabel(text: s("lesson.number"))
                    HStack {
                        TextField("", value: $lesson.number, format: .number)
                            .textFieldStyle(.roundedBorder).frame(width: 64)
                            .environment(\.layoutDirection, .leftToRight)
                        Stepper("", value: $lesson.number, in: 1...999).labelsHidden()
                    }
                }
                VStack(alignment: .leading) {
                    FieldLabel(text: s("field.title"))
                    TextField(s("lesson.titlePlaceholder"), text: $lesson.title).textFieldStyle(.roundedBorder).nFont(.body)
                }
            }
            if isNew {
                Text(s("lesson.suggestedHint", s.number(LessonNumbering.suggestNext(existing: otherNumbers))))
                    .nFont(.caption).foregroundStyle(Palette.textSecondary)
            }
            if otherNumbers.contains(lesson.number) {
                Label(s("lesson.numberTaken", s.number(lesson.number)), systemImage: "exclamationmark.triangle.fill")
                    .nFont(.callout).foregroundStyle(Palette.sunLip)
            }
            Toggle(s("lesson.hasDate"), isOn: $hasDate).nFont(.body)
            if hasDate {
                DatePicker(s("lesson.date"), selection: $date, displayedComponents: .date)
            }
        }
        .onAppear {
            if let d = lesson.lectureDate { date = d } else { hasDate = isNew }
        }
    }

    private func save() {
        var l = lesson
        l.lectureDate = hasDate ? Calendar.current.startOfDay(for: date) : nil
        error = model.save(l)
        if error == nil { dismiss() }
    }
}

struct CalendarItemEditor: View {
    @State var item: CalendarItem
    let isNew: Bool
    @State private var error: String?
    @State private var confirmDelete = false
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.strings) private var s

    var body: some View {
        FormChrome(title: s(isNew ? "exam.new" : "exam.edit"), error: error,
                   destructiveTitle: isNew ? nil : s("common.delete"), onDestructive: { confirmDelete = true }, onSave: save) {
            FieldLabel(text: s("field.title"))
            TextField(s("exam.titlePlaceholder"), text: $item.title).textFieldStyle(.roundedBorder).nFont(.body)
            Picker(s("exam.kind"), selection: $item.kind) {
                Text(s("exam.kind.exam")).tag(CalendarItemKind.exam)
                Text(s("exam.kind.assignment")).tag(CalendarItemKind.assignment)
                Text(s("exam.kind.event")).tag(CalendarItemKind.event)
            }
            DatePicker(s("exam.when"), selection: $item.dueAt)
            FieldLabel(text: s("exam.notes"))
            TextField(s("exam.notesPlaceholder"), text: $item.notes, axis: .vertical)
                .lineLimit(2...4).textFieldStyle(.roundedBorder).nFont(.body)
            Text(s("exam.localOnly")).nFont(.caption).foregroundStyle(Palette.textSecondary)
        }
        .confirmationDialog(s("exam.deleteConfirm", item.title), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(s("common.delete"), role: .destructive) {
                error = model.deleteCalendarItem(item)
                if error == nil { dismiss() }
            }
        }
    }

    private func save() {
        error = model.save(item)
        if error == nil { dismiss() }
    }
}
