import Foundation
import NeurovaDomain
import NeurovaStore

/// Executes persistent agent tasks. `run` must commit each step's output together with its completion
/// and must stop between steps when `shouldStop` returns true (leaving the task `pending`).
public protocol TaskRunner: Sendable {
    func run(_ task: AgentTask, shouldStop: @escaping @Sendable () -> Bool) async
    /// Step keys done and still to do, for the task manager ("4 of 12 steps").
    func outline(_ task: AgentTask) async -> TaskOutline
}

public struct TaskOutline: Sendable, Equatable {
    public var done: [String]
    public var remaining: [String]
    public init(done: [String], remaining: [String]) { self.done = done; self.remaining = remaining }
    public var next: String? { remaining.first }
}

extension ImportPipeline: TaskRunner {
    public func outline(_ task: AgentTask) async -> TaskOutline {
        let done = (try? tasks.completedSteps(task.id)) ?? []
        let all: [String]
        switch task.kind {
        case "import":
            guard let item = try? imports.itemForTask(task.id) else { return TaskOutline(done: done.sorted(), remaining: []) }
            all = ((try? plan(for: item.id, completed: done)) ?? []).map(\.key)
        case "compose":
            all = ["compose"]
        case "cards":
            all = (studyPayload(task)?.lessonIds ?? []).map { "cards:\($0)" }
        case "quiz":
            all = ["quiz"]
        case "revision":
            all = ["revision"]
        default:
            all = []
        }
        return TaskOutline(done: all.filter { done.contains($0) }, remaining: all.filter { !done.contains($0) })
    }
}

/// Step keys in plain words for the task manager ("transcribe:<id>" → "transcribe").
public enum StepName {
    public static func kind(of key: String) -> String {
        key.split(separator: ":").first.map(String.init) ?? key
    }
}
