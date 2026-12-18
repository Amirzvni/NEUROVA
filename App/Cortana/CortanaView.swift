import Cortana
import NeurovaDomain
import NeurovaStore
import SwiftUI

/// CORTANA's home: shift overview, chat about everything, the task manager, memory and past shift reports.
struct CortanaView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            header
            Picker("", selection: $model.cortanaTab) {
                ForEach(CortanaTab.allCases, id: \.self) { tab in Text(s("cortana.tab.\(tab.rawValue)")).tag(tab) }
            }
            .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 560)
            .padding(.horizontal, Metrics.xxl).padding(.bottom, Metrics.m)
            Divider()
            switch model.cortanaTab {
            case .overview: ScrollView { OverviewTab().padding(Metrics.xxl).frame(maxWidth: 900).frame(maxWidth: .infinity) }
            case .chat: ChatPanel(scope: .global)
            case .tasks: ScrollView { TasksTab().padding(Metrics.xxl).frame(maxWidth: 900).frame(maxWidth: .infinity) }
            case .memory: ScrollView { MemoryTab().padding(Metrics.xxl).frame(maxWidth: 900).frame(maxWidth: .infinity) }
            case .shifts: ScrollView { ShiftsTab().padding(Metrics.xxl).frame(maxWidth: 900).frame(maxWidth: .infinity) }
            }
        }
        .background(Palette.background)
    }

    private var header: some View {
        HStack(spacing: Metrics.l) {
            MascotView(mood: model.isOnShift ? (model.runningTaskId == nil ? .happy : .thinking) : .sleepy)
                .frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "CORTANA").font(.system(size: 26, weight: .black, design: .rounded))
                    .foregroundStyle(Palette.primary).environment(\.layoutDirection, .leftToRight)
                ShiftStatusLine()
            }
            Spacer()
            ShiftButton()
        }
        .padding(.horizontal, Metrics.xxl).padding(.vertical, Metrics.l)
    }
}

// MARK: - Shift controls

/// "On shift since 14:02 · working on notes.pdf" / "Off shift".
struct ShiftStatusLine: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(model.isOnShift ? Palette.teal : Palette.textSecondary.opacity(0.5)).frame(width: 8, height: 8)
            Text(text).nFont(.callout).foregroundStyle(Palette.textSecondary).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    private var text: String {
        if model.shiftEnding { return s("shift.ending") }
        guard let shift = model.activeShift else { return s("shift.off") }
        let since = s("shift.onSince", s.date(shift.startedAt, style: .omitted))
        if let running = model.runningTaskId, let line = model.taskLines.first(where: { $0.id == running }) {
            return since + " · " + s("shift.workingOn", s.isolate(line.title))
        }
        return since
    }
}

/// Start Shift / End Shift, with "Stop now" while wrapping up.
struct ShiftButton: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    var compact = false

    var body: some View {
        if model.shiftEnding {
            HStack(spacing: Metrics.s) {
                ProgressView().controlSize(.small)
                if !compact { Text(s("shift.wrappingUp")).nFont(.callout).foregroundStyle(Palette.textSecondary) }
                Button(s("shift.stopNow")) { model.stopShiftNow() }
                    .buttonStyle(ClaySecondaryButtonStyle())
                    .help(s("shift.stopNow.help"))
            }
        } else if model.isOnShift {
            Button { Task { await model.endShift() } } label: {
                Label(s("shift.end"), systemImage: "moon.zzz.fill")
            }
            .buttonStyle(ClaySecondaryButtonStyle())
            .help(s("shift.end.help"))
        } else {
            Button { Task { await model.startShift() } } label: {
                Label(s("shift.start"), systemImage: "bolt.fill")
            }
            .buttonStyle(ClayButtonStyle())
            .help(s("shift.start.help"))
        }
    }
}

// MARK: - Overview

