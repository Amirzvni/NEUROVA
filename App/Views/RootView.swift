import NeurovaDomain
import NeurovaStore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    private var detailContent: some View {
        VStack(spacing: 0) {
            Group {
                switch model.route {
                case .dashboard: DashboardView()
                case .inbox: InboxView()
                case .cortana: CortanaView()
                case .search: SearchView()
                case .planner: PlannerView()
                case .review(let id): ReviewView(importId: id).id(id)
                case .campus(let id): CampusView(campusId: id).id(id)
                case .examPrep(let id): ExamPrepView(prepId: id).id(id)
                case .trash: TrashView()
                case .settings: SettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            SignatureFooter()
        }
        .background(Palette.background)
    }

    var body: some View {
        @Bindable var model = model
        switch model.phase {
        case .loading:
            ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.background)
        case .failed(let message):
            StartupFailureView(message: message)
        case .ready:
            NavigationSplitView {
                Sidebar()
                    .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 320)
            } detail: {
                // The detail column's minimum size must never depend on the screen inside it. When it did, a lesson
                // switching from its empty state to the reader (when an import landed) changed the column's min width
                // during a constraints pass, and AppKit aborted (`_postWindowNeedsUpdateConstraints` from
                // `SplitViewChildController.didUpdateMinSize`). `FixedMinimum` reports no minimum of its own, so the
                // column's limits are exactly the frame below. (A GeometryReader did the same but broke the toolbar inset.)
                FixedMinimum { detailContent }
                    .frame(minWidth: 680, minHeight: 480)
            }
            .sheet(item: $model.editor) { route in
                EditorSheet(route: route)
                    .environment(\.strings, s)
                    .environment(\.locale, s.locale)
                    .environment(\.calendar, s.calendar)
                    .environment(\.layoutDirection, s.language.isRightToLeft ? .rightToLeft : .leftToRight)
            }
            .confirmationDialog(
                model.pendingTrash.map { s("trash.confirmTitle", $0.name) } ?? "",
                isPresented: Binding(get: { model.pendingTrash != nil }, set: { if !$0 { model.pendingTrash = nil } }),
                titleVisibility: .visible,
                presenting: model.pendingTrash
            ) { pending in
                Button(s("trash.move"), role: .destructive) { model.confirmTrash(pending) }
                Button(s("common.cancel"), role: .cancel) { model.pendingTrash = nil }
            } message: { pending in
                Text(model.trashMessage(pending))
            }
            .sheet(item: $model.pendingExport) { draft in
                ExportApprovalSheet(draft: draft).environment(model).environment(\.strings, s).environment(\.locale, s.locale)
                    .environment(\.calendar, s.calendar)
                    .environment(\.layoutDirection, s.language.isRightToLeft ? .rightToLeft : .leftToRight)
            }
            .background {
                Button("") { model.route = .search }.keyboardShortcut("k", modifiers: .command).hidden()
            }
            .sheet(item: $model.studyRoute) { route in
                Group {
                    switch route {
                    case .review(let ids, let title): ReviewSessionView(subjectIds: ids, title: title)
                    case .quiz(let id): QuizSessionView(quizId: id)
                    case .cards(let subjectId): CardBrowserView(subjectId: subjectId)
                    case .generate(let subjectId, let lessonIds, let kind): GenerateSheet(subjectId: subjectId, preselected: lessonIds, kind: kind)
                    case .newExamPrep(let subjectId, let examId): NewExamPrepSheet(subjectId: subjectId, examId: examId)
                    }
                }
                .environment(model).environment(\.strings, s).environment(\.locale, s.locale).environment(\.calendar, s.calendar)
                .environment(\.layoutDirection, s.language.isRightToLeft ? .rightToLeft : .leftToRight)
            }
            .sheet(item: Binding(get: { model.presentedReport.map(IdentifiedReport.init) },
                                 set: { if $0 == nil { model.presentedReport = nil } })) { item in
                ShiftReportSheet(report: item.report).environment(model).environment(\.strings, s)
                    .environment(\.layoutDirection, s.language.isRightToLeft ? .rightToLeft : .leftToRight)
            }
            .alert(model.alertMessage ?? "",
                   isPresented: Binding(get: { model.alertMessage != nil }, set: { if !$0 { model.alertMessage = nil } })) {
                Button(s("common.ok")) { model.alertMessage = nil }
            }
        }
    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let selection = Binding<Route?>(get: { model.route }, set: { if let r = $0 { model.route = r } })
        List(selection: selection) {
            HStack(spacing: 10) {
                LogoMark().frame(width: 34, height: 34)
                Text("NEUROVA")
                    .font(.system(size: 19, weight: .black, design: .rounded))
                    .foregroundStyle(LinearGradient(colors: [Palette.primary, Palette.sky], startPoint: .leading, endPoint: .trailing))
                    .environment(\.layoutDirection, .leftToRight)
            }
            .padding(.vertical, 10)
            .selectionDisabled()

            row(s("nav.dashboard"), icon: "sparkles", color: Palette.primary).tag(Route.dashboard)
            row(s("nav.search"), icon: "magnifyingglass", color: Palette.primary).tag(Route.search)
                .help(s("nav.search.help"))
            row(s("nav.planner"), icon: "calendar.badge.clock", color: Palette.teal).tag(Route.planner)
            row(s("nav.inbox"), icon: "tray.and.arrow.down.fill", color: Palette.primary)
                .badge(model.inboxAttentionCount)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(s("nav.inbox"))
                .accessibilityValue(s.number(model.inboxAttentionCount))
                .tag(Route.inbox)
            Label {
                HStack {
                    Text(verbatim: "CORTANA").nFont(.headline).environment(\.layoutDirection, .leftToRight)
                    Spacer()
                    Circle().fill(model.isOnShift ? Palette.teal : Palette.textSecondary.opacity(0.4)).frame(width: 8, height: 8)
                }
            } icon: { Image(systemName: "brain.head.profile.fill").foregroundStyle(Palette.primary) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "CORTANA"))
            .accessibilityValue(model.isOnShift ? s("shift.on") : s("shift.off"))
            .tag(Route.cortana)

            Section {
                ForEach(model.library.campuses) { node in
                    let colors = Palette.accent(named: node.campus.color)
                    Label {
                        Text(node.campus.name).nFont(.headline).lineLimit(1)
                    } icon: {
                        Image(systemName: node.campus.icon).foregroundStyle(colors.fill)
                    }
                    .tag(Route.campus(node.id))
                    .contextMenu {
                        Button(s("common.edit")) { model.editor = .campus(node.campus, isNew: false) }
                        Button(s("trash.move"), role: .destructive) {
                            model.requestTrash(.campus, id: node.id, name: node.campus.name)
                        }
                    }
                }
                .onMove { model.moveCampuses(from: $0, to: $1) }

                Button { model.presentNewCampus() } label: {
                    Label { Text(s("campus.new")).nFont(.callout) } icon: { Image(systemName: "plus.circle.fill") }
                        .foregroundStyle(Palette.primary)
                }
                .buttonStyle(.plain)
                .selectionDisabled()
            } header: {
                Text(s("nav.spaces")).nFont(.caption)
            }

            Section {
                row(s("nav.trash"), icon: "trash.fill", color: Palette.textSecondary)
                    .badge(model.library.trashCount)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(s("nav.trash"))
                    .accessibilityValue(s.number(model.library.trashCount))
                    .tag(Route.trash)
                row(s("nav.settings"), icon: "gearshape.fill", color: Palette.textSecondary).tag(Route.settings)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                ShiftStatusLine()
                ShiftButton(compact: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Metrics.m)
            .background(.bar)
        }
    }

    private func row(_ title: String, icon: String, color: Color) -> some View {
        Label { Text(title).nFont(.headline) } icon: { Image(systemName: icon).foregroundStyle(color) }
    }
}

