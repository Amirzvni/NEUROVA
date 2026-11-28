import Foundation
import Testing
@testable import NeurovaImport

/// Opt-in: runs local ingest on the user's real notes. Never committed data; output goes to a temp dir.
/// NEUROVA_PRIVATE_FIXTURES=/path/to/Fixtures-private NEUROVA_PROBE_OUT=/tmp/x swift test --filter PrivateFixtureTests
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NEUROVA_PRIVATE_FIXTURES"] != nil))
struct PrivateFixtureTests {
    @Test func ingestEveryPrivateFixture() throws {
        let env = ProcessInfo.processInfo.environment
        let src = URL(fileURLWithPath: env["NEUROVA_PRIVATE_FIXTURES"]!)
        let out = URL(fileURLWithPath: env["NEUROVA_PROBE_OUT"] ?? FileManager.default.temporaryDirectory.appendingPathComponent("probe-\(UUID())").path)
        let service = IngestService(originals: OriginalStore(root: out.appendingPathComponent("originals")),
                                    rendersRoot: out.appendingPathComponent("renders"))
        for file in try FileManager.default.contentsOfDirectory(at: src, includingPropertiesForKeys: nil) where !file.lastPathComponent.hasPrefix(".") {
            let start = Date()
            let r = try service.ingest(fileAt: file)
            print("FIXTURE \(file.lastPathComponent): \(r.original.format) pages=\(r.pages.count) segments=\(r.segmentCount) in \(String(format: "%.1f", Date().timeIntervalSince(start)))s")
            for p in r.pages { for s in p.segments {
                print("  p\(p.index)-s\(s.index) \(s.pixelWidth)x\(s.pixelHeight) rect=(\(String(format: "%.2f,%.2f %.2fx%.2f", s.rect.x, s.rect.y, s.rect.w, s.rect.h))) \(s.renderPath.path)")
            } }
            #expect(r.segmentCount > 0)
        }
    }
}