private struct OverviewTab: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.xl) {
            if let b = model.briefing, model.isOnShift {
                summaryCard(b)
                if !b.priorities.isEmpty { priorities(b.priorities) }
                if let last = b.lastReport { lastShift(last) }
                if !b.memory.isEmpty { memoryCard(b.memory) }
            } else if model.isOnShift {
                ProgressView()
            } else {
                EmptyState(mood: .sleepy, title: s("overview.off.title"), message: s("overview.off.body"))
                if let last = model.shifts.first(where: { $0.report != nil })?.report { lastShift(last) }
            }
        }
    }

    private func summaryCard(_ b: ShiftBriefing) -> some View {
        let needsYou = b.priorities.filter { if case .queuedWork = $0 { false } else { true } }.count
        return HStack(spacing: Metrics.l) {
            IconBadge(systemName: "bolt.fill", fill: Palette.primary, lip: Palette.primaryLip, size: 46)
            VStack(alignment: .leading, spacing: 4) {
                Text(needsYou == 0 ? s("overview.allClear") : s("overview.needsYou", s.number(needsYou)))
                    .nFont(.title).foregroundStyle(Palette.textPrimary)
                Text(summaryLine(b)).nFont(.body).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .clayCard()
    }

    private func summaryLine(_ b: ShiftBriefing) -> String {
        var parts: [String] = []
        if !b.resumed.isEmpty { parts.append(s("overview.resumed", s.number(b.resumed.count))) }
        let waiting = b.unfinished.filter { $0.status == .blocked || $0.status == .paused }.count
        if waiting > 0 { parts.append(s("overview.waiting", s.number(waiting))) }
        if !b.memory.isEmpty { parts.append(s("overview.memory", s.number(b.memory.count))) }
        if parts.isEmpty { parts.append(s("overview.queued.detail")) }
        return parts.joined(separator: " · ")
    }

    private func priorities(_ list: [Priority]) -> some View {
        VStack(alignment: .leading, spacing: Metrics.m) {
            Text(s("overview.priorities")).nFont(.title).foregroundStyle(Palette.textPrimary)
            ForEach(Array(list.prefix(8).enumerated()), id: \.offset) { _, p in priorityRow(p) }
        }
    }

    @ViewBuilder private func priorityRow(_ p: Priority) -> some View {
        switch p {
        case .exam(_, let title, let subject, let due):
            row(icon: "flag.checkered", color: Palette.coral, title: s.isolate(title),
                detail: [subject.map(s.isolate), s.date(due, time: .omitted)].compactMap { $0 }.joined(separator: " · ")) { EmptyView() }
        case .review(let id, let name, let flags):
            row(icon: "checkmark.seal.fill", color: Palette.sun, title: s("overview.review", s.isolate(name)),
                detail: flags > 0 ? s("overview.flags", s.number(flags)) : s("overview.readyToApprove")) {
                Button(s("overview.open")) { model.route = .review(id) }.buttonStyle(ClaySecondaryButtonStyle())
            }
        case .destination(_, let name):
            row(icon: "mappin.and.ellipse", color: Palette.primary, title: s("overview.destination", s.isolate(name)), detail: s("next.destination")) {
                Button(s("overview.open")) { model.route = .inbox }.buttonStyle(ClaySecondaryButtonStyle())
            }
        case .duplicate(_, let name):
            row(icon: "doc.on.doc.fill", color: Palette.violet, title: s("overview.duplicate", s.isolate(name)), detail: s("next.duplicate")) {
                Button(s("overview.open")) { model.route = .inbox }.buttonStyle(ClaySecondaryButtonStyle())
            }
        case .failedImport(_, let name):
            row(icon: "exclamationmark.triangle.fill", color: Palette.coral, title: s("overview.failed", s.isolate(name)), detail: s("next.retry")) {
                Button(s("overview.open")) { model.route = .inbox }.buttonStyle(ClaySecondaryButtonStyle())
            }
        case .publish(let id, let number, let title):
            row(icon: "book.fill", color: Palette.teal, title: s("overview.publish", s.number(number), s.isolate(title)), detail: s("overview.publish.detail")) {
                Button(s("overview.open")) { model.openLesson(id) }.buttonStyle(ClaySecondaryButtonStyle())
            }
        case .connectClaude(let action):
            row(icon: "bolt.horizontal.circle.fill", color: Palette.coral, title: s("overview.claude"),
                detail: model.nextActionText(action.rawValue, status: .blocked)) {
                Button(s("nav.settings")) { model.route = .settings }.buttonStyle(ClaySecondaryButtonStyle())
            }
        case .queuedWork(let count):
            row(icon: "gearshape.2.fill", color: Palette.primary, title: s("overview.queued", s.number(count)), detail: s("overview.queued.detail")) {
                Button(s("cortana.tab.tasks")) { model.cortanaTab = .tasks }.buttonStyle(ClaySecondaryButtonStyle())
            }
        }
    }

    private func row<A: View>(icon: String, color: Color, title: String, detail: String, @ViewBuilder action: () -> A) -> some View {
        HStack(spacing: Metrics.m) {
            Image(systemName: icon).foregroundStyle(color).font(.title3).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).nFont(.headline).foregroundStyle(Palette.textPrimary).lineLimit(2)
                Text(detail).nFont(.callout).foregroundStyle(Palette.textSecondary).lineLimit(2)
            }
            Spacer(minLength: 0)
            action()
        }
        .padding(Metrics.m)
        .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Palette.surface))
    }

    private func lastShift(_ r: ShiftReport) -> some View {
        VStack(alignment: .leading, spacing: Metrics.m) {
            Text(s("overview.lastShift")).nFont(.title).foregroundStyle(Palette.textPrimary)
            ShiftReportView(report: r, compact: true)
        }
    }

    private func memoryCard(_ items: [MemoryItem]) -> some View {
        VStack(alignment: .leading, spacing: Metrics.s) {
            HStack {
                Text(s("overview.remember")).nFont(.title).foregroundStyle(Palette.textPrimary)
                Spacer()
                Button(s("cortana.tab.memory")) { model.cortanaTab = .memory }.buttonStyle(.borderless)
            }
            ForEach(items.prefix(5)) { m in
                Label { Text(m.content).nFont(.body).foregroundStyle(Palette.textPrimary) } icon: { Image(systemName: MemoryTab.icon(m.kind)).foregroundStyle(Palette.primary) }
            }
        }
        .clayCard()
    }
}

