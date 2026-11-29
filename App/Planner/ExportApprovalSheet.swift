import NeurovaStore
import SwiftUI

/// Shows exactly what would be added to Calendar or Reminders. Nothing is written unless the student presses Add.
/// This is the only place in the app that creates an `ExportApproval`.
struct ExportApprovalSheet: View {
    let draft: ExportDraft
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.dismiss) private var dismiss
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.l) {
            HStack(spacing: Metrics.m) {
                IconBadge(systemName: draft.target == .reminder ? "checklist" : "calendar.badge.plus",
                          fill: Palette.teal, lip: Palette.tealLip, size: 44)
                Text(draft.target == .reminder ? s("export.title.reminder") : s("export.title.event")).nFont(.title)
            }
            Text(s("export.explain")).nFont(.callout).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: Metrics.s) {
                row(s("export.field.title"), draft.title)
                row(draft.target == .reminder ? s("export.field.due") : s("export.field.start"), s.date(draft.start, style: .complete))
                if draft.target == .calendarEvent, let end = draft.end {
                    row(s("export.field.end"), s.date(end, style: .complete))
                }
                if !draft.notes.isEmpty { row(s("export.field.notes"), draft.notes) }
            }
            .padding(Metrics.m)
            .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Palette.surface))
            if let error { Text(error).nFont(.callout).foregroundStyle(Palette.coral).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button(s("common.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(s("export.add")) { add() }
                    .buttonStyle(ClayButtonStyle(fill: Palette.teal, lip: Palette.tealLip))
                    .disabled(working)
            }
        }
        .padding(Metrics.xl)
        .frame(width: 480)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).nFont(.caption).foregroundStyle(Palette.textSecondary).frame(width: 80, alignment: .leading)
            Text(value).nFont(.body).foregroundStyle(Palette.textPrimary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func add() {
        working = true
        let approval = ExportApproval(confirming: draft)          // the student's explicit "Add" for this one item
        Task {
            if let message = await model.export(approval) { error = message; working = false } else { dismiss() }
        }
    }
}
