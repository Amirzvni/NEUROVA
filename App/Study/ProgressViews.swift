import NeurovaLearning
import SwiftUI

/// Progress numbers, all computed from real activity (reviews, quiz answers, lessons read to the end).
struct ProgressCard: View {
    let stats: ProgressStats
    var compact = false
    @Environment(\.strings) private var s

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.m) {
            HStack(spacing: Metrics.m) {
                stat("flame.fill", Palette.coral, s.number(stats.streakDays), s("progress.streak"))
                stat("book.fill", Palette.teal, "\(s.number(stats.lessonsRead))/\(s.number(stats.lessons))", s("progress.lessonsRead"))
                stat("rectangle.stack.fill", Palette.violet, s.number(stats.cardsMature), s("progress.mature", s.number(stats.cards)))
                stat("target", Palette.primary, percent(stats.retention30d), s("progress.retention"))
                if !compact { stat("checklist", Palette.sky, percent(stats.quizAccuracy30d), s("progress.quiz")) }
            }
            if !compact {
                ActivityStrip(daily: stats.daily)
                Text(s("progress.reviews", s.number(stats.reviews7d), s.number(stats.reviews30d)))
                    .nFont(.caption).foregroundStyle(Palette.textSecondary)
            }
        }
    }

    private func percent(_ v: Double?) -> String {
        v.map { s.number(Int(($0 * 100).rounded())) + (s.language.isRightToLeft ? "٪" : "%") } ?? "–"
    }

    private func stat(_ icon: String, _ color: Color, _ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: icon).foregroundStyle(color).font(.caption)
                Text(value).font(.system(size: 20, weight: .heavy, design: .rounded)).foregroundStyle(Palette.textPrimary)
            }
            Text(label).nFont(.caption).foregroundStyle(Palette.textSecondary).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Last 30 days of study activity, oldest first.
struct ActivityStrip: View {
    let daily: [Int]
    @Environment(\.strings) private var s

    var body: some View {
        let peak = max(1, daily.max() ?? 1)
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(Array(daily.enumerated()), id: \.offset) { _, n in
                RoundedRectangle(cornerRadius: 2)
                    .fill(n == 0 ? Palette.stroke : Palette.primary.opacity(0.35 + 0.65 * Double(n) / Double(peak)))
                    .frame(height: n == 0 ? 4 : 6 + 26 * CGFloat(n) / CGFloat(peak))
            }
        }
        .frame(height: 34, alignment: .bottom)
        .environment(\.layoutDirection, s.language.isRightToLeft ? .rightToLeft : .leftToRight)
        .accessibilityElement()
        .accessibilityLabel(s("progress.strip", s.number(daily.filter { $0 > 0 }.count)))
    }
}

/// Topics answered wrong most often lately, with the reason.
struct WeakTopicsView: View {
    let topics: [WeakTopic]
    @Environment(\.strings) private var s

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.s) {
            Text(s("weak.title")).nFont(.headline).foregroundStyle(Palette.textPrimary)
            if topics.isEmpty {
                Text(s("weak.none")).nFont(.callout).foregroundStyle(Palette.textSecondary)
            }
            ForEach(topics.prefix(5)) { t in
                HStack {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Palette.coral)
                    Text(s.isolate(t.topic)).nFont(.body).foregroundStyle(Palette.textPrimary)
                    Spacer()
                    Text(s("weak.reason", s.number(t.misses), s.number(t.attempts))).nFont(.caption).foregroundStyle(Palette.textSecondary)
                }
            }
        }
    }
}