extension ExportDraft: @retroactive Identifiable {
    public var id: String {
        switch source { case .calendarItem(let i): "ci-\(i)"; case .planItem(let i): "pi-\(i)" }
    }
}

/// Wraps a report so it can drive `.sheet(item:)`.
struct IdentifiedReport: Identifiable {
    let report: ShiftReport
    var id: Date { report.endedAt }
}

/// "Created by Amir Rezvani ❤️" — shown on every main screen.
struct SignatureFooter: View {
    var body: some View {
        Text(verbatim: "Created by Amir Rezvani ❤️")
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(Palette.textSecondary.opacity(0.8))
            .environment(\.layoutDirection, .leftToRight)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .accessibilityLabel("Created by Amir Rezvani")
    }
}

struct StartupFailureView: View {
    let message: String
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        VStack(spacing: Metrics.xl) {
            MascotView(mood: .sleepy).frame(width: 140)
            Text(s("startup.title")).nFont(.title).foregroundStyle(Palette.textPrimary)
            Text(message).nFont(.body).foregroundStyle(Palette.textSecondary)
                .multilineTextAlignment(.center).frame(maxWidth: 460)
            if let root = model.paths?.root {
                Button(s("settings.data.reveal")) { NSWorkspace.shared.activateFileViewerSelecting([root]) }
                    .buttonStyle(ClaySecondaryButtonStyle())
            }
            SignatureFooter()
        }
        .padding(Metrics.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.background)
    }
}

/// Shared empty-state block: mascot + title + body + optional action.
struct EmptyState: View {
    var mood: MascotView.Mood = .thinking
    var title: String
    var message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(spacing: Metrics.xl) {
            MascotView(mood: mood).frame(width: 110, height: 110)
            VStack(alignment: .leading, spacing: Metrics.s) {
                Text(title).nFont(.title).foregroundStyle(Palette.textPrimary)
                Text(message).nFont(.body).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let actionTitle, let action {
                    Button(action: action) { Label(actionTitle, systemImage: "plus") }
                        .buttonStyle(ClayButtonStyle())
                        .padding(.top, Metrics.s)
                }
            }
            Spacer(minLength: 0)
        }
        .clayCard()
    }
}

/// A container whose size is whatever it is offered: it never reports its content's minimum or ideal size upward.
/// The content is laid out in exactly that space (anchored at the top) and clipped if it can't fit.
struct FixedMinimum: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for view in subviews { view.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size)) }
    }
}
