import Foundation
import NeurovaDomain
import NeurovaStore
import Synchronization
import os

/// What CORTANA shows when a shift starts: memory, the previous checkpoint, unfinished work and priorities.
public struct ShiftBriefing: Sendable, Equatable {
    public var shift: Shift
    public var memory: [MemoryItem]
    public var lastReport: ShiftReport?
    public var resumed: [TaskLine]
    public var unfinished: [TaskLine]
    public var attention: AttentionItems
    public var priorities: [Priority]
}

/// Next priorities, most urgent first. Computed locally, so the overview works offline.
public enum Priority: Sendable, Equatable {
    case exam(id: String, title: String, subject: String?, dueAt: Date)
    case review(importId: String, name: String, openFlags: Int)
    case destination(importId: String, name: String)
    case duplicate(importId: String, name: String)
    case failedImport(importId: String, name: String)
    case publish(lessonId: String, number: Int, title: String)
    case connectClaude(NextAction)
    case queuedWork(count: Int)

    public static func rank(_ a: AttentionItems, unfinished: [TaskLine], now: Date) -> [Priority] {
        let soon = now.addingTimeInterval(3 * 86_400)
        var out: [Priority] = a.upcomingExams.filter { $0.dueAt <= soon }
            .map { .exam(id: $0.id, title: $0.title, subject: $0.subjectName, dueAt: $0.dueAt) }
        for i in a.imports {
            switch i.status {
            case .awaitingReview: out.append(.review(importId: i.id, name: i.name, openFlags: i.openFlags))
            case .awaitingDestination: out.append(.destination(importId: i.id, name: i.name))
            case .duplicate: out.append(.duplicate(importId: i.id, name: i.name))
            case .failed: out.append(.failedImport(importId: i.id, name: i.name))
            default: break
            }
        }
        out += a.lessonsToPublish.map { .publish(lessonId: $0.id, number: $0.number, title: $0.title) }
        out += a.upcomingExams.filter { $0.dueAt > soon }.map { .exam(id: $0.id, title: $0.title, subject: $0.subjectName, dueAt: $0.dueAt) }
        let aiBlocks = Set(unfinished.compactMap { $0.nextAction.flatMap(NextAction.init(rawValue:)) }
            .filter { [.login, .install, .chooseModel, .noModel].contains($0) })
        out += [NextAction.login, .install, .chooseModel, .noModel].filter(aiBlocks.contains).map { .connectClaude($0) }
        let queued = unfinished.filter { $0.status == .pending || $0.status == .inProgress }.count
        if queued > 0 { out.append(.queuedWork(count: queued)) }
        return out
    }
}

/// A flag the running task polls between steps.
final class StopFlag: Sendable {
    private let value = Mutex(false)
    func set() { value.withLock { $0 = true } }
    var isSet: Bool { value.withLock { $0 } }
    /// Sets the flag; true only for the first caller.
    func claim() -> Bool { value.withLock { was in defer { was = true }; return !was } }
}

