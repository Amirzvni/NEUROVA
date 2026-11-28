import NeurovaDomain
import NeurovaImport
import NeurovaReader
import NeurovaStore
import SwiftUI

/// The original handwriting a block came from, with its region outlined.
struct SourceSheet: View {
    let refs: [SourceRef]
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.strings) private var s
    @State private var index = 0
    @State private var location: SourceLocation?
    @State private var image: NSImage?

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.m) {
            HStack {
                Text(s("reader.sourceTitle")).nFont(.title)
                Spacer()
                if refs.count > 1 {
                    Button { index = max(0, index - 1) } label: { Image(systemName: "chevron.left") }.disabled(index == 0)
                    Text(s("review.part", s.number(index + 1), s.number(refs.count))).nFont(.callout)
                    Button { index = min(refs.count - 1, index + 1) } label: { Image(systemName: "chevron.right") }.disabled(index >= refs.count - 1)
                }
            }
            .environment(\.layoutDirection, .leftToRight)
            if refs.isEmpty {
                Text(s("reader.noSource")).nFont(.body).foregroundStyle(Palette.textSecondary)
            } else if let image, let location {
                GeometryReader { geo in
                    let scale = min(geo.size.width / image.size.width, geo.size.height / image.size.height)
                    let w = image.size.width * scale, h = image.size.height * scale
                    ZStack(alignment: .topLeading) {
                        Image(nsImage: image).resizable().frame(width: w, height: h)
                        if let r = location.blockRegion {
                            Rectangle().strokeBorder(Palette.coral, lineWidth: 3).background(Palette.coral.opacity(0.08))
                                .frame(width: r.w * w, height: r.h * h).offset(x: r.x * w, y: r.y * h)
                        }
                    }
                    .frame(width: w, height: h)
                    .background(Color.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .environment(\.layoutDirection, .leftToRight)
                }
                Text(s("reader.sourceFrom", s.isolate(location.document.originalFilename))).nFont(.caption).foregroundStyle(Palette.textSecondary)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                if let location, let url = model.dataURL(location.document.storedPath) {
                    Button(s("reader.openOriginal")) { NSWorkspace.shared.open(url) }.buttonStyle(ClaySecondaryButtonStyle())
                }
                Spacer()
                Button(s("common.ok")) { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(ClayButtonStyle())
            }
        }
        .padding(Metrics.xl)
        .frame(width: 760, height: 620)
        .background(Palette.background)
        .task(id: index) { await load() }
    }

    private func load() async {
        guard refs.indices.contains(index), let db = model.database else { return }
        image = nil
        guard let loc = try? LessonContentRepository(db).source(for: refs[index]) else { return }
        location = loc
        guard let tile = model.dataURL(loc.segment.renderPath), let original = model.dataURL(loc.document.storedPath),
              let format = FileFormat(rawValue: loc.document.format) else { return }
        // Tiles are cleaned up after approval: re-render on demand from the read-only original.
        if !FileManager.default.fileExists(atPath: tile.path) {
            let segment = loc.segment
            try? await Task.detached {
                try IngestService.renderSegment(original: original, format: format, pageIndex: segment.pageIndex, rect: segment.rect, to: tile)
            }.value
        }
        image = NSImage(contentsOf: tile)
    }
}

struct NoteSheet: View {
    let lessonId: String
    let noteId: String?
    let anchor: String?
    let initial: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.strings) private var s
    @State private var text = ""
    @State private var error: String?
    @State private var confirmDelete = false

    var body: some View {
        FormChrome(title: s(noteId == nil ? "reader.addNote" : "reader.editNote"), error: error,
                   destructiveTitle: noteId == nil ? nil : s("common.delete"), onDestructive: { confirmDelete = true }, onSave: save) {
            TextEditor(text: $text).nFont(.body).frame(minHeight: 140)
                .scrollContentBackground(.hidden).padding(6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Palette.surface))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.stroke))
            Text(s("reader.noteHelp")).nFont(.caption).foregroundStyle(Palette.textSecondary)
        }
        .frame(width: 520).background(Palette.background)
        .onAppear { text = initial }
        .confirmationDialog(s("reader.deleteNote"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(s("common.delete"), role: .destructive) {
                if let noteId { try? LessonContentRepository(model.database!).deleteNote(noteId) }
                dismiss()
            }
        }
    }

    private func save() {
        do {
            try LessonContentRepository(model.database!).saveNote(id: noteId, lessonId: lessonId, anchorBlockId: anchor, body: text)
            dismiss()
        } catch { self.error = s("validation.emptyName") }
    }
}

