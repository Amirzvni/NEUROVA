import NeurovaDomain
import NeurovaLearning
import NeurovaStore
import SwiftUI

/// Study planner: the time the student says they have, their deadlines, and a plan that fits both.
struct PlannerView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var availability = Availability()
    @State private var deadlines: [Assignment] = []
    @State private var plan: StoredPlan?
    @State private var message: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.xl) {
                HStack(spacing: Metrics.l) {
                    IconBadge(systemName: "calendar.badge.clock", fill: Palette.teal, lip: Palette.tealLip, size: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s("planner.title")).nFont(.display).foregroundStyle(Palette.textPrimary)
                        Text(s("planner.subtitle")).nFont(.callout).foregroundStyle(Palette.textSecondary)
                    }
                    Spacer()
                    Button { makePlan() } label: { Label(plan == nil ? s("planner.make") : s("planner.remake"), systemImage: "wand.and.stars") }
                        .buttonStyle(ClayButtonStyle(fill: Palette.teal, lip: Palette.tealLip))
                        .disabled(availability.weeklyTotal == 0)
                }
                if let message { Text(message).nFont(.callout).foregroundStyle(Palette.coral) }
                HStack(alignment: .top, spacing: Metrics.l) {
                    availabilityCard.frame(maxWidth: 320)
                    deadlinesCard
                }
                planSection
            }
            .padding(Metrics.xxl)
            .frame(maxWidth: 1100)
            .frame(maxWidth: .infinity)
        }
        .background(Palette.background)
        .task { load() }
        .task { await observePlan() }
        .onChange(of: model.studyRoute) { _, _ in load() }
        .onChange(of: model.pendingExport) { _, new in if new == nil { load() } }
    }

    // MARK: Availability

    private var weekdays: [Int] {
        let first = s.calendar.firstWeekday
        return (0..<7).map { (first - 1 + $0) % 7 + 1 }
    }

    private var availabilityCard: some View {
        VStack(alignment: .leading, spacing: Metrics.s) {
            Text(s("planner.availability")).nFont(.headline).foregroundStyle(Palette.textPrimary)
            Text(s("planner.availability.help")).nFont(.caption).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            ForEach(weekdays, id: \.self) { day in
                HStack {
                    Text(s.calendar.weekdaySymbols[day - 1]).nFont(.body).frame(width: 90, alignment: .leading)
                    Spacer()
                    Text(minutesText(availability.minutes[day] ?? 0)).nFont(.callout).foregroundStyle(Palette.textSecondary)
                    Stepper("", value: Binding(get: { availability.minutes[day] ?? 0 }, set: { v in
                        var m = availability.minutes; m[day] = max(0, v); availability = Availability(minutes: m); saveAvailability()
                    }), in: 0...600, step: 15).labelsHidden()
                }
            }
            Text(s("planner.weekly", minutesText(availability.weeklyTotal))).nFont(.caption).foregroundStyle(Palette.textSecondary)
        }
        .clayCard(padding: Metrics.l)
    }

    // MARK: Deadlines

    private var deadlinesCard: some View {
        VStack(alignment: .leading, spacing: Metrics.s) {
            Text(s("planner.deadlines")).nFont(.headline).foregroundStyle(Palette.textPrimary)
            Text(s("planner.deadlines.help")).nFont(.caption).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            let upcoming = deadlines.filter { $0.item.dueAt >= Calendar.current.startOfDay(for: .now) || !$0.completed }
            if upcoming.isEmpty { Text(s("planner.deadlines.none")).nFont(.callout).foregroundStyle(Palette.textSecondary) }
            ForEach(upcoming) { a in
                HStack(spacing: Metrics.s) {
                    if a.item.kind == .assignment {
                        Toggle("", isOn: Binding(get: { a.completed }, set: { v in
                            try? model.database.map { try PlannerRepository($0).setCompleted(a.id, v) }; load()
                        })).toggleStyle(.checkbox).labelsHidden().accessibilityLabel(s("planner.done"))
                    } else {
                        Image(systemName: "flag.checkered").foregroundStyle(Palette.coral)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(s.isolate(a.item.title)).nFont(.body).strikethrough(a.completed).foregroundStyle(Palette.textPrimary)
                        Text(s.path([a.subjectName ?? "", s.date(a.item.dueAt)])).nFont(.caption).foregroundStyle(Palette.textSecondary)
                    }
                    Spacer()
                    // Assignments default to 1 h; exams to an estimate from their lessons ("auto") until the student sets one.
                    let fallback = a.item.kind == .exam ? 120 : 60
                    Text(a.item.kind == .exam && a.estimateMinutes == nil ? s("planner.auto") : minutesText(a.estimateMinutes ?? fallback))
                        .nFont(.caption).foregroundStyle(Palette.textSecondary)
                    Stepper("", value: Binding(get: { a.estimateMinutes ?? fallback }, set: { v in
                        try? model.database.map { try PlannerRepository($0).setEstimate(a.id, minutes: max(15, v)) }; load()
                    }), in: 15...3000, step: a.item.kind == .exam ? 30 : 15).labelsHidden().help(s("planner.estimate"))
                    exportButton(a.externalRef, draft: draft(for: a))
                }
            }
            Button { addAssignment() } label: { Label(s("planner.addAssignment"), systemImage: "plus") }.buttonStyle(.borderless)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clayCard(padding: Metrics.l)
    }

    private func draft(for a: Assignment) -> ExportDraft {
        ExportDraft(target: a.item.kind == .assignment ? .reminder : .calendarEvent, source: .calendarItem(a.id),
                    title: a.item.kind == .exam ? s("export.examTitle", a.item.title, a.subjectName ?? "") : a.item.title,
                    start: a.item.dueAt, end: a.item.dueAt.addingTimeInterval(2 * 3600), notes: a.item.notes)
    }

    @ViewBuilder private func exportButton(_ ref: String?, draft: ExportDraft) -> some View {
        if ref != nil {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.teal).help(s("export.added"))
                .accessibilityLabel(s("export.added"))
        } else {
            Button { model.pendingExport = draft } label: {
                Image(systemName: draft.target == .reminder ? "checklist" : "calendar.badge.plus")
            }
            .buttonStyle(.borderless)
            .help(draft.target == .reminder ? s("export.toReminders") : s("export.toCalendar"))
            .accessibilityLabel(draft.target == .reminder ? s("export.toReminders") : s("export.toCalendar"))
        }
    }

    // MARK: Plan

    @ViewBuilder private var planSection: some View {
        if let plan {
            VStack(alignment: .leading, spacing: Metrics.m) {
                Text(s("planner.plan", s.date(plan.createdAt))).nFont(.title).foregroundStyle(Palette.textPrimary)
                ForEach(plan.shortfalls, id: \.deadlineId) { f in
                    Label(s("planner.shortfall", s.isolate(f.title), minutesText(f.missingMinutes)), systemImage: "exclamationmark.triangle.fill")
                        .nFont(.callout).foregroundStyle(Palette.coral)
                }
                ForEach(days(plan), id: \.self) { day in dayCard(day, plan) }
            }
        } else {
            EmptyState(mood: .thinking, title: s("planner.empty.title"),
                       message: availability.weeklyTotal == 0 ? s("planner.empty.noTime") : s("planner.empty.body"))
        }
    }

    private func days(_ plan: StoredPlan) -> [String] {
        Array(Set(plan.items.map(\.day))).sorted()
    }

    private func date(_ key: String) -> Date? {
        let p = key.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return Calendar(identifier: .gregorian).date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: 12))
    }

    /// «یکشنبه، ۸ آذر ۱۴۰۵» / "Sunday, Nov 29, 2026": weekday name + the localized long date.
    private func dayTitle(_ d: Date) -> String { s.date(d, style: .complete, time: .omitted) }

    private func dayCard(_ day: String, _ plan: StoredPlan) -> some View {
        let items = plan.items.filter { $0.day == day }
        let used = items.reduce(0) { $0 + $1.minutes }
        let cap = date(day).map { availability.minutes(on: $0, calendar: Calendar(identifier: .gregorian)) } ?? 0
        return VStack(alignment: .leading, spacing: Metrics.s) {
            HStack {
                Text(date(day).map(dayTitle) ?? day).nFont(.headline).foregroundStyle(Palette.textPrimary)
                Spacer()
                Text(s("planner.dayLoad", minutesText(used), minutesText(cap))).nFont(.caption)
                    .foregroundStyle(used > cap ? Palette.coral : Palette.textSecondary)
                    .help(used > cap ? s("planner.over") : "")
            }
            ForEach(items) { item in itemRow(item, plan) }
        }
        .clayCard(padding: Metrics.m)
    }

    private func itemRow(_ item: PlanItemRecord, _ plan: StoredPlan) -> some View {
        HStack(spacing: Metrics.s) {
            Toggle("", isOn: Binding(get: { item.done }, set: { v in update { try $0.setDone(item.id, v) } }))
                .toggleStyle(.checkbox).labelsHidden().accessibilityLabel(s("planner.done"))
            Image(systemName: icon(item.kind)).foregroundStyle(Palette.teal).frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(title(item)).nFont(.body).strikethrough(item.done).foregroundStyle(Palette.textPrimary).lineLimit(2)
                if let subject = item.subjectName { Text(subject).nFont(.caption).foregroundStyle(Palette.textSecondary) }
            }
            Spacer()
            Text(minutesText(item.minutes)).nFont(.callout).foregroundStyle(Palette.textSecondary)
            Menu {
                Menu(s("planner.move")) {
                    ForEach(moveTargets(item, plan), id: \.self) { d in
                        Button(date(d).map { s.date($0, style: .abbreviated, time: .omitted) } ?? d) { move(item, to: d) }
                    }
                }
                Button(s("planner.longer")) { update { try $0.setMinutes(item.id, min(600, item.minutes + 15)) } }
                Button(s("planner.shorter")) { update { try $0.setMinutes(item.id, max(5, item.minutes - 15)) } }
                if item.externalRef == nil, let d = date(item.day) {
                    Button(s("export.toCalendar")) {
                        model.pendingExport = ExportDraft(target: .calendarEvent, source: .planItem(item.id), title: title(item),
                                                          start: Calendar.current.date(bySettingHour: 18, minute: 0, second: 0, of: d) ?? d,
                                                          end: nil, notes: s("export.planNote")).with(minutes: item.minutes)
                    }
                }
                Divider()
                Button(s("planner.remove"), role: .destructive) { update { try $0.removeItem(item.id) } }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).fixedSize().accessibilityLabel(s("common.more"))
        }
    }

    private func moveTargets(_ item: PlanItemRecord, _ plan: StoredPlan) -> [String] {
        let cal = Calendar(identifier: .gregorian)
        guard let first = date(plan.firstDay) else { return [] }
        return (0..<plan.days).compactMap { cal.date(byAdding: .day, value: $0, to: first) }
            .map { PlannerRepository.dayKey($0, calendar: cal) }
            .filter { day in day != item.day && (item.deadlineDay.map { last in day <= last } ?? true) }
    }

    private func title(_ item: PlanItemRecord) -> String {
        switch item.kind {
        case .review: s("planner.item.review")
        case .examStudy: s("planner.item.exam", item.title)
        case .practiceExam: s("planner.item.practice", item.title)
        case .assignment: s("planner.item.assignment", item.title)
        case .readLesson: s("planner.item.read", item.title)
        }
    }

    private func icon(_ k: PlanItemKind) -> String {
        switch k {
        case .review: "rectangle.stack.fill"
        case .examStudy: "book.fill"
        case .practiceExam: "checklist"
        case .assignment: "pencil.and.list.clipboard"
        case .readLesson: "doc.text.fill"
        }
    }

    private func minutesText(_ m: Int) -> String {
        m < 60 ? s("interval.min", s.number(m)) : (m % 60 == 0 ? s("interval.hour", s.number(m / 60)) : s("planner.hm", s.number(m / 60), s.number(m % 60)))
    }

    // MARK: Actions

    private func load() {
        guard let db = model.database else { return }
        let repo = PlannerRepository(db)
        availability = (try? repo.availability()) ?? Availability()
        deadlines = (try? repo.assignments()) ?? []
    }

    private func observePlan() async {
        guard let db = model.database else { return }
        do { for try await p in PlannerRepository(db).observeActivePlan() { plan = p } } catch {}
    }

    private func saveAvailability() {
        try? model.database.map { try PlannerRepository($0).setAvailability(availability) }
    }

    private func makePlan() {
        guard let db = model.database else { return }
        do { try PlannerRepository(db).generate(today: .now, days: 14, calendar: Calendar(identifier: .gregorian)); message = nil }
        catch { message = s("error.saveFailed") }
    }

    private func move(_ item: PlanItemRecord, to day: String) {
        update { _ = try $0.move(item.id, toDay: day) }
    }

    private func update(_ body: (PlannerRepository) throws -> Void) {
        guard let db = model.database else { return }
        do { try body(PlannerRepository(db)); message = nil }
        catch PlannerError.afterDeadline { message = s("planner.afterDeadline") }
        catch { message = s("error.saveFailed") }
    }

    private func addAssignment() {
        let subject = model.library.campuses.flatMap(\.terms).flatMap(\.subjects).first?.id
        model.editor = .calendarItem(CalendarItem(subjectId: subject, kind: .assignment, title: "",
                                                  dueAt: Calendar.current.date(byAdding: .day, value: 7, to: .now) ?? .now), isNew: true)
    }
}

extension ExportDraft {
    func with(minutes: Int) -> ExportDraft { var d = self; d.end = start.addingTimeInterval(TimeInterval(minutes * 60)); return d }
}