/// CORTANA's working session. On shift she works through the task queue; off shift she does nothing in the
/// background (chat still answers when asked). End Shift always finishes: the current step gets a grace period,
/// then it is cancelled (which kills the `claude` process group), and a hung task is abandoned rather than awaited.
/// Unfinished work is paused, never marked completed.
public actor ShiftManager {
    public struct Timing: Sendable {
        /// Time the current step gets to finish after End Shift.
        public var grace: Duration
        /// Time to wait for a cancelled step (process kill) before abandoning it.
        public var killWait: Duration
        public var idlePoll: Duration
        public init(grace: Duration, killWait: Duration, idlePoll: Duration) {
            self.grace = grace; self.killWait = killWait; self.idlePoll = idlePoll
        }
        public static let standard = Timing(grace: .seconds(45), killWait: .seconds(10), idlePoll: .seconds(1.5))
    }

    private static let log = Logger(subsystem: "app.neurova", category: "shift")

    struct Running { let task: AgentTask; let handle: Task<Void, Never>; let stop: StopFlag }

    let database: AppDatabase
    let runner: any TaskRunner
    let timing: Timing
    let clock: @Sendable () -> Date

    private var shift: Shift?
    private var ending = false
    private var forcedByUser = false
    /// Two lanes (D71): the student's work (imports, quizzes, cards, exam prep) never waits behind CORTANA's teaching
    /// and refresh jobs, which can take minutes each. Each lane runs one task at a time.
    enum Lane: CaseIterable { case work, teaching }
    static let teachingKinds: Set<String> = ["teach", "refresh"]
    private var workers: [Task<Void, Never>] = []
    private var running: [Lane: Running] = [:]
    private var pauseRequests: Set<String> = []
    /// Runs that ignored cancellation; never claimed again while they are alive in this process.
    private var abandoned: [String: Task<Void, Never>] = [:]

    public init(database: AppDatabase, runner: any TaskRunner, timing: Timing = .standard,
                clock: @escaping @Sendable () -> Date = { Date() }) {
        self.database = database; self.runner = runner; self.timing = timing; self.clock = clock
    }

    var agent: AgentRepository { AgentRepository(database) }
    var tasks: TaskRepository { TaskRepository(database) }

    public var activeShift: Shift? { shift }
    public var isEnding: Bool { ending }
    public var runningTaskId: String? { (running[.work] ?? running[.teaching])?.task.id }
    public var runningTaskIds: [String] { Lane.allCases.compactMap { running[$0]?.task.id } }

    // MARK: Launch

    /// App launch: closes a shift left open by a quit or crash (with an honest report), then makes interrupted
    /// work runnable again. Completed steps are untouched, so nothing is repeated.
    @discardableResult
    public func prepareOnLaunch() throws -> ShiftReport? {
        var report: ShiftReport?
        if let stale = try agent.activeShift() {
            report = try agent.closeShift(stale.id, status: .interrupted, now: clock())
        }
        try tasks.recoverInterrupted(now: clock())
        return report
    }

    // MARK: Start

    public func startShift() throws -> ShiftBriefing {
        if let shift, !ending { return try briefing(shift, resumed: [], lastReport: try agent.lastReport()) }
        guard !ending else { throw AgentRepositoryError.shiftAlreadyActive }
        if let stale = try agent.activeShift() { try agent.closeShift(stale.id, status: .interrupted, now: clock()) }
        let lastReport = try agent.lastReport()
        try tasks.recoverInterrupted(now: clock())
        let s = try agent.beginShift(now: clock())
        shift = s
        forcedByUser = false
        let resumedIds = Set(try agent.resumeEligible(now: clock()))
        let lines = try agent.taskLines()
        workers = Lane.allCases.map { lane in Task { [weak self] in await self?.workLoop(lane) } }
        Self.log.info("shift started")
        return try briefing(s, resumed: lines.filter { resumedIds.contains($0.id) }, lastReport: lastReport, lines: lines)
    }

    func briefing(_ s: Shift, resumed: [TaskLine], lastReport: ShiftReport?, lines: [TaskLine]? = nil) throws -> ShiftBriefing {
        let lines = try lines ?? agent.taskLines()
        let unfinished = lines.filter { $0.status != .completed }
        let attention = try agent.attention(now: clock())
        return ShiftBriefing(shift: s, memory: try agent.memories(), lastReport: lastReport, resumed: resumed, unfinished: unfinished,
                             attention: attention, priorities: Priority.rank(attention, unfinished: unfinished, now: clock()))
    }

    // MARK: Work loop

    private func workLoop(_ lane: Lane) async {
        while !Task.isCancelled, shift != nil, !ending {
            let task: AgentTask?
            do {
                task = lane == .work
                    ? try tasks.claimNext(now: clock(), excluding: Set(abandoned.keys), notKinds: Self.teachingKinds)
                    : try tasks.claimNext(now: clock(), excluding: Set(abandoned.keys), kinds: Self.teachingKinds)
            }
            catch { Self.log.error("claim failed"); task = nil }
            guard let task else {
                try? await Task.sleep(for: timing.idlePoll)
                continue
            }
            let flag = StopFlag()
            let runner = self.runner
            let handle = Task.detached(priority: .utility) { await runner.run(task, shouldStop: { flag.isSet }) }
            running[lane] = Running(task: task, handle: handle, stop: flag)
            await handle.value
            if running[lane]?.task.id == task.id { running[lane] = nil }
            if pauseRequests.remove(task.id) != nil { try? agent.pause(task.id, now: clock()) }
        }
    }

    // MARK: End

    /// Ends the shift. Always returns, even if a step hangs or throws.
    @discardableResult
    public func endShift() async -> ShiftReport? {
        guard let s = shift, !ending else { return nil }
        ending = true
        defer { ending = false }
        try? agent.markEnding(s.id)
        workers.forEach { $0.cancel() }                    // 1. stop accepting new work
        var forced = false
        let runs = Lane.allCases.compactMap { running[$0] }
        runs.forEach { $0.stop.set() }                     // 2. every lane finishes its current step, then stops
        for run in runs {
            var finished = await Self.wait(run.handle, upTo: timing.grace)
            if !finished || forcedByUser {
                forced = true
                run.handle.cancel()                        // kills the claude process group
                if !finished { finished = await Self.wait(run.handle, upTo: timing.killWait) }
            }
            if !finished {                                 // ignored cancellation: abandon, never await forever
                Self.log.error("a task did not stop after cancellation; abandoned")
                abandoned[run.task.id] = run.handle
                let id = run.task.id
                Task { [weak self] in await run.handle.value; await self?.release(id) }
            }
            // 3. save progress: interrupted work waits for the next shift (or stays paused if the student asked).
            if pauseRequests.remove(run.task.id) != nil {
                try? agent.pause(run.task.id, now: clock())
            } else {
                try? agent.pauseForNextShift(run.task.id, now: clock())
            }
        }
        running = [:]
        workers = []
        _ = try? agent.pauseRunning(now: clock())
        // 4. record completed / unfinished / blockers / decisions from the database.
        let report: ShiftReport?
        do { report = try agent.closeShift(s.id, status: .ended, forcedStop: forced, now: clock()) }
        catch { Self.log.error("closing shift failed"); report = nil }
        shift = nil
        forcedByUser = false
        Self.log.info("shift ended")
        return report
    }

    /// "Stop now" while End Shift is waiting for the current step.
    public func stopNow() {
        guard ending, !running.isEmpty else { return }
        forcedByUser = true
        running.values.forEach { $0.handle.cancel() }
    }

    private func release(_ id: String) { abandoned[id] = nil }

    /// True if the task finished within `limit`.
    static func wait(_ handle: Task<Void, Never>, upTo limit: Duration) async -> Bool {
        let once = StopFlag()
        return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            Task { await handle.value; if once.claim() { c.resume(returning: true) } }
            Task { try? await Task.sleep(for: limit); if once.claim() { c.resume(returning: false) } }
        }
    }

    // MARK: Pause / resume

    /// Pauses a task. A running task stops after its current step.
    public func pause(_ taskId: String) throws {
        if let run = running.values.first(where: { $0.task.id == taskId }) {
            pauseRequests.insert(taskId)
            run.stop.set()
        } else {
            try agent.pause(taskId, now: clock())
        }
    }

    public func resume(_ taskId: String) throws {
        pauseRequests.remove(taskId)
        try agent.resume(taskId, now: clock())
    }
}
