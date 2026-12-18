import ClaudeEngine
import Foundation
import GRDB
import NeurovaDomain
import NeurovaStore
import Synchronization
import Testing
@testable import Cortana

// MARK: - Fake runner

/// A scriptable task runner. Steps are committed exactly like the real pipeline (output + completion together).
final class FakeRunner: TaskRunner {
    enum Behavior: Sendable {
        case steps(Int, delay: Duration)
        /// Never returns and ignores cancellation (a hung process the engine couldn't kill).
        case hang
        /// A step throws; like the pipeline, the task becomes blocked for the student.
        case failing
    }
    let db: AppDatabase
    let behaviors = Mutex<[String: Behavior]>([:])
    let stepRuns = Mutex<[String: Int]>([:])
    let runs = Mutex<[String: Int]>([:])
    let parked = Mutex<[CheckedContinuation<Void, Never>]>([])

    init(db: AppDatabase) { self.db = db }

    func set(_ title: String, _ b: Behavior) { behaviors.withLock { $0[title] = b } }
    func stepCount(_ title: String, _ key: String) -> Int { stepRuns.withLock { $0["\(title)/\(key)"] ?? 0 } }
    func runCount(_ title: String) -> Int { runs.withLock { $0[title] ?? 0 } }

    func run(_ task: AgentTask, shouldStop: @escaping @Sendable () -> Bool) async {
        runs.withLock { $0[task.title, default: 0] += 1 }
        let tasks = TaskRepository(db)
        switch behaviors.withLock({ $0[task.title] }) ?? .steps(1, delay: .zero) {
        case .hang:
            await withCheckedContinuation { c in parked.withLock { $0.append(c) } }
        case .failing:
            try? tasks.beginStep(task.id, "work")
            try? tasks.failStep(task.id, "work", error: "boom")
            try? tasks.update(task.id, status: .blocked, nextAction: NextAction.retryAfterError.rawValue, lastError: "boom")
        case .steps(let n, let delay):
            for i in 0..<n {
                let key = "s\(i)"
                if (try? tasks.completedSteps(task.id).contains(key)) == true { continue }
                if shouldStop() || Task.isCancelled { try? tasks.update(task.id, status: .pending); return }
                try? tasks.beginStep(task.id, key)
                do { try await Task.sleep(for: delay) } catch { try? tasks.update(task.id, status: .pending); return }
                stepRuns.withLock { $0["\(task.title)/\(key)", default: 0] += 1 }
                commitStep(db, task.id, key)
            }
            try? tasks.update(task.id, status: .completed, progress: 1)
        }
    }

    func outline(_ task: AgentTask) async -> TaskOutline { TaskOutline(done: [], remaining: []) }
}

private func makeDB() throws -> AppDatabase {
    let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("shift-\(UUID().uuidString)"))
    return try AppDatabase.open(paths: paths).0
}

@discardableResult
private func addTask(_ db: AppDatabase, _ title: String, status: AgentTaskStatus = .pending, next: NextAction? = nil) throws -> String {
    try db.writer.write { d in
        let id = try TaskRepository.insert(d, kind: "test", title: title, idempotencyKey: title)
        if status != .pending || next != nil { try TaskRepository.update(d, id, status: status, nextAction: next?.rawValue) }
        return id
    }
}

private func status(_ db: AppDatabase, _ id: String) -> AgentTaskStatus? { try? TaskRepository(db).task(id)?.status }

/// Polls until `condition` holds (or fails the test after `timeout`).
private func eventually(_ timeout: Duration = .seconds(5), _ condition: () async -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while clock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return await condition()
}

private let fast = ShiftManager.Timing(grace: .seconds(2), killWait: .milliseconds(300), idlePoll: .milliseconds(20))

// MARK: - Tests

