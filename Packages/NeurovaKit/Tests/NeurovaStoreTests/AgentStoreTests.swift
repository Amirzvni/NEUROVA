import Foundation
import GRDB
import NeurovaDomain
import Testing
@testable import NeurovaStore

private func freshDB(_ name: String = "agent") throws -> (AppDatabase, AppPaths) {
    let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)"))
    return (try AppDatabase.open(paths: paths).0, paths)
}

private func seedSubject(_ db: AppDatabase) throws -> (Subject, Lesson) {
    let lib = LibraryRepository(db)
    let c = try lib.save(Campus(name: "Uni"))
    let t = try lib.save(Term(campusId: c.id, name: "Fall"))
    let s = try lib.save(Subject(termId: t.id, name: "اقتصاد کلان"))
    let l = try lib.save(Lesson(subjectId: s.id, number: 1, title: "GDP"))
    return (s, l)
}

@Suite struct MigrationV5Tests {
    @Test func v4LibraryGainsAgentAndChatTablesWithDataIntact() throws {
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("mig5-\(UUID().uuidString)"))
        try paths.ensureDirectories()
        do {   // what 0.4.0 shipped
            let pool = try DatabasePool(path: paths.database.path)
            try AppDatabase.migrator.migrate(pool, upTo: "v4_lesson_content")
            try pool.write { db in
                try Campus(id: "c", name: "C").insert(db); try Term(id: "t", campusId: "c", name: "T").insert(db)
                try Subject(id: "s", termId: "t", name: "اقتصاد").insert(db)
                try db.execute(sql: """
                    INSERT INTO agent_task(id, kind, title, status, idempotency_key, created_at, updated_at)
                    VALUES ('k', 'import', 'notes.pdf', 'in_progress', 'x', ?, ?)
                    """, arguments: [Date(), Date()])
            }
            try pool.close()
        }
        let (db, report) = try AppDatabase.open(paths: paths)
        #expect(report.appliedMigrations.contains("v5_agent_chat"))
        #expect(try TaskRepository(db).task("k")?.title == "notes.pdf")
        let agent = AgentRepository(db)
        #expect(try agent.activeShift() == nil)
        #expect(try agent.memories().isEmpty)
        let thread = try ChatRepository(db).thread(for: .subject("s"))
        #expect(thread.scope == .subject("s"))
    }
}

@Suite struct LibraryLockTests {
    @Test func onlyOneHolderUntilReleased() throws {
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("lock-\(UUID().uuidString)"))
        var first: LibraryLock? = try LibraryLock.acquire(paths)
        #expect(throws: LibraryLockError.alreadyInUse) { try LibraryLock.acquire(paths) }   // flock is per open file
        #expect(first != nil)
        first = nil                                                                        // released (also on crash/exit)
        #expect(throws: Never.self) { _ = try LibraryLock.acquire(paths) }
    }
}

@Suite struct MemoryTests {
    @Test func saveNormalizeUpdateForget() throws {
        let (db, _) = try freshDB()
        let repo = AgentRepository(db)
        var item = try repo.saveMemory(MemoryItem(kind: .preference, content: "  توضيحات كوتاه می‌خواهد  ", source: .user))
        #expect(item.content == "توضیحات کوتاه می‌خواهد")             // ي/ك normalized, ZWNJ kept, trimmed
        item.content = "Prefers short explanations"
        try repo.saveMemory(item)
        #expect(try repo.memories().map(\.content) == ["Prefers short explanations"])
        #expect(throws: AgentRepositoryError.emptyMemory) { try repo.saveMemory(MemoryItem(kind: .fact, content: "   ", source: .user)) }
        #expect(throws: AgentRepositoryError.memoryTooLong) {
            try repo.saveMemory(MemoryItem(kind: .fact, content: String(repeating: "a", count: 301), source: .user))
        }
        try repo.forget(item.id)
        #expect(try repo.memories().isEmpty)
    }

    @Test func memorySurvivesReopen() throws {
        let (db, paths) = try freshDB()
        try AgentRepository(db).saveMemory(MemoryItem(kind: .goal, content: "Pass macro with 18+", source: .user))
        let (reopened, _) = try AppDatabase.open(paths: paths)
        #expect(try AgentRepository(reopened).memories().map(\.content) == ["Pass macro with 18+"])
    }
}

@Suite struct ChatStoreTests {
    @Test func eachScopeHasItsOwnPersistentThread() throws {
        let (db, paths) = try freshDB("chat")
        let (subject, lesson) = try seedSubject(db)
        let lib = LibraryRepository(db)
        let other = try lib.save(Subject(termId: subject.termId, name: "Statistics"))
        let chats = ChatRepository(db)
        let a = try chats.thread(for: .subject(subject.id))
        let b = try chats.thread(for: .subject(other.id))
        let l = try chats.thread(for: .lesson(lesson.id))
        let g = try chats.thread(for: .global)
        #expect(Set([a.id, b.id, l.id, g.id]).count == 4)
        #expect(try chats.thread(for: .subject(subject.id)).id == a.id)     // same live thread

        let (q, r) = try chats.addExchange(threadId: a.id, text: "GDP چيست؟")
        #expect(q.text == "GDP چیست؟")
        try chats.complete(r.id, segments: [ChatSegment(text: "جواب", citations: [], outsideNotes: false)], proposals: [], model: "m")
        _ = try chats.addExchange(threadId: b.id, text: "mean?")

        let (reopened, _) = try AppDatabase.open(paths: paths)
        let again = ChatRepository(reopened)
        #expect(try again.thread(for: .subject(subject.id)).id == a.id)
        #expect(try again.messages(a.id).map(\.text) == ["GDP چیست؟", "جواب"])
        #expect(try again.messages(b.id).first?.text == "mean?")
    }

