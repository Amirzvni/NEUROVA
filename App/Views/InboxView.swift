import NeurovaDomain
import NeurovaStore
import SwiftUI
import UniformTypeIdentifiers

/// Where imported notes arrive. Drop files, pick them, or paste text; CORTANA takes it from there.
struct InboxView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var dropTargeted = false
    @State private var showPaste = false
    @State private var destinationFor: ImportSummary?
    @State private var confirmDiscard: ImportSummary?
    /// Several files picked or dropped together: ask whether they are one session.
    @State private var session: SessionFiles?
    struct SessionFiles: Identifiable { let id = UUID(); let urls: [URL] }

    static let types: [UTType] = [.pdf, .png, .jpeg, .heic, .plainText]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.xl) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(s("nav.inbox")).nFont(.display).foregroundStyle(Palette.textPrimary)
                        Text(s("inbox.subtitle")).nFont(.callout).foregroundStyle(Palette.textSecondary)
                    }
                    Spacer()
                    Button { showPaste = true } label: { Label(s("inbox.paste"), systemImage: "doc.on.clipboard") }
                        .buttonStyle(ClaySecondaryButtonStyle())
                    Button { pickFiles() } label: { Label(s("inbox.import"), systemImage: "square.and.arrow.down") }
                        .buttonStyle(ClayButtonStyle())
                }
                dropZone
                if !model.isOnShift, model.inbox.contains(where: { $0.item.status.isActive || $0.item.status == .waitingForAI }) {
                    HStack(spacing: Metrics.m) {
                        MascotView(mood: .sleepy).frame(width: 44, height: 44)
                        Text(s("inbox.offShift")).nFont(.body).foregroundStyle(Palette.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        ShiftButton(compact: true)
                    }
                    .clayCard(tint: Palette.sun)
                }
                ForEach(model.inbox) { row in
                    ImportCard(row: row, onDestination: { destinationFor = row }, onDiscard: { confirmDiscard = row })
                }
            }
            .padding(Metrics.xxl)
            .frame(maxWidth: 980)
            .frame(maxWidth: .infinity)
        }
        .background(Palette.background)
        .sheet(isPresented: $showPaste) { PasteTextSheet().environment(model).environment(\.strings, s) }
        .sheet(item: $destinationFor) { row in DestinationSheet(row: row).environment(model).environment(\.strings, s) }
        .sheet(item: $session) { batch in
            SessionImportSheet(urls: batch.urls).environment(model).environment(\.strings, s)
                .environment(\.layoutDirection, s.language.isRightToLeft ? .rightToLeft : .leftToRight)
        }
        .confirmationDialog(confirmDiscard.map { s("inbox.discardTitle", s.isolate($0.item.displayName)) } ?? "",
                            isPresented: Binding(get: { confirmDiscard != nil }, set: { if !$0 { confirmDiscard = nil } }),
                            titleVisibility: .visible, presenting: confirmDiscard) { row in
            Button(s("inbox.discard"), role: .destructive) { model.discardImport(row.id) }
        } message: { _ in Text(s("inbox.discardBody")) }
    }

    private var dropZone: some View {
        HStack(spacing: Metrics.xl) {
            MascotView(mood: dropTargeted ? .happy : .idle).frame(width: 96, height: 96)
            VStack(alignment: .leading, spacing: 6) {
                Text(s(dropTargeted ? "inbox.dropNow" : "inbox.dropTitle")).nFont(.title).foregroundStyle(Palette.textPrimary)
                Text(s("inbox.dropBody")).nFont(.callout).foregroundStyle(Palette.textSecondary)
            }
            Spacer()
        }
        .padding(Metrics.xl)
        .background {
            RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                .fill(dropTargeted ? Palette.primary.opacity(0.12) : Palette.surface.opacity(0.5))
            RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                .strokeBorder(Palette.primary.opacity(dropTargeted ? 0.9 : 0.4), style: StrokeStyle(lineWidth: 2.5, dash: [9, 7]))
        }
        .animation(Motion.pop, value: dropTargeted)
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            Task { @MainActor in
                var urls: [URL] = []
                for p in providers {
                    if let url = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier) as? URL { urls.append(url) }
                    else if let data = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier) as? Data,
                            let url = URL(dataRepresentation: data, relativeTo: nil) { urls.append(url) }
                }
                take(urls)
            }
            return true
        }
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = Self.types
        if panel.runModal() == .OK { take(panel.urls) }
    }

    private func take(_ urls: [URL]) {
        let files = urls.filter { !$0.hasDirectoryPath }
        if files.count > 1 { session = SessionFiles(urls: files) } else { model.importFiles(files) }
    }
}

