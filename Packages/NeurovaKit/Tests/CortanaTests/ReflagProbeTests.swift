import ClaudeEngine
import Foundation
import NeurovaDomain
import NeurovaStore
import Testing
@testable import Cortana

/// Opt-in: recompute flags for an existing (test) library with the current rules — no AI calls.
/// NEUROVA_REFLAG_ROOT=/path/to/data-root swift test --filter ReflagProbeTests
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NEUROVA_REFLAG_ROOT"] != nil))
struct ReflagProbeTests {
    @Test func recomputeFlags() throws {
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["NEUROVA_REFLAG_ROOT"]!)
        let (db, _) = try AppDatabase.open(paths: AppPaths(root: root))
        let repo = ImportRepository(db)
        for row in try repo.inbox() {
            guard let d = try repo.detail(row.id) else { continue }
            var counts: [FlagKind: Int] = [:]
            var mismatches: [String] = []
            for s in d.segments {
                let first = d.transcriptions[s.id]?[1] ?? []
                let second = d.transcriptions[s.id]?[2] ?? []
                let readings = Dictionary(uniqueKeysWithValues: second.map { ($0.id, (reading: $0.text, note: $0.uncertainties.first?.reason)) })
                for f in FlagBuilder.flags(segmentId: s.id, blocks: first, unreadable: d.transcriptions[s.id]?[9] != nil, secondReadings: readings) {
                    counts[f.kind, default: 0] += 1
                    if f.kind == .mathMismatch { mismatches.append("\(f.blockId ?? "-"): \(f.candidates)") }
                }
            }
            print("REFLAG \(d.item.displayName): before=\(d.flags.count) after=\(counts.values.reduce(0, +)) \(counts.map { "\($0.key.rawValue)=\($0.value)" }.sorted())")
            mismatches.forEach { print("  MISMATCH \($0)") }
        }
    }
}

/// Opt-in, live: re-transcribe a sample of segments of a COPY of a test library with the current prompt,
/// and compare uncertainty/flag counts before vs after.
/// NEUROVA_LIVE_CLAUDE=1 NEUROVA_RETRANSCRIBE_ROOT=/copy swift test --filter RetranscribeProbeTests
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NEUROVA_LIVE_CLAUDE"] == "1"
                && ProcessInfo.processInfo.environment["NEUROVA_RETRANSCRIBE_ROOT"] != nil), .timeLimit(.minutes(30)))
struct RetranscribeProbeTests {
    @Test func sampleSegments() async throws {
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["NEUROVA_RETRANSCRIBE_ROOT"]!)
        let paths = AppPaths(root: root)
        let (db, _) = try AppDatabase.open(paths: paths)
        let repo = ImportRepository(db)
        let row = try #require(try repo.inbox().first)
        let before = try #require(try repo.detail(row.id))
        let sample = Array(stride(from: 0, to: before.segments.count, by: 7)).map { before.segments[$0] }
        func stats(_ d: ImportDetail, _ ids: Set<String>) -> (blocks: Int, uncertainties: Int, flags: Int) {
            let blocks = d.segments.filter { ids.contains($0.id) }.flatMap { d.transcriptions[$0.id]?[1] ?? [] }
            return (blocks.count, blocks.reduce(0) { $0 + $1.uncertainties.count }, d.flags.filter { ids.contains($0.segmentId) }.count)
        }
        let ids = Set(sample.map(\.id))
        let b = stats(before, ids)
        try await db.writer.write { db in
            for s in sample {
                try db.execute(sql: "DELETE FROM agent_task_step WHERE key IN (?, ?)", arguments: ["transcribe:\(s.id)", "verify:\(s.id)"])
                try db.execute(sql: "DELETE FROM segment_transcription WHERE segment_id = ?", arguments: [s.id])
            }
            try db.execute(sql: "DELETE FROM agent_task_step WHERE key = 'finalize'")
            try db.execute(sql: "UPDATE agent_task SET status = 'pending'")
            try db.execute(sql: "UPDATE import_item SET status = 'transcribing'")
        }
        let engine = ClaudeEngine(executable: try #require(ClaudeLocator.locate()))
        let pipeline = ImportPipeline(database: db, paths: paths, ai: engine, modelProvider: { "claude-opus-5-5" })
        await pipeline.runUntilIdle()
        let after = try #require(try repo.detail(row.id))
        let a = stats(after, ids)
        print("PROBE \(sample.count) segments — before: blocks=\(b.blocks) uncertainties=\(b.uncertainties) flags=\(b.flags) | after: blocks=\(a.blocks) uncertainties=\(a.uncertainties) flags=\(a.flags) | total flags now \(after.flags.count) status=\(after.item.status)")
        for s in sample { for blk in after.transcriptions[s.id]?[1] ?? [] { for u in blk.uncertainties {
            print("  ? [\(u.kind?.rawValue ?? "-")] «\(u.fragment)» \(u.reason) \(u.alternatives)")
        } } }
    }
}