    @Test func newConversationArchivesInsteadOfDeleting() throws {
        let (db, _) = try freshDB("chat")
        let chats = ChatRepository(db)
        let first = try chats.thread(for: .global)
        _ = try chats.addExchange(threadId: first.id, text: "hello")
        try chats.startNewConversation(.global)
        let second = try chats.thread(for: .global)
        #expect(second.id != first.id)
        #expect(try chats.archivedThreads(.global).map(\.id) == [first.id])
        #expect(try chats.messages(first.id).count == 2)
    }

    @Test func interruptedAnswersAreMarkedNotLost() throws {
        let (db, _) = try freshDB("chat")
        let chats = ChatRepository(db)
        let t = try chats.thread(for: .global)
        let (q, r) = try chats.addExchange(threadId: t.id, text: "explain inflation")
        #expect(try chats.recoverInterrupted() == 1)
        let msgs = try chats.messages(t.id)
        #expect(msgs.map(\.id) == [q.id, r.id])
        #expect(msgs[1].status == .failed && msgs[1].error == ChatFailure.interrupted.rawValue)
        try chats.markPending(r.id)
        #expect(try chats.message(r.id)?.status == .pending)
    }

    @Test func rejectsEmptyAndOverlongMessages() throws {
        let (db, _) = try freshDB("chat")
        let chats = ChatRepository(db)
        let t = try chats.thread(for: .global)
        #expect(throws: ChatRepositoryError.emptyMessage) { try chats.addExchange(threadId: t.id, text: "  \n") }
        #expect(throws: ChatRepositoryError.messageTooLong) { try chats.addExchange(threadId: t.id, text: String(repeating: "x", count: 4001)) }
    }

    @Test func memoryProposalNeedsTheStudentsYes() throws {
        let (db, _) = try freshDB("chat")
        let (subject, _) = try seedSubject(db)
        let chats = ChatRepository(db)
        let t = try chats.thread(for: .subject(subject.id))
        let (_, r) = try chats.addExchange(threadId: t.id, text: "I prefer English explanations")
        try chats.complete(r.id, segments: [ChatSegment(text: "Got it", citations: [], outsideNotes: false)],
                           proposals: [MemoryProposal(kind: .preference, content: "Prefers English explanations"),
                                       MemoryProposal(kind: .goal, content: "Wants an A")], model: nil)
        #expect(try AgentRepository(db).memories().isEmpty)                    // nothing saved by itself
        try chats.decideProposal(messageId: r.id, index: 0, save: true, subjectId: subject.id)
        try chats.decideProposal(messageId: r.id, index: 1, save: false, subjectId: subject.id)
        try chats.decideProposal(messageId: r.id, index: 0, save: true, subjectId: subject.id)   // idempotent
        let memories = try AgentRepository(db).memories()
        #expect(memories.map(\.content) == ["Prefers English explanations"])
        #expect(memories.first?.source == .chat && memories.first?.subjectId == subject.id)
        #expect(try chats.message(r.id)?.proposals.map(\.state) == [.saved, .dismissed])
    }

    @Test func lessonDeletionRemovesItsThread() throws {
        let (db, _) = try freshDB("chat")
        let (_, lesson) = try seedSubject(db)
        let chats = ChatRepository(db)
        let t = try chats.thread(for: .lesson(lesson.id))
        _ = try chats.addExchange(threadId: t.id, text: "q")
        let lib = LibraryRepository(db)
        try lib.trash(.lesson, id: lesson.id)
        try lib.deletePermanently(.lesson, id: lesson.id)
        #expect(try chats.messages(t.id).isEmpty)
    }
}

@Suite struct ShiftStoreTests {
    func task(_ db: AppDatabase, _ key: String, status: AgentTaskStatus, next: NextAction? = nil) throws -> String {
        try db.writer.write { d in
            let id = try TaskRepository.insert(d, kind: "import", title: key, idempotencyKey: key)
            try TaskRepository.update(d, id, status: status, nextAction: next?.rawValue)
            return id
        }
    }

