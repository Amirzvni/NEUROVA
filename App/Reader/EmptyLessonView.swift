import NeurovaDomain
import NeurovaStore
import SwiftUI
import UniformTypeIdentifiers

/// A lesson with no notes yet: import a PDF/photo or paste text straight into it (or drop files here).
/// Shows the imports already on their way into this lesson.
struct EmptyLessonView: View {
    let lessonId: String
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var showPaste = false
    @State private var dropTargeted = false

    var body: some View {
        let pending = model.pendingImports(forLesson: lessonId)
        VStack(alignment: .leading, spacing: Metrics.l) {
            HStack(alignment: .top, spacing: Metrics.xl) {
                // Still (not animated): this screen sits inside the navigation stack, and per-frame updates here are wasteful.
                MascotView(mood: pending.isEmpty ? .sleepy : .thinking, animated: false).frame(width: 110, height: 110)
                VStack(alignment: .leading, spacing: Metrics.s) {
                    Text(pending.isEmpty ? s("lesson.empty.title") : s("lesson.importing.title")).nFont(.title).foregroundStyle(Palette.textPrimary)
                    Text(pending.isEmpty ? s("lesson.empty.body") : s("lesson.importing.body")).nFont(.body).foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: Metrics.m) {
                        Button { pickFiles() } label: { Label(s("lesson.import"), systemImage: "square.and.arrow.down") }
                            .buttonStyle(ClayButtonStyle())
                        Button { showPaste = true } label: { Label(s("inbox.paste"), systemImage: "doc.on.clipboard") }
                            .buttonStyle(ClaySecondaryButtonStyle())
                    }
                    .padding(.top, Metrics.s)
                    if !model.isOnShift {
                        HStack(spacing: Metrics.s) {
                            Label(s("lesson.offShift"), systemImage: "moon.zzz.fill").nFont(.callout).foregroundStyle(Palette.textSecondary)
                            ShiftButton(compact: true)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            ForEach(pending) { row in pendingRow(row) }
        }
        .padding(Metrics.xl)
        .background(
            RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                .strokeBorder(dropTargeted ? Palette.primary : Palette.stroke, style: StrokeStyle(lineWidth: 2, dash: [7, 6]))
        )
        .padding(Metrics.xxl)
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            Task {
                var urls: [URL] = []
                for p in providers {
                    if let url = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier) as? URL { urls.append(url) }
                    else if let data = try? await p.loadItem(forTypeIdentifier: UTType.fileURL.identifier) as? Data,
                            let url = URL(dataRepresentation: data, relativeTo: nil) { urls.append(url) }
                }
                if !urls.isEmpty { model.importFiles(urls, intoLesson: lessonId) }
            }
            return true
        }
        .sheet(isPresented: $showPaste) {
            PasteTextSheet(lessonId: lessonId).environment(model).environment(\.strings, s)
                .environment(\.layoutDirection, s.language.isRightToLeft ? .rightToLeft : .leftToRight)
        }
    }

    private func pendingRow(_ row: ImportSummary) -> some View {
        let needsYou = row.item.status.needsAttention
        return HStack(spacing: Metrics.m) {
            Image(systemName: needsYou ? "exclamationmark.circle.fill" : "doc.text.fill")
                .foregroundStyle(needsYou ? Palette.sun : Palette.primary)
            VStack(alignment: .leading, spacing: 2) {
                Text(s.isolate(row.item.displayName)).nFont(.headline).foregroundStyle(Palette.textPrimary).lineLimit(1)
                Text(s("import.status.\(row.item.status.rawValue)")).nFont(.caption).foregroundStyle(Palette.textSecondary)
            }
            Spacer()
            if row.segmentCount > 0, [.transcribing, .waitingForAI].contains(row.item.status) {
                ProgressView(value: Double(row.transcribedSegments), total: Double(max(1, row.segmentCount)))
                    .tint(Palette.primary).frame(width: 120)
            }
            if row.item.status == .awaitingReview {
                Button(s("lesson.reviewNow")) { model.route = .review(row.id) }.buttonStyle(ClayButtonStyle())
            } else if needsYou {
                Button(s("overview.open")) { model.route = .inbox }.buttonStyle(ClaySecondaryButtonStyle())
            }
        }
        .padding(Metrics.m)
        .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Palette.surface))
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = InboxView.types
        if panel.runModal() == .OK { model.importFiles(panel.urls, intoLesson: lessonId) }
    }
}
