import NeurovaDomain
import NeurovaLearning
import NeurovaStore
import SwiftUI

/// A review session. Looking at a card changes nothing; only a rating is saved (with its review log entry).
struct ReviewSessionView: View {
    let subjectIds: [String]?
    let title: String

    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.dismiss) private var dismiss
    @State private var queue: [StudyCard] = []
    @State private var revealed = false
    @State private var shownAt = Date()
    @State private var loaded = false
    @State private var reviewed = 0
    @State private var forgotten = 0

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Group {
                if !loaded {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let card = queue.first {
                    cardView(card)
                } else {
                    finished
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 640, idealWidth: 760, minHeight: 560, idealHeight: 640)
        .background(Palette.background)
        .task { load() }
    }

    private func load() {
        queue = (try? model.learning?.dueCards(subjectIds: subjectIds, now: .now, newLimit: AppModel.newCardsPerSession)) ?? []
        loaded = true
        shownAt = .now
    }

    private var header: some View {
        HStack(spacing: Metrics.m) {
            IconBadge(systemName: "rectangle.stack.fill", fill: Palette.violet, lip: Palette.violetLip, size: 34)
            VStack(alignment: .leading, spacing: 0) {
                Text(s("review.title")).nFont(.headline).foregroundStyle(Palette.textPrimary)
                Text(title).nFont(.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
            }
            Spacer()
            if loaded, !queue.isEmpty {
                Text(s("review.left", s.number(queue.count))).nFont(.callout).foregroundStyle(Palette.textSecondary)
                    .accessibilityLabel(s("review.left", s.number(queue.count)))
            }
            Button(s("common.done")) { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding(Metrics.l)
    }

    private func cardView(_ card: StudyCard) -> some View {
        VStack(spacing: Metrics.l) {
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.l) {
                    HStack {
                        Label(s("chat.citeLesson", s.number(card.lessonNumber)) + (card.topic.map { " · \($0)" } ?? ""), systemImage: "book.closed")
                            .nFont(.caption).foregroundStyle(Palette.textSecondary)
                        Spacer()
                        if card.isNew { Text(s("review.new")).nFont(.caption).foregroundStyle(Palette.teal) }
                    }
                    RichText(text: card.front, size: 22, weight: .semibold)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if revealed {
                        Divider()
                        RichText(text: card.back, size: 19)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button { model.openSource(card.source) } label: {
                            Label(s("review.source"), systemImage: "doc.text.magnifyingglass")
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .padding(Metrics.xl)
                .frame(maxWidth: 640)
                .clayCard()
                .padding(Metrics.xl)
                .frame(maxWidth: .infinity)
            }
            if revealed { ratingButtons(card) } else {
                Button { revealed = true } label: { Text(s("review.show")).frame(minWidth: 220) }
                    .buttonStyle(ClayButtonStyle())
                    .keyboardShortcut(.space, modifiers: [])
                    .padding(.bottom, Metrics.xl)
            }
        }
        .id(card.id)
    }

    private func ratingButtons(_ card: StudyCard) -> some View {
        let now = Date()
        let preview = model.fsrs.preview(card.memory, at: now)
        let items: [(Rating, String, Color, Color, KeyEquivalent)] = [
            (.again, s("rating.again"), Palette.coral, Palette.coralLip, "1"), (.hard, s("rating.hard"), Palette.sun, Palette.sunLip, "2"),
            (.good, s("rating.good"), Palette.teal, Palette.tealLip, "3"), (.easy, s("rating.easy"), Palette.primary, Palette.primaryLip, "4"),
        ]
        return HStack(spacing: Metrics.m) {
            ForEach(items, id: \.0) { rating, label, color, lip, key in
                Button { rate(card, rating) } label: {
                    VStack(spacing: 2) {
                        Text(label).nFont(.headline)
                        Text(preview[rating].map { model.intervalText(from: now, to: $0.due) } ?? "").nFont(.caption).opacity(0.85)
                    }
                    .frame(minWidth: 96)
                }
                .buttonStyle(ClayButtonStyle(fill: color, lip: lip))
                .keyboardShortcut(key, modifiers: [])
                .accessibilityHint(preview[rating].map { model.intervalText(from: now, to: $0.due) } ?? "")
            }
        }
        .padding(.bottom, Metrics.xl)
    }

    private func rate(_ card: StudyCard, _ rating: Rating) {
        let ms = Int(Date().timeIntervalSince(shownAt) * 1000)
        guard let updated = model.rate(card, rating, durationMs: min(ms, 600_000)) else { return }
        reviewed += 1
        if rating == .again { forgotten += 1 }
        queue.removeFirst()
        // Short learning steps come back in this session, after the other cards.
        if updated.memory.due.timeIntervalSinceNow < 20 * 60 { queue.append(updated) }
        revealed = false
        shownAt = .now
    }

    private var finished: some View {
        VStack(spacing: Metrics.l) {
            MascotView(mood: .happy).frame(width: 120, height: 120)
            Text(reviewed == 0 ? s("review.nothing") : s("review.done")).nFont(.title).foregroundStyle(Palette.textPrimary)
            if reviewed > 0 {
                Text(s("review.summary", s.number(reviewed), s.number(forgotten))).nFont(.body).foregroundStyle(Palette.textSecondary)
            } else {
                Text(s("review.nothing.body")).nFont(.body).foregroundStyle(Palette.textSecondary).multilineTextAlignment(.center).frame(maxWidth: 380)
            }
            Button(s("common.done")) { dismiss() }.buttonStyle(ClayButtonStyle()).keyboardShortcut(.defaultAction)
        }
    }
}
