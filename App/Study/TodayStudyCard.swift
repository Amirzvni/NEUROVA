import NeurovaLearning
import NeurovaStore
import SwiftUI

/// Dashboard: cards due across everything, the study streak, and progress per learning space.
struct TodayStudyCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var due = 0
    @State private var overall = ProgressStats()
    @State private var perCampus: [(id: String, name: String, stats: ProgressStats)] = []

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.l) {
            HStack(spacing: Metrics.l) {
                IconBadge(systemName: "flame.fill", fill: Palette.coral, lip: Palette.coralLip, size: 54)
                VStack(alignment: .leading, spacing: 2) {
                    Text(due > 0 ? s("today.due", s.number(due)) : s("today.clear")).nFont(.title).foregroundStyle(Palette.textPrimary)
                    Text(overall.streakDays > 0 ? s("today.streak", s.number(overall.streakDays)) : s("today.noStreak"))
                        .nFont(.callout).foregroundStyle(Palette.textSecondary)
                }
                Spacer()
                Button { model.studyRoute = .review(subjectIds: nil, title: s("today.everything")) } label: {
                    Label(s("study.review"), systemImage: "play.fill")
                }
                .buttonStyle(ClayButtonStyle(fill: Palette.violet, lip: Palette.violetLip))
                .disabled(due == 0)
            }
            if overall.cards > 0 || overall.lessonsRead > 0 {
                ActivityStrip(daily: overall.daily)
                ForEach(perCampus, id: \.id) { c in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(c.name).nFont(.headline).foregroundStyle(Palette.textPrimary)
                        ProgressCard(stats: c.stats, compact: true)
                    }
                }
            }
        }
        .clayCard()
        .task(id: model.library.campuses.map(\.id)) { refresh() }
        .onChange(of: model.studyRoute) { _, new in if new == nil { refresh() } }
    }

    private func refresh() {
        guard let learning = model.learning else { return }
        due = (try? learning.dueCount(subjectIds: nil, newLimit: AppModel.newCardsPerSession)) ?? 0
        overall = (try? learning.progress(subjectIds: model.allSubjectIds, now: .now, calendar: s.calendar)) ?? ProgressStats()
        perCampus = model.library.campuses.compactMap { node in
            let ids = node.terms.flatMap(\.subjects).map(\.id)
            guard let p = try? learning.progress(subjectIds: ids, now: .now, calendar: s.calendar), p.cards > 0 || p.lessonsRead > 0 else { return nil }
            return (node.id, node.campus.name, p)
        }
    }
}