// MARK: - Tasks

private struct TasksTab: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var showDone = false

    var body: some View {
        let open = model.taskLines.filter { $0.status != .completed }
        let done = model.taskLines.filter { $0.status == .completed }.reversed()
        VStack(alignment: .leading, spacing: Metrics.l) {
            if !model.isOnShift && open.contains(where: { $0.status == .pending }) {
                Label(s("tasks.offShift"), systemImage: "moon.zzz.fill").nFont(.callout).foregroundStyle(Palette.textSecondary)
            }
            if open.isEmpty {
                EmptyState(mood: .happy, title: s("tasks.empty.title"), message: s("tasks.empty.body"))
            }
            ForEach(open) { TaskRow(line: $0) }
            if !done.isEmpty {
                DisclosureGroup(isExpanded: $showDone) {
                    VStack(spacing: Metrics.s) { ForEach(Array(done.prefix(30))) { TaskRow(line: $0) } }.padding(.top, Metrics.s)
                } label: {
                    Text(s("tasks.completed", s.number(done.count))).nFont(.headline).foregroundStyle(Palette.textPrimary)
                }
            }
        }
    }
}

private struct TaskRow: View {
    let line: TaskLine
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let outline = model.taskOutlines[line.id]
        let running = model.runningTaskIds.contains(line.id)
        VStack(alignment: .leading, spacing: Metrics.s) {
            HStack(spacing: Metrics.m) {
                Image(systemName: ["compose": "sparkles", "cards": "rectangle.stack.fill", "quiz": "checklist", "revision": "graduationcap.fill", "teach": "lightbulb.fill", "refresh": "arrow.triangle.2.circlepath"][line.kind] ?? "doc.text.fill").foregroundStyle(Palette.primary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(line.title).nFont(.headline).foregroundStyle(Palette.textPrimary).lineLimit(1)
                    Text(model.taskKindText(line.kind) + " · " + (running ? s("task.status.running") : model.statusText(line.status)))
                        .nFont(.caption).foregroundStyle(color)
                }
                Spacer()
                actions(running: running)
            }
            if line.status != .completed {
                if let outline, !(outline.done.isEmpty && outline.remaining.isEmpty) {
                    let total = outline.done.count + outline.remaining.count
                    ProgressView(value: Double(outline.done.count), total: Double(max(1, total))).tint(Palette.primary)
                    Text(s("task.steps", s.number(outline.done.count), s.number(total))
                         + (outline.next.map { " · " + s("task.nextStep", model.stepText($0)) } ?? ""))
                        .nFont(.caption).foregroundStyle(Palette.textSecondary)
                }
                Text(model.nextActionText(line.nextAction, status: line.status)).nFont(.callout).foregroundStyle(Palette.textSecondary)
                if let error = line.lastError, line.status == .blocked || line.nextAction == NextAction.retryLater.rawValue {
                    Text(error).nFont(.caption).foregroundStyle(Palette.coral).lineLimit(3)
                }
            }
        }
        .padding(Metrics.m)
        .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Palette.surface))
        .accessibilityElement(children: .contain)
    }

    private var color: Color {
        switch line.status {
        case .completed: Palette.teal
        case .blocked: Palette.coral
        case .paused: Palette.sun
        default: Palette.textSecondary
        }
    }

    @ViewBuilder private func actions(running: Bool) -> some View {
        switch line.status {
        case .pending, .inProgress:
            Button { model.pauseTask(line.id) } label: { Label(s("task.pause"), systemImage: "pause.fill") }
                .buttonStyle(ClaySecondaryButtonStyle())
                .help(running ? s("task.pause.running") : s("task.pause"))
        case .paused:
            Button { model.resumeTask(line.id) } label: { Label(s("task.resume"), systemImage: "play.fill") }
                .buttonStyle(ClayButtonStyle())
        case .blocked:
            if line.nextAction.flatMap(NextAction.init(rawValue:))?.needsUser == true, line.kind == "import" {
                Button(s("overview.open")) { model.route = .inbox }.buttonStyle(ClaySecondaryButtonStyle())
            } else {
                Button { model.pauseTask(line.id) } label: { Label(s("task.pause"), systemImage: "pause.fill") }
                    .buttonStyle(ClaySecondaryButtonStyle())
            }
        case .completed:
            EmptyView()
        }
    }
}