struct ImportCard: View {
    let row: ImportSummary
    var onDestination: () -> Void
    var onDiscard: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let item = row.item
        HStack(alignment: .top, spacing: Metrics.l) {
            thumbnail
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(s.isolate(item.displayName)).nFont(.headline).foregroundStyle(Palette.textPrimary).lineLimit(1)
                    Spacer()
                    StatusPill(text: s("import.status.\(item.status.rawValue)"), kind: pillKind)
                }
                if row.segmentCount > 0, [.transcribing, .waitingForAI].contains(item.status) {
                    ProgressView(value: Double(row.transcribedSegments), total: Double(max(1, row.segmentCount)))
                        .tint(Palette.primary)
                    Text(s("import.progress", s.number(row.transcribedSegments), s.number(row.segmentCount)))
                        .nFont(.caption).foregroundStyle(Palette.textSecondary)
                } else if item.status.isActive {
                    ProgressView().controlSize(.small)
                }
                detailText
                actions
            }
        }
        .clayCard(padding: Metrics.l)
        .contextMenu {
            if !item.status.isClosed { Button(s("inbox.discard"), role: .destructive, action: onDiscard) }
        }
    }

    private var pillKind: StatusPill.Kind {
        switch row.item.status {
        case .approved: .good
        case .failed: .bad
        case .duplicate, .awaitingDestination, .awaitingReview, .waitingForAI: .warning
        default: .neutral
        }
    }

    @ViewBuilder private var thumbnail: some View {
        Group {
            if let url = model.dataURL(row.thumbnailPath), let img = NSImage(contentsOf: url) {
                Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: row.item.pastedText != nil || row.segmentCount == 1 && row.thumbnailPath == nil ? "text.alignleft" : "doc.richtext")
                    .font(.system(size: 26)).foregroundStyle(Palette.primary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Palette.primary.opacity(0.1))
            }
        }
        .frame(width: 72, height: 90)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.stroke))
    }

    @ViewBuilder private var detailText: some View {
        let item = row.item
        if let error = item.error, [.failed, .waitingForAI].contains(item.status) {
            Text(error).nFont(.callout).foregroundStyle(item.status == .failed ? Palette.coral : Palette.textSecondary)
        }
        if item.status == .duplicate {
            Text(s("import.duplicate")).nFont(.callout).foregroundStyle(Palette.textSecondary)
        }
        if !item.nearDuplicates.isEmpty, !item.status.isClosed {
            Label(s("import.nearDuplicate", item.nearDuplicates.map(\.displayName).joined(separator: s("list.separator"))),
                  systemImage: "square.on.square").nFont(.callout).foregroundStyle(Palette.sunLip)
        }
        if item.status == .awaitingDestination, let sug = item.suggestion {
            Text(s("import.suggestion", sug.title, sug.reason)).nFont(.callout).foregroundStyle(Palette.textSecondary).lineLimit(3)
        }
        if item.status == .awaitingReview {
            Text(row.openFlags == 0 ? s("import.reviewClean") : s("import.reviewFlags", s.number(row.openFlags)))
                .nFont(.callout).foregroundStyle(Palette.textSecondary)
        }
        if row.segmentCount > 1, [.awaitingDestination, .routing].contains(item.status) {
            Text(s("import.estimate", s.number(row.segmentCount))).nFont(.caption).foregroundStyle(Palette.textSecondary)
        }
    }

    @ViewBuilder private var actions: some View {
        let item = row.item
        HStack(spacing: Metrics.s) {
            switch item.status {
            case .duplicate:
                Button(s("import.keepAnyway")) { model.resolveDuplicate(item.id, keep: true) }.buttonStyle(ClayButtonStyle())
                Button(s("inbox.discard")) { model.resolveDuplicate(item.id, keep: false) }.buttonStyle(ClaySecondaryButtonStyle())
            case .awaitingDestination:
                Button(s("import.chooseDestination"), action: onDestination).buttonStyle(ClayButtonStyle())
            case .waitingForAI:
                if item.destination == nil { Button(s("import.chooseDestination"), action: onDestination).buttonStyle(ClayButtonStyle()) }
                Button(s("import.retryNow")) { model.retryAINow() }.buttonStyle(ClaySecondaryButtonStyle())
            case .awaitingReview:
                Button(s("import.review")) { model.route = .review(item.id) }.buttonStyle(ClayButtonStyle())
            case .failed:
                Button(s("import.retry")) { model.retryImport(item.id) }.buttonStyle(ClayButtonStyle())
                Button(s("inbox.discard"), action: onDiscard).buttonStyle(ClaySecondaryButtonStyle())
            case .approved:
                if let lesson = item.lessonId {
                    Button(s("import.openLesson")) { model.openLesson(lesson) }.buttonStyle(ClaySecondaryButtonStyle())
                }
            default:
                EmptyView()
            }
        }
        .padding(.top, 2)
    }
}

struct PasteTextSheet: View {
    /// When set, the text goes straight into this lesson.
    var lessonId: String? = nil
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.strings) private var s
    @State private var title = ""
    @State private var text = ""
    @State private var error: String?

    var body: some View {
        FormChrome(title: s("inbox.paste"), error: error, onSave: {
            error = model.importText(text, title: title, intoLesson: lessonId)
            if error == nil { dismiss() }
        }) {
            FieldLabel(text: s("field.title"))
            TextField(s("inbox.pastedTitle"), text: $title).textFieldStyle(.roundedBorder).nFont(.body)
            FieldLabel(text: s("inbox.pasteText"))
            TextEditor(text: $text).nFont(.body).frame(minHeight: 220)
                .scrollContentBackground(.hidden).padding(6)
                .background(RoundedRectangle(cornerRadius: 8).fill(Palette.surface))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.stroke))
        }
        .frame(width: 560)
        .background(Palette.background)
    }
}