@Suite(.timeLimit(.minutes(1))) struct ShiftTests {
    @Test func startShiftLoadsMemoryListsUnfinishedAndResumesEligibleTasks() async throws {
        let db = try makeDB()
        try AgentRepository(db).saveMemory(MemoryItem(kind: .preference, content: "Short answers", source: .user))
        let resumable = try addTask(db, "interrupted", status: .paused, next: .resumeNextShift)
        let needsUser = try addTask(db, "pick destination", status: .blocked, next: .chooseDestination)
        let userPaused = try addTask(db, "paused by me", status: .paused, next: .pausedByUser)
        let runner = FakeRunner(db: db)
        let manager = ShiftManager(database: db, runner: runner, timing: fast)

        let briefing = try await manager.startShift()
        #expect(briefing.memory.map(\.content) == ["Short answers"])
        #expect(briefing.resumed.map(\.id) == [resumable])
        #expect(Set(briefing.unfinished.map(\.id)) == [resumable, needsUser, userPaused])
        #expect(briefing.unfinished.first { $0.id == needsUser }?.nextAction == NextAction.chooseDestination.rawValue)
        #expect(await eventually { status(db, resumable) == .completed })
        #expect(status(db, needsUser) == .blocked)
        #expect(status(db, userPaused) == .paused)
        #expect(runner.runCount("pick destination") == 0 && runner.runCount("paused by me") == 0)

        // Starting again while on shift is harmless.
        let again = try await manager.startShift()
        #expect(again.shift.id == briefing.shift.id)
        await manager.endShift()
    }

    @Test func endShiftLetsTheCurrentStepFinishThenPausesTheRest() async throws {
        let db = try makeDB()
        let id = try addTask(db, "long")
        let runner = FakeRunner(db: db)
        runner.set("long", .steps(6, delay: .milliseconds(150)))
        let manager = ShiftManager(database: db, runner: runner, timing: fast)
        _ = try await manager.startShift()
        #expect(await eventually { runner.stepCount("long", "s0") == 1 })

        let report = try #require(await manager.endShift())
        #expect(!report.forcedStop)
        #expect(status(db, id) == .paused)
        #expect(try TaskRepository(db).task(id)?.nextAction == NextAction.resumeNextShift.rawValue)
        #expect(report.completed.isEmpty)
        #expect(report.unfinished.map(\.id) == [id])
        let done = try TaskRepository(db).completedSteps(id)
        #expect(!done.isEmpty && done.count < 6)
        #expect(try AgentRepository(db).shifts().first?.status == .ended)
        #expect(await manager.activeShift == nil)

        // Next shift resumes after the last completed step: no step runs twice.
        _ = try await manager.startShift()
        #expect(await eventually { status(db, id) == .completed })
        for i in 0..<6 { #expect(runner.stepCount("long", "s\(i)") == 1) }
        await manager.endShift()
    }

    @Test func endShiftForcesAHungTaskAndNeverAwaitsItForever() async throws {
        let db = try makeDB()
        let id = try addTask(db, "stuck")
        let runner = FakeRunner(db: db)
        runner.set("stuck", .hang)
        let manager = ShiftManager(database: db, runner: runner,
                                   timing: .init(grace: .milliseconds(200), killWait: .milliseconds(200), idlePoll: .milliseconds(20)))
        _ = try await manager.startShift()
        #expect(await eventually { runner.runCount("stuck") == 1 })

        let clock = ContinuousClock()
        let start = clock.now
        let report = try #require(await manager.endShift())
        #expect(clock.now - start < .seconds(2))
        #expect(report.forcedStop)
        #expect(report.completed.isEmpty)
        #expect(status(db, id) == .paused)
        #expect(try AgentRepository(db).shifts().first?.status == .endedWithErrors)

        // The abandoned run is still "alive" in this process: a new shift must not start it a second time.
        _ = try await manager.startShift()
        try await Task.sleep(for: .milliseconds(200))
        #expect(runner.runCount("stuck") == 1)
        await manager.endShift()
    }

    @Test func endShiftCancelsALongStepAfterTheGracePeriod() async throws {
        let db = try makeDB()
        let id = try addTask(db, "slow")
        let runner = FakeRunner(db: db)
        runner.set("slow", .steps(1, delay: .seconds(30)))
        let manager = ShiftManager(database: db, runner: runner,
                                   timing: .init(grace: .milliseconds(200), killWait: .seconds(2), idlePoll: .milliseconds(20)))
        _ = try await manager.startShift()
        #expect(await eventually { runner.runCount("slow") == 1 })
        let report = try #require(await manager.endShift())
        #expect(report.forcedStop)
        #expect(status(db, id) == .paused)
        #expect(try TaskRepository(db).completedSteps(id).isEmpty)          // the cancelled step didn't count
    }

    @Test func aFailingTaskNeitherStopsTheShiftNorCountsAsDone() async throws {
        let db = try makeDB()
        let bad = try addTask(db, "bad")
        let good = try addTask(db, "good")
        let runner = FakeRunner(db: db)
        runner.set("bad", .failing)
        runner.set("good", .steps(2, delay: .milliseconds(10)))
        let manager = ShiftManager(database: db, runner: runner, timing: fast)
        _ = try await manager.startShift()
        #expect(await eventually { status(db, good) == .completed })
        let report = try #require(await manager.endShift())
        #expect(report.completed.map(\.id) == [good])
        #expect(report.unfinished.map(\.id) == [bad])
        #expect(report.blockers.first?.lastError == "boom")
        #expect(report.errors == ["bad — work"])
        #expect(status(db, bad) == .blocked)
    }

    @Test func pausingTheRunningTaskStopsItAfterItsStepAndResumeContinues() async throws {
        let db = try makeDB()
        let id = try addTask(db, "work")
        let runner = FakeRunner(db: db)
        runner.set("work", .steps(5, delay: .milliseconds(120)))
        let manager = ShiftManager(database: db, runner: runner, timing: fast)
        _ = try await manager.startShift()
        #expect(await eventually { runner.stepCount("work", "s0") == 1 })
        try await manager.pause(id)
        #expect(await eventually { status(db, id) == .paused })
        #expect(try TaskRepository(db).task(id)?.nextAction == NextAction.pausedByUser.rawValue)
        try await Task.sleep(for: .milliseconds(300))
        #expect(status(db, id) == .paused)                                   // stays paused while on shift

        try await manager.resume(id)
        #expect(await eventually { status(db, id) == .completed })
        for i in 0..<5 { #expect(runner.stepCount("work", "s\(i)") == 1) }
        await manager.endShift()
    }

    @Test func offShiftNothingRuns() async throws {
        let db = try makeDB()
        let id = try addTask(db, "queued")
        let runner = FakeRunner(db: db)
        let manager = ShiftManager(database: db, runner: runner, timing: fast)
        try await manager.prepareOnLaunch()
        try await Task.sleep(for: .milliseconds(150))
        #expect(runner.runCount("queued") == 0)
        #expect(status(db, id) == .pending)
        #expect(await manager.endShift() == nil)                            // ending without a shift is a no-op
    }
}

// MARK: - Crash & relaunch with the real import pipeline

@Suite(.timeLimit(.minutes(1))) struct ShiftRecoveryTests {
    @Test func quitMidTaskThenRelaunchResumesWithoutRepeatingCompletedSteps() async throws {
        let env = try Env()
        env.ai.configure {
            $0.transcribeJSON = #"{"unreadable":false,"blocks":[{"type":"paragraph","lang":"fa","text":"متن","confidence":0.95,"region":{"x":0.1,"y":0.1,"w":0.5,"h":0.1},"uncertainties":[]}]}"#
            $0.hangOnCall = ["transcribe": 3]                               // the app "dies" during the 3rd tile
        }
        let item = try env.imports.enqueue(fileAt: try env.makeBoardPDF())
        try env.imports.setDestination(item.id, env.newLesson())

        let first = ShiftManager(database: env.db, runner: env.pipeline(), timing: fast)
        _ = try await first.startShift()
        // Tiles run in parallel: the others finish while the 3rd hangs.
        #expect(await eventually(.seconds(20)) {
            guard let d = try? env.imports.detail(item.id), let t = d.item.taskId, d.segments.count > 3,
                  let done = try? TaskRepository(env.db).completedSteps(t) else { return false }
            return done.filter { $0.hasPrefix("settle:") }.count == d.segments.count - 1
        })
        let taskId = try #require(try env.imports.item(item.id)?.taskId)
        #expect(status(env.db, taskId) == .inProgress)
        let stepsBefore = try TaskRepository(env.db).completedSteps(taskId)
        // Quit/crash: the first manager is simply gone. Nothing was told to stop.

        env.ai.configure { $0.hangOnCall = [:] }
        let relaunched = ShiftManager(database: env.db, runner: env.pipeline(), timing: fast)
        let stale = try #require(try await relaunched.prepareOnLaunch())
        #expect(stale.interrupted)
        #expect(stale.completed.isEmpty)                                     // the import was not finished, so not reported done
        #expect(status(env.db, taskId) == .pending)

        _ = try await relaunched.startShift()
        #expect(await eventually(.seconds(20)) { (try? env.imports.item(item.id)?.status) == .approved })
        await relaunched.endShift()

        let tiles = env.ai.state.withLock { $0.transcribedTiles }
        let distinct = Set(tiles)
        #expect(distinct.count >= 3)
        // Every tile was transcribed once, except the one that was in flight when the app died (once more).
        #expect(tiles.count == distinct.count + 1)
        #expect(tiles.filter { $0 == tiles[2] }.count == 2)
        let stepsAfter = try TaskRepository(env.db).completedSteps(taskId)
        #expect(stepsBefore.isSubset(of: stepsAfter))
        #expect(env.ai.calls("route") == 0)                                  // never repeated (destination was chosen up front)
        let shifts = try AgentRepository(env.db).shifts()
        #expect(shifts.map(\.status) == [.ended, .interrupted])
    }
}