    @Test func resumeEligibleNeverSkipsAStudentDecision() throws {
        let (db, _) = try freshDB("shift")
        let byShift = try task(db, "a", status: .paused, next: .resumeNextShift)
        let byUser = try task(db, "b", status: .paused, next: .pausedByUser)
        let login = try task(db, "c", status: .blocked, next: .login)
        let destination = try task(db, "d", status: .blocked, next: .chooseDestination)
        let queued = try task(db, "e", status: .pending)
        let done = try task(db, "f", status: .completed)
        let resumed = Set(try AgentRepository(db).resumeEligible())
        #expect(resumed == [byShift, login, queued])
        let tasks = TaskRepository(db)
        #expect(try tasks.task(byUser)?.status == .paused)
        #expect(try tasks.task(destination)?.status == .blocked)
        #expect(try tasks.task(done)?.status == .completed)
        #expect(try tasks.task(login)?.status == .pending)
    }

    @Test func reportIsBuiltFromFactsAndNeverCountsUnfinishedWork() throws {
        let (db, _) = try freshDB("shift")
        let agent = AgentRepository(db)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let shift = try agent.beginShift(now: t0)
        #expect(throws: AgentRepositoryError.shiftAlreadyActive) { try agent.beginShift(now: t0) }
        let done = try task(db, "done", status: .pending)
        let half = try task(db, "half", status: .pending)
        let blocked = try task(db, "blocked", status: .blocked, next: .chooseDestination)
        try db.writer.write { d in
            try TaskRepository.completeStep(d, half, "ingest", now: t0.addingTimeInterval(10))
            try TaskRepository.completeStep(d, done, "ingest", now: t0.addingTimeInterval(20))
            try TaskRepository.update(d, done, status: .completed, now: t0.addingTimeInterval(30))
            try TaskRepository.update(d, half, status: .inProgress, now: t0.addingTimeInterval(40))
        }
        try TaskRepository(db).beginStep(half, "route", now: t0.addingTimeInterval(41))
        try TaskRepository(db).failStep(half, "route", error: "boom")
        try agent.saveMemory(MemoryItem(kind: .decision, content: "Keep lesson 3 separate", source: .user), now: t0.addingTimeInterval(50))

        try agent.pauseForNextShift(half, now: t0.addingTimeInterval(60))
        let report = try agent.closeShift(shift.id, status: .ended, now: t0.addingTimeInterval(70))
        #expect(report.completed.map(\.id) == [done])
        #expect(Set(report.unfinished.map(\.id)) == [half, blocked])
        #expect(report.unfinished.allSatisfy { $0.status != .completed })
        #expect(report.unfinished.first { $0.id == half }?.status == .paused)
        #expect(report.unfinished.first { $0.id == half }?.nextAction == NextAction.resumeNextShift.rawValue)
        #expect(report.blockers.map(\.id) == [blocked])
        #expect(report.stepsCompleted == 2)
        #expect(report.errors == ["half — route"])
        #expect(report.memoriesAdded == ["Keep lesson 3 separate"])
        let closed = try #require(try agent.shift(shift.id))
        #expect(closed.status == .endedWithErrors)                          // a step failed during the shift
        #expect(closed.report == report)
        #expect(try agent.activeShift() == nil)
        #expect(try agent.lastReport() == report)
    }

    @Test func interruptedShiftEndsAtItsLastRecordedWork() throws {
        let (db, _) = try freshDB("shift")
        let agent = AgentRepository(db)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let shift = try agent.beginShift(now: t0)
        let id = try task(db, "x", status: .pending)
        try TaskRepository(db).update(id, status: .inProgress, now: t0.addingTimeInterval(300))
        let report = try agent.closeShift(shift.id, status: .interrupted, now: t0.addingTimeInterval(86_400))
        #expect(report.interrupted)
        #expect(report.endedAt == t0.addingTimeInterval(300))
        #expect(try agent.shift(shift.id)?.status == .interrupted)
    }

    @Test func quitPausesRunningWorkAndClosesTheShift() throws {
        let (db, _) = try freshDB("shift")
        let agent = AgentRepository(db)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let shift = try agent.beginShift(now: t0)
        let id = try task(db, "running", status: .inProgress)
        try TaskRepository(db).beginStep(id, "transcribe:x", now: t0.addingTimeInterval(5))
        let report = try #require(try agent.closeOnQuit(now: t0.addingTimeInterval(10)))
        #expect(report.interrupted && report.forcedStop)
        #expect(report.completed.isEmpty)
        #expect(try TaskRepository(db).task(id)?.status == .paused)
        #expect(try TaskRepository(db).stepStatus(id, "transcribe:x") == .pending)
        #expect(try agent.shift(shift.id)?.status == .interrupted)
        #expect(try agent.closeOnQuit() == nil)                              // nothing open: no-op
        #expect(try agent.resumeEligible() == [id])                          // picked up again next shift
    }

    @Test func manualPauseAndResume() throws {
        let (db, _) = try freshDB("shift")
        let agent = AgentRepository(db)
        let id = try task(db, "x", status: .pending)
        try agent.pause(id)
        #expect(try TaskRepository(db).task(id)?.status == .paused)
        #expect(try TaskRepository(db).claimNext() == nil)                   // paused work is never picked up
        try agent.resume(id)
        #expect(try TaskRepository(db).task(id)?.status == .pending)
        #expect(try TaskRepository(db).claimNext(excluding: [id]) == nil)
        #expect(try TaskRepository(db).claimNext()?.id == id)
    }
}