// MARK: - Memory

private struct MemoryTab: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var editing: MemoryItem?
    @State private var forgetting: MemoryItem?

    static func icon(_ kind: MemoryKind) -> String {
        switch kind {
        case .preference: "heart.fill"
        case .fact: "lightbulb.fill"
        case .goal: "target"
        case .decision: "checkmark.seal.fill"
        case .blocker: "exclamationmark.octagon.fill"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.l) {
            HStack {
                Text(s("memory.intro")).nFont(.body).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button { editing = MemoryItem(kind: .preference, content: "", source: .user) } label: { Label(s("memory.add"), systemImage: "plus") }
                    .buttonStyle(ClayButtonStyle())
            }
            if model.memories.isEmpty {
                EmptyState(mood: .thinking, title: s("memory.empty.title"), message: s("memory.empty.body"))
            }
            ForEach(MemoryKind.allCases, id: \.self) { kind in
                let items = model.memories.filter { $0.kind == kind }
                if !items.isEmpty {
                    Text(s("memory.kind.\(kind.rawValue)")).nFont(.headline).foregroundStyle(Palette.textPrimary).padding(.top, Metrics.s)
                    ForEach(items) { item in row(item) }
                }
            }
        }
        .sheet(item: $editing) { item in
            MemoryEditor(item: item).environment(model).environment(\.strings, s)
                .environment(\.layoutDirection, s.language.isRightToLeft ? .rightToLeft : .leftToRight)
        }
        .confirmationDialog(s("memory.forget.confirm"), isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }),
                            titleVisibility: .visible, presenting: forgetting) { item in
            Button(s("memory.forget"), role: .destructive) { model.forgetMemory(item.id); forgetting = nil }
            Button(s("common.cancel"), role: .cancel) { forgetting = nil }
        } message: { item in Text(item.content) }
    }

    private func row(_ item: MemoryItem) -> some View {
        HStack(alignment: .top, spacing: Metrics.m) {
            Image(systemName: Self.icon(item.kind)).foregroundStyle(Palette.primary).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.content).nFont(.body).foregroundStyle(Palette.textPrimary).fixedSize(horizontal: false, vertical: true)
                Text(subtitle(item)).nFont(.caption).foregroundStyle(Palette.textSecondary)
            }
            Spacer()
            Menu {
                Button(s("common.edit")) { editing = item }
                Button(s("memory.forget"), role: .destructive) { forgetting = item }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).fixedSize().accessibilityLabel(s("common.more"))
        }
        .padding(Metrics.m)
        .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Palette.surface))
    }

    private func subtitle(_ item: MemoryItem) -> String {
        var parts = [s("memory.source.\(item.source.rawValue)"), s.date(item.createdAt, time: .omitted)]
        if let sid = item.subjectId,
           let name = model.library.campuses.flatMap(\.terms).flatMap(\.subjects).first(where: { $0.id == sid })?.subject.name {
            parts.insert(s.isolate(name), at: 0)
        }
        return parts.joined(separator: " · ")
    }
}