// MARK: - A real `claude` process that hangs is killed

@Suite(.timeLimit(.minutes(1))) struct ShiftProcessKillTests {
    static let script = #"""
    #!/bin/bash
    cat > /dev/null
    echo '{"type":"system","subtype":"init","model":"claude-opus-5-5","tools":["StructuredOutput"],"mcp_servers":[]}'
    sleep 60 & echo $! > "$FAKE_DIR/child.pid"
    wait
    """#

    /// A runner whose only step is one Claude Code call through the real engine.
    struct EngineRunner: TaskRunner {
        let engine: ClaudeEngine
        let dir: URL
        func run(_ task: AgentTask, shouldStop: @escaping @Sendable () -> Bool) async {
            _ = try? await engine.structured(model: "claude-opus-5-5", system: "x", content: [.text("hi")], schema: "{}",
                                             workingDirectory: dir.appendingPathComponent("job"), timeout: 120)
        }
        func outline(_ task: AgentTask) async -> TaskOutline { TaskOutline(done: [], remaining: []) }
    }

    @Test func forcedEndKillsTheHungProcessGroup() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fake-claude-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let exe = dir.appendingPathComponent("claude")
        try Self.script.write(to: exe, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        let engine = ClaudeEngine(executable: exe, environmentOverrides: ["FAKE_DIR": dir.path], terminationGrace: 0.5, postResultGrace: 1)

        let db = try makeDB()
        let id = try addTask(db, "call")
        let manager = ShiftManager(database: db, runner: EngineRunner(engine: engine, dir: dir),
                                   timing: .init(grace: .milliseconds(300), killWait: .seconds(5), idlePoll: .milliseconds(20)))
        _ = try await manager.startShift()
        let pidFile = dir.appendingPathComponent("child.pid")
        #expect(await eventually { FileManager.default.fileExists(atPath: pidFile.path) })
        let pid = try #require(Int32(String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(kill(pid, 0) == 0)                                           // the child is running

        let report = try #require(await manager.endShift())
        #expect(report.forcedStop)
        #expect(await eventually(.seconds(3)) { kill(pid, 0) != 0 })         // whole process group is gone
        #expect(status(db, id) == .paused)
    }
}

/// Synchronous write (the async GRDB overload is picked inside async functions otherwise).
private func commitStep(_ db: AppDatabase, _ taskId: String, _ key: String) {
    try? db.writer.write { try TaskRepository.completeStep($0, taskId, key) }
}

@Suite(.timeLimit(.minutes(1))) struct ShiftLaneTests {
    @Test func anImportNeverWaitsBehindTeaching() async throws {
        let env = try Env()
        env.ai.configure { $0.transcribeJSON = twoBlocks; $0.hangOnCall = ["teach": 1] }   // the teaching job hangs
        // A lesson whose teaching pass is running (and stuck).
        let first = try env.imports.enqueue(fileAt: try env.makePNG(name: "a.png"))
        try env.imports.setDestination(first.id, env.newLesson())
        let manager = ShiftManager(database: env.db, runner: env.pipeline(), timing: fast)
        _ = try await manager.startShift()
        #expect(await eventually(.seconds(20)) { env.ai.calls("teach") == 1 })
        // Now the student imports a new file: it is read and filed while the teaching job is still running.
        let second = try env.imports.enqueue(fileAt: try env.makePNG(name: "b.png", seed: 4))
        try env.imports.setDestination(second.id, .newLesson(subjectId: env.subject.id, number: 9, title: "جلسه ۹"))
        #expect(await eventually(.seconds(20)) { (try? env.imports.item(second.id)?.status) == .approved })
        #expect(await manager.runningTaskIds.count >= 1)
        env.ai.configure { $0.hangOnCall = [:] }
        await manager.endShift()
    }
}
