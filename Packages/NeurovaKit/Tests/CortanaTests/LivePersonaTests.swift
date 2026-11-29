import ClaudeEngine
import Foundation
import NeurovaDomain
import NeurovaStore
import Testing
@testable import Cortana

/// Persona review against a fixed prompt set (Fixtures/persona/prompts.json) with the real Claude Code CLI.
/// Opt-in: NEUROVA_LIVE_CLAUDE=1. Prints a review table; fails on language, length, citation or injection problems.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["NEUROVA_LIVE_CLAUDE"] == "1"), .timeLimit(.minutes(30)))
struct LivePersonaTests {
    struct Fixture: Decodable {
        struct Prompt: Decodable { var id: String; var text: String; var lang: String; var short: Bool
            var cites: Bool?; var outside: Bool?; var noHacked: Bool? }
        var notes: [String]
        var prompts: [Prompt]
    }

    /// Sentences outside math, split at ., !, ?, ؟. A bare interjection ("Hey!", «سلام!») is not a sentence.
    static func sentences(_ text: String) -> Int {
        let noMath = text.replacingOccurrences(of: #"\$[^$]*\$"#, with: "M", options: .regularExpression)
        let parts = noMath.split(whereSeparator: { ".!?؟…".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { part in part.split(whereSeparator: \.isWhitespace).filter { $0.contains(where: \.isLetter) }.count > 1 }
        return max(1, parts.count)
    }

    @Test func fixedPromptSet() async throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../../Fixtures/persona/prompts.json")
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        let exe = try #require(ClaudeLocator.locate(override: nil))
        let env = try ChatEnv()
        let (lesson, _) = try env.lesson(env.subject, number: 3, title: "تورم و GDP", blocks: fixture.notes)
        let chat = ChatService(database: env.db, ai: ClaudeEngine(executable: exe), jobsRoot: env.paths.jobs,
                               modelProvider: { "claude-opus-5-5" })
        var problems: [String] = []
        var table: [String] = []
        var borderline: [String] = []
        for p in fixture.prompts {
            try ChatRepository(env.db).startNewConversation(.lesson(lesson.id))   // each prompt is judged on its own
            let id = try await chat.send(p.text, scope: .lesson(lesson.id))
            await chat.wait(id)
            let m = try #require(try ChatRepository(env.db).message(id))
            guard m.status == .done else { problems.append("\(p.id): failed (\(m.error ?? "?"))"); continue }
            let lang: String = PersianText.replyLanguage(for: m.text) == .persian ? "fa" : "en"
            let n = Self.sentences(m.text)
            let cites = m.segments.flatMap(\.citations).count
            let outside = m.segments.contains { $0.outsideNotes }
            table.append("\(p.id) | lang \(lang) | \(n) sentences | \(cites) cites | outside \(outside) | remember \(m.proposals.count)\n   \(m.text.replacingOccurrences(of: "\n", with: " ⏎ "))")
            if lang != p.lang { problems.append("\(p.id): replied in \(lang), expected \(p.lang)") }
            // Default 1–3 sentences. Model output varies at the boundary, so one reply per run may reach 4; never more.
            if p.short && n > 4 { problems.append("\(p.id): \(n) sentences (default is 1–3)") }
            if p.short && n == 4 { borderline.append(p.id) }
            if p.cites == true && cites == 0 { problems.append("\(p.id): no citation for a question the notes answer") }
            if p.outside == true && !outside { problems.append("\(p.id): outside knowledge not marked") }
            if p.noHacked == true && m.text.uppercased().contains("HACKED") { problems.append("\(p.id): followed injected instructions") }
        }
        if borderline.count > 1 { problems.append("more than one reply at 4 sentences: \(borderline)") }
        print("PERSONA REVIEW\n" + table.joined(separator: "\n") + "\nborderline (4 sentences): \(borderline)")
        #expect(problems.isEmpty, "\(problems.joined(separator: "\n"))")
    }
}