private struct MemoryEditor: View {
    @State var item: MemoryItem
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.l) {
            Text(s(item.content.isEmpty ? "memory.add" : "memory.edit")).nFont(.title)
            Picker(s("memory.kind"), selection: $item.kind) {
                ForEach(MemoryKind.allCases, id: \.self) { Text(s("memory.kind.\($0.rawValue)")).tag($0) }
            }
            TextField(s("memory.placeholder"), text: $item.content, axis: .vertical).lineLimit(2...5).textFieldStyle(.roundedBorder)
            Text(s("memory.hint")).nFont(.caption).foregroundStyle(Palette.textSecondary)
            if let error { Text(error).nFont(.caption).foregroundStyle(Palette.coral) }
            HStack {
                Spacer()
                Button(s("common.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(s("common.save")) {
                    if let e = model.saveMemory(item) { error = e } else { dismiss() }
                }
                .keyboardShortcut(.defaultAction).buttonStyle(ClayButtonStyle())
            }
        }
        .padding(Metrics.xl).frame(width: 460)
    }
}

// MARK: - Shifts

private struct ShiftsTab: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s

    var body: some View {
        let finished = model.shifts.filter { $0.report != nil }
        VStack(alignment: .leading, spacing: Metrics.l) {
            if finished.isEmpty {
                EmptyState(mood: .sleepy, title: s("shifts.empty.title"), message: s("shifts.empty.body"))
            }
            ForEach(finished) { shift in
                if let report = shift.report {
                    VStack(alignment: .leading, spacing: Metrics.s) {
                        HStack {
                            Text(s.date(shift.startedAt)).nFont(.headline).foregroundStyle(Palette.textPrimary)
                            Text(s("shift.duration", duration(report))).nFont(.callout).foregroundStyle(Palette.textSecondary)
                            Spacer()
                            statusChip(shift.status)
                        }
                        ShiftReportView(report: report, compact: false)
                    }
                }
            }
        }
    }

    private func duration(_ r: ShiftReport) -> String {
        let minutes = max(0, Int(r.endedAt.timeIntervalSince(r.startedAt) / 60))
        return minutes < 60 ? s("shift.minutes", s.number(minutes)) : s("shift.hours", s.number(minutes / 60), s.number(minutes % 60))
    }

    private func statusChip(_ status: ShiftStatus) -> some View {
        let (key, color): (String, Color) = switch status {
        case .ended: ("shift.status.ended", Palette.teal)
        case .endedWithErrors: ("shift.status.errors", Palette.coral)
        case .interrupted: ("shift.status.interrupted", Palette.sun)
        case .active, .ending: ("shift.status.active", Palette.primary)
        }
        return Text(s(key)).nFont(.caption).foregroundStyle(color)
            .padding(.horizontal, 8).padding(.vertical, 3).background(Capsule().fill(color.opacity(0.14)))
    }
}
