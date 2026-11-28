import SwiftUI

struct DashboardView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.xl) {
                hero
                stats
                if model.counts.campuses == 0 { emptyState }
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
            }
            Spacer(minLength: 0)
        }
        .clayCard(tint: Palette.primary)
    }

    private var stats: some View {
        let columns = [GridItem(.adaptive(minimum: 200), spacing: Metrics.l)]
        return LazyVGrid(columns: columns, spacing: Metrics.l) {
            StatTile(icon: "building.columns.fill", accent: "blue", value: s.number(model.counts.campuses), label: s("dashboard.stat.campuses"))
            StatTile(icon: "calendar", accent: "sky", value: s.number(model.counts.terms), label: s("dashboard.stat.terms"))
            StatTile(icon: "book.closed.fill", accent: "teal", value: s.number(model.counts.subjects), label: s("dashboard.stat.subjects"))
            ModelTile()
        }
    }

    private var emptyState: some View {
        HStack(spacing: Metrics.xl) {
            MascotView(mood: .thinking).frame(width: 110, height: 110)
            VStack(alignment: .leading, spacing: Metrics.s) {
                Text(s("dashboard.empty.title")).nFont(.title).foregroundStyle(Palette.textPrimary)
                Text(s("dashboard.empty.body")).nFont(.body).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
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
                Text(v == nil ? s("model.unchecked") : v!.available ? s("model.available") : s("model.unavailableShort"))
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
