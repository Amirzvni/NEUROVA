import NeurovaDomain
import SwiftUI

/// A shift report: what was done, what is left (with next actions), blockers, decisions and errors.
/// Every line comes from the database, so unfinished work is never shown as done.
struct ShiftReportView: View {
    let report: ShiftReport
    var compact = false
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.m) {
            HStack(spacing: Metrics.m) {
                stat(report.completed.count, s("report.done"), Palette.teal)
                stat(report.stepsCompleted, s("report.steps"), Palette.primary)
                stat(report.unfinished.count, s("report.left"), Palette.sun)
                stat(report.blockers.count, s("report.blocked"), Palette.coral)
            }
            if report.completed.isEmpty && report.unfinished.isEmpty && report.stepsCompleted == 0 && report.errors.isEmpty {
                note("cup.and.saucer.fill", s("report.quiet"), Palette.primary)
            }
            if report.interrupted {
                note("moon.zzz.fill", s("report.interrupted"), Palette.sun)
            }
            if report.forcedStop {
                note("stop.circle.fill", s("report.forced"), Palette.coral)
            }
            if !report.completed.isEmpty {
                section(s("report.completedTasks")) {
                    ForEach(report.completed) { line in bullet("checkmark.circle.fill", Palette.teal, line.title, nil) }
                }
            }
            if !report.unfinished.isEmpty {
                section(s("report.unfinishedTasks")) {
                    ForEach(compact ? Array(report.unfinished.prefix(4)) : report.unfinished) { line in
                        bullet(line.status == .blocked ? "exclamationmark.circle.fill" : "circle.dashed",
                               line.status == .blocked ? Palette.coral : Palette.sun, line.title,
                               model.nextActionText(line.nextAction, status: line.status))
                    }
                    if compact && report.unfinished.count > 4 {
                        Text(s("report.more", s.number(report.unfinished.count - 4))).nFont(.caption).foregroundStyle(Palette.textSecondary)
                    }
                }
            }
            if !compact {
                let decisions = decisionLines
                if !decisions.isEmpty {
                    section(s("report.decisions")) { ForEach(decisions, id: \.self) { bullet("hand.thumbsup.fill", Palette.primary, $0, nil) } }
                }
                if !report.errors.isEmpty {
                    section(s("report.errors")) {
                        ForEach(Array(report.errors.prefix(10).enumerated()), id: \.offset) { bullet("exclamationmark.triangle.fill", Palette.coral, $0.element, nil) }
                    }
                }
            }
        }
        .clayCard()
    }

    private var decisionLines: [String] {
        var lines = report.approvedImports.map { s("report.approved", s.isolate($0)) }
        if report.versionsSaved > 0 { lines.append(s("report.versions", s.number(report.versionsSaved))) }
        if report.flagsResolved > 0 { lines.append(s("report.flags", s.number(report.flagsResolved))) }
        lines += report.memoriesAdded.map { s("report.memory", $0) }
        return lines
    }

    private func stat(_ n: Int, _ label: String, _ color: Color) -> some View {
        VStack(spacing: 0) {
            Text(s.number(n)).font(.system(size: 22, weight: .heavy, design: .rounded)).foregroundStyle(color)
            Text(label).nFont(.caption).foregroundStyle(Palette.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func note(_ icon: String, _ text: String, _ color: Color) -> some View {
        Label { Text(text).nFont(.callout).foregroundStyle(Palette.textPrimary) } icon: { Image(systemName: icon).foregroundStyle(color) }
    }

    private func section<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).nFont(.headline).foregroundStyle(Palette.textPrimary)
            content()
        }
    }

    private func bullet(_ icon: String, _ color: Color, _ title: String, _ detail: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Metrics.s) {
            Image(systemName: icon).foregroundStyle(color).font(.caption)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).nFont(.body).foregroundStyle(Palette.textPrimary).lineLimit(2)
                if let detail { Text(detail).nFont(.caption).foregroundStyle(Palette.textSecondary) }
            }
        }
    }
}

/// Shown right after End Shift.
struct ShiftReportSheet: View {
    let report: ShiftReport
    @Environment(\.strings) private var s
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.l) {
            HStack(spacing: Metrics.m) {
                MascotView(mood: report.hadErrors ? .thinking : .sleepy).frame(width: 60, height: 60)
                VStack(alignment: .leading, spacing: 2) {
                    Text(s("report.title")).nFont(.title)
                    Text(s("report.subtitle")).nFont(.callout).foregroundStyle(Palette.textSecondary)
                }
            }
            ScrollView { ShiftReportView(report: report) }
            HStack { Spacer(); Button(s("common.done")) { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(ClayButtonStyle()) }
        }
        .padding(Metrics.xl)
        .frame(width: 560, height: 600)
        .background(Palette.background)
    }
}
