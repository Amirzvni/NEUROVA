import NeurovaStore
import SwiftUI

struct DashboardView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let counts = model.library.counts
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.xl) {
                hero
                stats(counts)
                if counts.campuses == 0 {
                    EmptyState(title: s("dashboard.empty.title"), message: s("dashboard.empty.body"),
                               actionTitle: s("campus.new")) { model.presentNewCampus() }
                } else {
                    TodayStudyCard()
                    upcoming
                }
            }
            .padding(Metrics.xxl)
            .frame(maxWidth: 1000)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
    }

    private var greetingKey: String {
        switch Calendar.current.component(.hour, from: .now) {
        case 5..<12: "dashboard.greeting.morning"
        case 12..<18: "dashboard.greeting.afternoon"
        default: "dashboard.greeting.evening"
        }
    }

    private var hero: some View {
        HStack(spacing: Metrics.xl) {
            Mascot3DView()
                .frame(width: 190, height: 190)
            VStack(alignment: .leading, spacing: Metrics.s) {
                Text(s(greetingKey)).nFont(.display).foregroundStyle(Palette.textPrimary)
                Text(s("dashboard.subtitle")).nFont(.body).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                ClaudeStatusPill().padding(.top, Metrics.s)
                HStack(spacing: Metrics.m) {
                    ShiftStatusLine()
                    Button(s("dashboard.openCortana")) { model.route = .cortana }.buttonStyle(.borderless)
                }
            }
            Spacer(minLength: 0)
        }
        .clayCard(tint: Palette.primary)
    }

    private func stats(_ counts: HierarchyCounts) -> some View {
        let columns = [GridItem(.adaptive(minimum: 200), spacing: Metrics.l)]
        return LazyVGrid(columns: columns, spacing: Metrics.l) {
            StatTile(icon: "building.columns.fill", accent: "blue", value: s.number(counts.campuses), label: s("dashboard.stat.campuses"))
            StatTile(icon: "book.closed.fill", accent: "teal", value: s.number(counts.subjects), label: s("dashboard.stat.subjects"))
            StatTile(icon: "doc.text.fill", accent: "violet", value: s.number(counts.lessons), label: s("dashboard.stat.lessons"))
            ModelTile()
        }
    }

    private var upcoming: some View {
        VStack(alignment: .leading, spacing: Metrics.m) {
            Text(s("dashboard.upcoming")).nFont(.title).foregroundStyle(Palette.textPrimary)
            if model.library.upcoming.isEmpty {
                Text(s("dashboard.upcoming.none")).nFont(.callout).foregroundStyle(Palette.textSecondary)
            } else {
                ForEach(model.library.upcoming.prefix(5)) { entry in
                    HStack(spacing: Metrics.m) {
                        IconBadge(systemName: "flag.checkered", fill: Palette.coral, lip: Palette.coralLip, size: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.item.title).nFont(.headline).foregroundStyle(Palette.textPrimary)
                            Text([entry.subjectName, entry.campusName].compactMap { $0 }.joined(separator: " · "))
                                .nFont(.callout).foregroundStyle(Palette.textSecondary)
                        }
                        Spacer()
                        Text(s.date(entry.item.dueAt)).nFont(.callout).foregroundStyle(Palette.textSecondary)
                        ExamCountdownChip(item: entry.item)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clayCard()
    }
}

struct StatTile: View {
    let icon: String
    let accent: String
    let value: String
    let label: String

    var body: some View {
        let colors = Palette.accent(named: accent)
        HStack(spacing: Metrics.l) {
            IconBadge(systemName: icon, fill: colors.fill, lip: colors.lip)
            VStack(alignment: .leading, spacing: 2) {
                Text(value).nFont(.title).foregroundStyle(Palette.textPrimary).contentTransition(.numericText())
                Text(label).nFont(.callout).foregroundStyle(Palette.textSecondary)
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 58)
        .clayCard(tint: colors.fill, padding: Metrics.l)
        .accessibilityElement(children: .combine)
    }
}

struct ModelTile: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let v = model.selectedModelValidation
        HStack(spacing: Metrics.l) {
            IconBadge(systemName: "cpu.fill", fill: Palette.coral, lip: Palette.coralLip)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: model.selectedModel).nFont(.headline).foregroundStyle(Palette.textPrimary)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .environment(\.layoutDirection, .leftToRight)
                Text(v.map { $0.available ? s("model.available") : s("model.unavailableShort") } ?? s("model.unchecked"))
                    .nFont(.callout)
                    .foregroundStyle(v?.available == false ? Palette.coral : Palette.textSecondary)
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 58)
        .clayCard(tint: Palette.coral, padding: Metrics.l)
        .accessibilityElement(children: .combine)
    }
}

struct ClaudeStatusPill: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        switch model.claude.state {
        case .unknown, .checking: StatusPill(text: s("claude.checking"), kind: .neutral)
        case .ready: StatusPill(text: s("claude.ready"), kind: .good)
        case .notLoggedIn: StatusPill(text: s("claude.notLoggedInShort"), kind: .warning)
        case .notInstalled: StatusPill(text: s("claude.notInstalledShort"), kind: .bad)
        case .error(let m): StatusPill(text: m, kind: .bad)
        }
    }
}