/// Correct a lecture block (layer 1). Saving creates a new version; the source link is kept.
struct BlockEditSheet: View {
    let lessonId: String
    let block: LectureBlock
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.strings) private var s
    @State private var text = ""
    @State private var latex = ""
    @State private var error: String?

    var body: some View {
        FormChrome(title: s("reader.editBlock"), error: error, onSave: save) {
            TextEditor(text: $text).nFont(.body).frame(minHeight: 120)
                .environment(\.layoutDirection, PersianText.containsArabicScript(block.text) ? .rightToLeft : .leftToRight)
                .scrollContentBackground(.hidden).padding(6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Palette.surface))
            if block.latex != nil || block.type == .formula {
                FieldLabel(text: "LaTeX")
                TextField("LaTeX", text: $latex).font(.system(.body, design: .monospaced)).textFieldStyle(.roundedBorder)
                    .environment(\.layoutDirection, .leftToRight)
                if !latex.isEmpty { MathView(latex: latex) }
            }
            Text(s("reader.editHelp")).nFont(.caption).foregroundStyle(Palette.textSecondary)
        }
        .frame(width: 560).background(Palette.background)
        .onAppear { text = block.text; latex = block.latex ?? "" }
    }

    private func save() {
        var b = block
        b.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        b.latex = latex.trimmingCharacters(in: .whitespaces).isEmpty ? nil : latex
        do { try LessonContentRepository(model.database!).updateLectureBlock(lessonId: lessonId, b); dismiss() }
        catch { self.error = s("error.saveFailed") }
    }
}

/// Edit or remove one of CORTANA's additions (layer 2).
struct EnrichmentSheet: View {
    let lessonId: String
    let block: EnrichmentBlock
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.strings) private var s
    @State private var text = ""

    var body: some View {
        FormChrome(title: s("reader.enrichmentTitle"), error: nil, destructiveTitle: s("reader.removeEnrichment"),
                   onDestructive: { update(nil) }, onSave: { update(text) }) {
            TextEditor(text: $text).nFont(.body).frame(minHeight: 100)
                .environment(\.layoutDirection, PersianText.containsArabicScript(block.text) ? .rightToLeft : .leftToRight)
                .scrollContentBackground(.hidden).padding(6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Palette.surface))
            Text(s("reader.enrichmentHelp")).nFont(.caption).foregroundStyle(Palette.textSecondary)
        }
        .frame(width: 520).background(Palette.background)
        .onAppear { text = block.text }
    }

    private func update(_ value: String?) {
        try? LessonContentRepository(model.database!).updateEnrichment(lessonId: lessonId, blockId: block.id, text: value)
        dismiss()
    }
}

