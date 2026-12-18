import ClaudeEngine
import Cortana
import Foundation
import NeurovaDomain
import NeurovaReader
import NeurovaStore
import os

extension AppModel {
    /// The running model, for the app delegate's quit hook.
    static weak var current: AppModel?

    // MARK: Lifecycle

    /// Creates CORTANA's shift manager and chat, closes anything left open by a quit or crash,
    /// and starts a shift if the student wants that on launch.
    func startAgent() async {
        guard let database, let paths, let pipeline, let ai = claudeAI, shiftManager == nil else { return }
        let manager = ShiftManager(database: database, runner: pipeline)
        shiftManager = manager
        chatService = ChatService(database: database, ai: ai, jobsRoot: paths.jobs,
                                  modelProvider: { [weak self] in await self?.modelForPipeline() })
        _ = try? ChatRepository(database).recoverInterrupted()
        do { try await manager.prepareOnLaunch() } catch { alertMessage = strings("shift.recoverFailed") }
        observeAgent(database)
        if autoStartShift { await startShift(show: false) }
    }

    private func observeAgent(_ db: AppDatabase) {
        agentObservers.forEach { $0.cancel() }
        let agent = AgentRepository(db)
        agentObservers = [
            Task { [weak self] in
                do { for try await lines in agent.observeTaskLines() { self?.taskLines = lines; await self?.refreshOutlines() } } catch {}
            },
            Task { [weak self] in
                do { for try await items in agent.observeMemories() { self?.memories = items } } catch {}
            },
            Task { [weak self] in
                do {
                    for try await list in agent.observeShifts() {
                        self?.shifts = list
                        self?.activeShift = list.first { $0.status == .active || $0.status == .ending }
                    }
                } catch {}
            },
        ]
    }

    private func refreshOutlines() async {
        guard let pipeline, let database else { return }
        let repo = TaskRepository(database)
        var outlines: [String: TaskOutline] = [:]
        for line in taskLines where line.status != .completed {
            if let task = try? repo.task(line.id) { outlines[line.id] = await pipeline.outline(task) }
        }
        taskOutlines = outlines
        runningTaskId = await shiftManager?.runningTaskId
        runningTaskIds = await shiftManager?.runningTaskIds ?? []
    }

    /// App quit: stop every `claude` process, pause running work and close the shift with a report.
    /// Synchronous on purpose; the app is about to exit.
    func prepareForQuit() {
        ClaudeEngine.terminateAllRunning()
        guard let database else { return }
        do { try AgentRepository(database).closeOnQuit() }
        catch { Logger(subsystem: "app.neurova", category: "app").error("closing the shift on quit failed") }
    }

    // MARK: Shift

    var isOnShift: Bool { activeShift != nil }

    func startShift(show: Bool = true) async {
        guard let shiftManager else { return }
        do {
            briefing = try await shiftManager.startShift()
            if show { cortanaTab = .overview; route = .cortana }
        } catch {
            alertMessage = strings("shift.startFailed")
        }
    }

    func endShift() async {
        guard let shiftManager, !shiftEnding else { return }
        shiftEnding = true
        let report = await shiftManager.endShift()
        shiftEnding = false
        briefing = nil
        presentedReport = report
        if report == nil, activeShift != nil { alertMessage = strings("shift.endFailed") }
    }

    func stopShiftNow() {
        Task { await shiftManager?.stopNow() }
    }

    func pauseTask(_ id: String) {
        Task {
            do { try await shiftManager?.pause(id) } catch { alertMessage = strings("error.saveFailed") }
        }
    }

    func resumeTask(_ id: String) {
        Task {
            do { try await shiftManager?.resume(id) } catch { alertMessage = strings("error.saveFailed") }
        }
    }

    // MARK: Memory

    /// Returns an error message, or nil when saved.
    func saveMemory(_ item: MemoryItem) -> String? {
        guard let database else { return strings("error.saveFailed") }
        do { try AgentRepository(database).saveMemory(item); return nil }
        catch AgentRepositoryError.emptyMemory { return strings("memory.empty") }
        catch AgentRepositoryError.memoryTooLong { return strings("memory.tooLong", strings.number(MemoryItem.maxLength)) }
        catch { return strings("error.saveFailed") }
    }

    func forgetMemory(_ id: String) {
        guard let database else { return }
        do { try AgentRepository(database).forget(id) } catch { alertMessage = strings("error.saveFailed") }
    }

    // MARK: Chat

    /// Returns an error message, or nil when sent.
    func sendChat(_ text: String, scope: ChatScope) async -> String? {
        guard let chatService else { return strings("error.saveFailed") }
        do { try await chatService.send(text, scope: scope); return nil }
        catch ChatRepositoryError.emptyMessage { return nil }
        catch ChatRepositoryError.messageTooLong { return strings("chat.tooLong", strings.number(ChatRepository.maxMessageLength)) }
        catch { return strings("error.saveFailed") }
    }

