import NeurovaStore
import SwiftUI

struct TrashView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var items: [TrashedItem] = []
    @State private var pendingDelete: TrashedItem?
    @State private var confirmEmpty = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.xl) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(s("nav.trash")).nFont(.display).foregroundStyle(Palette.textPrimary)
                        Text(s("trash.explainer")).nFont(.callout).foregroundStyle(Palette.textSecondary)
                    }
                    Spacer()
                    if !items.isEmpty {
                        Button(s("trash.empty")) { confirmEmpty = true }
                            .buttonStyle(ClayButtonStyle(fill: Palette.coral, lip: Palette.coralLip))
                    }
                }
                if items.isEmpty {
                    EmptyState(mood: .sleepy, title: s("trash.emptyState.title"), message: s("trash.emptyState.body"))
                } else {
                    VStack(spacing: Metrics.m) {
                        ForEach(items) { item in row(item) }
                    }
                }
            }
            .padding(Metrics.xxl)
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        .background(Palette.background)
        .task { await observe() }
        .confirmationDialog(pendingDelete.map { s("trash.deleteForeverTitle", $0.name) } ?? "",
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible, presenting: pendingDelete) { item in
            Button(s("trash.deleteForever"), role: .destructive) { model.deleteForever(item); pendingDelete = nil }
        } message: { _ in
            Text(s("trash.deleteForeverBody"))
        }
        .confirmationDialog(s("trash.emptyConfirmTitle", s.number(items.count)), isPresented: $confirmEmpty, titleVisibility: .visible) {
            Button(s("trash.empty"), role: .destructive) { model.emptyTrash() }
        } message: {
            Text(s("trash.deleteForeverBody"))
        }
    }

    private func observe() async {
        guard let repo = model.libraryRepository else { return }
        do {
            for try await value in repo.observeTrash() { items = value }
        } catch {
            model.alertMessage = s("error.loadFailed")
        }
    }

    private func row(_ item: TrashedItem) -> some View {
        HStack(spacing: Metrics.l) {
            IconBadge(systemName: icon(item.kind), fill: Palette.textSecondary, lip: Palette.surfaceLip, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).nFont(.headline).foregroundStyle(Palette.textPrimary)
                Text([s("kind.\(item.kind.rawValue)"), s.path(item.pathComponents)].filter { !$0.isEmpty }.joined(separator: " · "))
                    .nFont(.callout).foregroundStyle(Palette.textSecondary).lineLimit(1)
                Text(s("trash.trashedAt", s.date(item.trashedAt))).nFont(.caption).foregroundStyle(Palette.textSecondary)
            }
            Spacer()
            Button(s("trash.restore")) { model.restore(item) }
                .buttonStyle(ClayButtonStyle(fill: Palette.teal, lip: Palette.tealLip))
            Button { pendingDelete = item } label: { Image(systemName: "trash") }
                .buttonStyle(ClaySecondaryButtonStyle())
                .accessibilityLabel(s("trash.deleteForever"))
        }
        .clayCard(padding: Metrics.l)
    }

    private func icon(_ kind: LibraryKind) -> String {
        switch kind {
        case .campus: "building.columns.fill"; case .term: "calendar"; case .subject: "book.closed.fill"; case .lesson: "doc.text.fill"
        }
    }
}