/// Every version of a lesson; restore any of them (restoring adds a new version, nothing is deleted).
struct VersionsSheet: View {
    let lessonId: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.strings) private var s
    @State private var versions: [LessonVersion] = []
    @State private var selected: String?
    @State private var confirmRestore = false

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.m) {
            Text(s("reader.versionsTitle")).nFont(.title)
            HStack(alignment: .top, spacing: Metrics.l) {
                List(versions, selection: $selected) { v in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s("reader.versionLine", s.number(v.number), s("author.\(v.createdBy.rawValue)"))).nFont(.headline)
                        Text(s.date(v.createdAt)).nFont(.caption).foregroundStyle(Palette.textSecondary)
                        if v.id == versions.first?.id { Text(s("reader.current")).nFont(.caption).foregroundStyle(Palette.tealLip) }
                    }
                    .tag(v.id)
                }
                .frame(width: 240)
                diffView
            }
            HStack {
                Spacer()
                Button(s("common.cancel")) { dismiss() }.buttonStyle(ClaySecondaryButtonStyle())
                Button(s("reader.restore")) { confirmRestore = true }
                    .buttonStyle(ClayButtonStyle())
                    .disabled(selected == nil || selected == versions.first?.id)
            }
        }
        .padding(Metrics.xl)
        .frame(width: 820, height: 560)
        .background(Palette.background)
        .onAppear { versions = (try? LessonContentRepository(model.database!).versions(lessonId)) ?? []; selected = versions.dropFirst().first?.id }
        .confirmationDialog(s("reader.restoreConfirm"), isPresented: $confirmRestore, titleVisibility: .visible) {
            Button(s("reader.restore")) {
                if let selected { _ = try? LessonContentRepository(model.database!).restore(selected) }
                dismiss()
            }
        } message: { Text(s("reader.restoreBody")) }
    }

    @ViewBuilder private var diffView: some View {
        if let current = versions.first, let other = versions.first(where: { $0.id == selected }), other.id != current.id {
            let now = current.lecture.blocks.map(\.text), then = other.lecture.blocks.map(\.text)
            let removed = then.filter { !now.contains($0) }, added = now.filter { !then.contains($0) }
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.s) {
                    Text(s("reader.diffSummary", s.number(other.number), s.number(added.count), s.number(removed.count),
                           s.number(current.enrichment.blocks.count - other.enrichment.blocks.count)))
                        .nFont(.callout).foregroundStyle(Palette.textSecondary)
                    ForEach(Array(removed.prefix(12).enumerated()), id: \.offset) { _, t in diffLine(t, added: false) }
                    ForEach(Array(added.prefix(12).enumerated()), id: \.offset) { _, t in diffLine(t, added: true) }
                }
            }
        } else {
            Text(s("reader.pickVersion")).nFont(.callout).foregroundStyle(Palette.textSecondary).frame(maxWidth: .infinity)
        }
    }

    private func diffLine(_ text: String, added: Bool) -> some View {
        HStack(alignment: .top) {
            Text(added ? "+" : "−").font(.system(.body, design: .monospaced)).foregroundStyle(added ? Palette.tealLip : Palette.coral)
            Text(text).nFont(.callout).lineLimit(3)
                .environment(\.layoutDirection, PersianText.containsArabicScript(text) ? .rightToLeft : .leftToRight)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 8).fill((added ? Palette.teal : Palette.coral).opacity(0.08)))
    }
}

struct ReaderPrefsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: Metrics.m) {
            Text(s("reader.prefs")).nFont(.headline)
            Stepper(value: $model.readerPreferences.fontSize, in: 14...28, step: 1) {
                Text(s("reader.fontSize", s.number(Int(model.readerPreferences.fontSize)))).nFont(.callout)
            }
            VStack(alignment: .leading) {
                Text(s("reader.lineHeight")).nFont(.callout)
                Slider(value: $model.readerPreferences.lineHeight, in: 1.4...2.4, step: 0.1)
            }
            Picker(s("reader.theme"), selection: $model.readerPreferences.theme) {
                Text(s("settings.appearance.system")).tag(ReaderPreferences.Theme.auto)
                Text(s("settings.appearance.light")).tag(ReaderPreferences.Theme.light)
                Text(s("reader.sepia")).tag(ReaderPreferences.Theme.sepia)
                Text(s("settings.appearance.dark")).tag(ReaderPreferences.Theme.dark)
            }
            Toggle(s("reader.wide"), isOn: $model.readerPreferences.wideColumn)
            Toggle(s("reader.showCortana"), isOn: $model.readerPreferences.showEnrichment)
        }
        .frame(width: 280)
    }
}
