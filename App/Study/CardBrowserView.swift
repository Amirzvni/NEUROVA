import NeurovaDomain
import NeurovaLearning
import NeurovaStore
import SwiftUI

/// All cards of a subject: edit, suspend, delete (confirmed), and see where each came from.
struct CardBrowserView: View {
    let subjectId: String

    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.dismiss) private var dismiss
    @State private var cards: [StudyCard] = []
    @State private var missing: Set<String> = []
    @State private var search = ""
    @State private var editing: StudyCard?
    @State private var deleting: StudyCard?

    private var filtered: [StudyCard] {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return cards }
        let key = PersianText.searchKey(q)
        return cards.filter { PersianText.searchKey($0.front + " " + $0.back + " " + ($0.topic ?? "")).contains(key) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Metrics.m) {
                Text(s("cards.title", s.number(cards.count))).nFont(.title)
                Spacer()
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Palette.textSecondary)
                    TextField(s("cards.search"), text: $search).textFieldStyle(.plain).frame(width: 180)
                }
                .padding(6).background(RoundedRectangle(cornerRadius: 8).fill(Palette.surface))
                Button(s("common.done")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(Metrics.l)
            Divider()
            if cards.isEmpty {
                ScrollView { EmptyState(mood: .thinking, title: s("cards.empty.title"), message: s("cards.empty.body")).padding(Metrics.xl) }
                Spacer()
            } else {
                List {
                    ForEach(filtered) { card in row(card) }
                }
                .listStyle(.inset)
            }
        }
        .frame(minWidth: 640, idealWidth: 760, minHeight: 520, idealHeight: 640)
        .task { await observe() }
        .sheet(item: $editing) { card in
            CardEditor(card: card).environment(model).environment(\.strings, s)
                .environment(\.layoutDirection, s.language.isRightToLeft ? .rightToLeft : .leftToRight)
        }
        .confirmationDialog(s("cards.delete.confirm"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { card in
            Button(s("cards.delete"), role: .destructive) {
                do { try model.learning?.deleteCard(card.id) } catch { model.alertMessage = s("error.saveFailed") }
            }
            Button(s("common.cancel"), role: .cancel) {}
        } message: { _ in Text(s("cards.delete.body")) }
    }

    private func row(_ card: StudyCard) -> some View {
        HStack(alignment: .top, spacing: Metrics.m) {
            VStack(alignment: .leading, spacing: 4) {
                RichText(text: card.front, size: 15, weight: .semibold)
                RichText(text: card.back, size: 14)
                HStack(spacing: 6) {
                    Text(s("chat.citeLesson", s.number(card.lessonNumber))).nFont(.caption)
                    if let t = card.topic { Text("· \(s.isolate(t))").nFont(.caption) }
                    Text("· " + state(card)).nFont(.caption)
                    if card.suspended { Text("· " + s("cards.suspended")).nFont(.caption).foregroundStyle(Palette.sun) }
                    if missing.contains(card.id) {
                        Label(s("cards.sourceChanged"), systemImage: "exclamationmark.triangle.fill").nFont(.caption).foregroundStyle(Palette.coral)
                            .help(s("cards.sourceChanged.help"))
                    }
                }
                .foregroundStyle(Palette.textSecondary)
            }
            Spacer()
            Menu {
                Button(s("common.edit")) { editing = card }
                Button(s("review.source")) { model.openSource(card.source) }
                Button(card.suspended ? s("cards.unsuspend") : s("cards.suspend")) {
                    do { try model.learning?.setSuspended(card.id, !card.suspended) } catch { model.alertMessage = s("error.saveFailed") }
                }
                Divider()
                Button(s("cards.delete"), role: .destructive) { deleting = card }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).fixedSize().accessibilityLabel(s("common.more"))
        }
        .padding(.vertical, 4)
    }

    private func state(_ c: StudyCard) -> String {
        if c.isNew { return s("cards.state.new") }
        if c.isMature { return s("cards.state.mature") }
        if c.memory.due <= .now { return s("cards.state.due") }
        return s("cards.state.next", model.intervalText(from: .now, to: c.memory.due))
    }

    private func observe() async {
        guard let learning = model.learning else { return }
        missing = (try? learning.cardsWithMissingSource(subjectId: subjectId)) ?? []
        do { for try await list in learning.observeCards(subjectId: subjectId) { cards = list } } catch {}
    }
}

private struct CardEditor: View {
    let card: StudyCard
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.dismiss) private var dismiss
    @State private var front = ""
    @State private var back = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.m) {
            Text(s("cards.edit")).nFont(.title)
            Text(s("cards.front")).nFont(.headline)
            TextEditor(text: $front).font(.body).frame(height: 80).overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.stroke))
            Text(s("cards.back")).nFont(.headline)
            TextEditor(text: $back).font(.body).frame(height: 100).overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.stroke))
            Text(s("cards.mathHint")).nFont(.caption).foregroundStyle(Palette.textSecondary)
            if let error { Text(error).nFont(.callout).foregroundStyle(Palette.coral) }
            HStack {
                Spacer()
                Button(s("common.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(s("common.save")) {
                    do { try model.learning?.editCard(card.id, front: front, back: back); dismiss() }
                    catch LearningError.emptyCard { error = s("cards.empty") }
                    catch { self.error = s("error.saveFailed") }
                }
                .buttonStyle(ClayButtonStyle()).keyboardShortcut(.defaultAction)
            }
        }
        .padding(Metrics.xl).frame(width: 520)
        .onAppear { front = card.front; back = card.back }
    }
}