    func retryChat(_ messageId: String, scope: ChatScope) {
        Task {
            do { try await chatService?.retry(messageId, scope: scope) } catch { alertMessage = strings("error.saveFailed") }
        }
    }

    func cancelChat(_ messageId: String) {
        Task { await chatService?.cancel(messageId) }
    }

    func decideProposal(messageId: String, index: Int, save: Bool, scope: ChatScope) {
        guard let database else { return }
        let subjectId: String?
        switch scope {
        case .subject(let id): subjectId = id
        case .lesson(let id): subjectId = try? LibraryRepository(database).location(ofLesson: id)?.subjectId
        case .global: subjectId = nil
        }
        do { try ChatRepository(database).decideProposal(messageId: messageId, index: index, save: save, subjectId: subjectId) }
        catch { alertMessage = strings("error.saveFailed") }
    }

    func newConversation(_ scope: ChatScope) {
        guard let database else { return }
        do { try ChatRepository(database).startNewConversation(scope) } catch { alertMessage = strings("error.saveFailed") }
    }

    /// Opens the cited lesson and scrolls to the cited block.
    func openCitation(_ c: ChatCitation) {
        pendingAnchor = Self.anchor(for: c)
        openLesson(c.lessonId)
    }

    static func anchor(for c: ChatCitation) -> String {
        switch c.layer {
        case .lecture: "b-\(c.blockId)"
        case .enrichment: "e-\(c.blockId)"
        case .note: "n-\(c.blockId)"
        }
    }

    var chatLabels: ChatLabels {
        let s = strings
        return ChatLabels(
            you: s("chat.you"), cortana: "CORTANA", outside: s("chat.outside"), retry: s("import.retry"),
            remember: s("chat.remember"), dismiss: s("chat.dismiss"), saved: s("chat.remembered"),
            rememberPrompt: s("chat.rememberPrompt"), citationHelp: s("chat.citationHelp"),
            failure: { s(Self.failureKey($0)) },
            citation: { c in
                let base = s("chat.citeLesson", s.number(c.lessonNumber))
                switch c.layer {
                case .lecture: return base
                case .enrichment: return base + " ✦"
                case .note: return base + " ✎"
                }
            })
    }

    nonisolated static func failureKey(_ f: ChatFailure) -> String {
        switch f {
        case .notInstalled: "claude.notInstalled"
        case .notLoggedIn: "claude.notLoggedIn"
        case .usageLimited: "claude.usageLimited"
        case .model: "model.unavailable"
        case .offline: "claude.offline"
        case .timeout: "claude.timeout"
        case .invalid: "claude.invalidOutput"
        case .cancelled: "chat.cancelled"
        case .interrupted: "chat.interrupted"
        case .other: "chat.failed"
        }
    }

    // MARK: Words

    /// Plain-language "what happens next" for a task.
    func nextActionText(_ raw: String?, status: AgentTaskStatus) -> String {
        if let action = raw.flatMap(NextAction.init(rawValue:)) {
            switch action {
            case .chooseDestination: return strings("next.destination")
            case .confirmDuplicate: return strings("next.duplicate")
            case .retryAfterError: return strings("next.retry")
            case .pausedByUser: return strings("next.pausedByUser")
            case .resumeNextShift: return strings("next.nextShift")
            case .retryLater: return strings("next.retryLater")
            case .login: return strings("claude.notLoggedIn")
            case .install: return strings("claude.notInstalled")
            case .chooseModel, .noModel: return strings("next.model")
            }
        }
        switch status {
        case .pending: return isOnShift ? strings("next.queued") : strings("next.waitingForShift")
        case .inProgress: return strings("next.working")
        case .completed: return strings("next.done")
        case .blocked: return strings("next.retry")
        case .paused: return strings("next.pausedByUser")
        }
    }

    func statusText(_ status: AgentTaskStatus) -> String {
        switch status {
        case .pending: strings("task.status.pending")
        case .inProgress: strings("task.status.inProgress")
        case .completed: strings("task.status.completed")
        case .blocked: strings("task.status.blocked")
        case .paused: strings("task.status.paused")
        }
    }

    func stepText(_ key: String) -> String {
        switch StepName.kind(of: key) {
        case "ingest": strings("step.ingest")
        case "gate": strings("step.gate")
        case "route": strings("step.route")
        case "transcribe": strings("step.transcribe")
        case "verify": strings("step.verify")
        case "finalize": strings("step.finalize")
        case "compose": strings("step.compose")
        case "cards": strings("step.cards")
        case "quiz": strings("step.quiz")
        case "revision": strings("step.revision")
        default: key
        }
    }

    func taskKindText(_ kind: String) -> String {
        switch kind {
        case "import": strings("task.kind.import")
        case "compose": strings("task.kind.compose")
        case "cards": strings("task.kind.cards")
        case "quiz": strings("task.kind.quiz")
        case "revision": strings("task.kind.revision")
        case "teach": strings("task.kind.teach")
        case "refresh": strings("task.kind.refresh")
        default: kind
        }
    }
}
