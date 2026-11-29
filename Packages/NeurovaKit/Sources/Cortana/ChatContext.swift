import Foundation
import NeurovaDomain
import NeurovaStore

/// The notes CORTANA sees for one chat answer, with short citation keys that map back to real blocks.
public struct ChatContext: Sendable {
    public struct Entry: Sendable, Equatable {
        public var key: String
        public var citation: ChatCitation
        public var text: String
        var lessonOrder: Int
        var order: Int
        var sectionTitle: String?
        var subjectName: String
    }
    /// The <notes> section sent to the model.
    public var notes: String
    /// Citation key → verified block.
    public var citations: [String: ChatCitation]
    /// True when not all notes fit and the most relevant ones were selected.
    public var truncated: Bool
}

/// Builds bounded, scope-specific note context. Selection is lexical (Persian-normalized tokens);
/// FTS-based retrieval replaces it in the search phase.
public enum ChatContextBuilder {
    public static let defaultBudget = 60_000

    struct LessonDoc {
        var lesson: Lesson
        var subjectName: String
        var reading: LessonReading
    }

    public static func build(database: AppDatabase, scope: ChatScope, query: String, budget: Int = defaultBudget) throws -> ChatContext {
        let docs = try lessons(database: database, scope: scope)
        var entries: [ChatContext.Entry] = []
        var counter = 0
        for (li, doc) in docs.enumerated() {
            guard let version = doc.reading.version else { continue }
            func cite(_ blockId: String, _ layer: ChatCitation.Layer) -> ChatCitation {
                ChatCitation(lessonId: doc.lesson.id, blockId: blockId, lessonNumber: doc.lesson.number, lessonTitle: doc.lesson.title, layer: layer)
            }
            func add(_ citation: ChatCitation, _ text: String, _ section: String?) {
                counter += 1
                entries.append(.init(key: "n\(counter)", citation: citation, text: text, lessonOrder: li, order: counter,
                                     sectionTitle: section, subjectName: doc.subjectName))
            }
            let enrichment = Dictionary(grouping: version.enrichment.blocks, by: \.anchorBlockId)
            let notes = Dictionary(grouping: doc.reading.notes.filter { $0.anchorBlockId != nil }, by: { $0.anchorBlockId ?? "" })
            for section in version.lecture.sections {
                for block in section.blocks {
                    let body = block.latex.map { "$\($0)$" + (block.text.isEmpty || block.text == $0 ? "" : " (\(block.text))") } ?? block.text
                    add(cite(block.id, .lecture), oneLine(body), section.title)
                    for e in enrichment[block.id] ?? [] {
                        add(cite(e.id, .enrichment), "(CORTANA's earlier explanation) " + oneLine(e.text), section.title)
                    }
                    for n in notes[block.id] ?? [] {
                        add(cite(n.id, .note), "(student's personal note) " + oneLine(n.body), section.title)
                    }
                }
            }
            for n in doc.reading.notes where n.anchorBlockId == nil || !version.lecture.blocks.contains(where: { $0.id == n.anchorBlockId }) {
                add(cite(n.id, .note), "(student's personal note) " + oneLine(n.body), nil)
            }
        }
        let selected = select(entries, query: query, budget: budget)
        return ChatContext(notes: render(selected, docs: docs, scope: scope),
                           citations: Dictionary(uniqueKeysWithValues: selected.map { ($0.key, $0.citation) }),
                           truncated: selected.count < entries.count)
    }

    static func lessons(database: AppDatabase, scope: ChatScope) throws -> [LessonDoc] {
        let content = LessonContentRepository(database)
        let library = LibraryRepository(database)
        func docs(subjectId: String) throws -> [LessonDoc] {
            guard let detail = try library.subjectDetail(subjectId) else { return [] }
            return try detail.lessons.compactMap { lesson in
                try content.reading(lesson.id).map { LessonDoc(lesson: lesson, subjectName: detail.subject.name, reading: $0) }
            }
        }
        switch scope {
        case .lesson(let id):
            guard let r = try content.reading(id) else { return [] }
            return [LessonDoc(lesson: r.lesson, subjectName: r.subjectName, reading: r)]
        case .subject(let id):
            return try docs(subjectId: id)
        case .global:
            let snapshot = try library.snapshot()
            return try snapshot.campuses.flatMap(\.terms).flatMap(\.subjects).flatMap { try docs(subjectId: $0.id) }
        }
    }

    /// Everything if it fits; otherwise the most relevant entries, then an even spread over lessons.
    static func select(_ entries: [ChatContext.Entry], query: String, budget: Int) -> [ChatContext.Entry] {
        func cost(_ e: ChatContext.Entry) -> Int { e.text.count + 8 }
        if entries.reduce(0, { $0 + cost($1) }) <= budget { return entries }

        let queryTokens = Set(ContentRules.tokens(query).filter { $0.count > 1 })
        var df: [String: Int] = [:]
        let tokenSets = entries.map { Set(ContentRules.tokens($0.text)) }
        for set in tokenSets { for t in set where queryTokens.contains(t) { df[t, default: 0] += 1 } }
        let n = Double(entries.count)
        let scores = tokenSets.map { set in
            set.intersection(queryTokens).reduce(0.0) { $0 + log(1 + n / Double(df[$1] ?? 1)) }
        }
        var chosen = Set<Int>()
        var used = 0
        for i in entries.indices.filter({ scores[$0] > 0 }).sorted(by: { scores[$0] > scores[$1] }) {
            // Take a hit with its neighbours: a formula without its heading is hard to explain.
            for j in [i - 1, i, i + 1] where entries.indices.contains(j) && !chosen.contains(j)
                && entries[j].lessonOrder == entries[i].lessonOrder {
                guard used + cost(entries[j]) <= budget * 3 / 4 else { break }
                chosen.insert(j); used += cost(entries[j])
            }
        }
        // Fill the rest round-robin across lessons, from the start of each lesson.
        let byLesson = Dictionary(grouping: entries.indices, by: { entries[$0].lessonOrder })
        var cursors = byLesson.mapValues { _ in 0 }
        var progressed = true
        while progressed {
            progressed = false
            for lesson in byLesson.keys.sorted() {
                guard let list = byLesson[lesson], let c = cursors[lesson], c < list.count else { continue }
                cursors[lesson] = c + 1
                progressed = true
                let i = list[c]
                guard !chosen.contains(i) else { continue }
                if used + cost(entries[i]) > budget { continue }
                chosen.insert(i); used += cost(entries[i])
            }
        }
        return chosen.sorted().map { entries[$0] }
    }

    static func render(_ entries: [ChatContext.Entry], docs: [LessonDoc], scope: ChatScope) -> String {
        var out = ""
        if case .lesson = scope {} else {
            // The outline lets CORTANA answer "which lessons…" even when some text was left out.
            out += "Lessons in scope:\n"
            for d in docs { out += "- \(d.subjectName) — lesson \(d.lesson.number): \(oneLine(d.lesson.title))\n" }
            out += "\n"
        }
        var lastLesson = -1
        var lastSection: String?? = .none
        for e in entries {
            if e.lessonOrder != lastLesson {
                let d = docs[e.lessonOrder]
                out += "\n=== \(d.subjectName) — lesson \(d.lesson.number): \(oneLine(d.lesson.title)) ===\n"
                lastLesson = e.lessonOrder
                lastSection = .none
            }
            if lastSection != .some(e.sectionTitle) {
                if let t = e.sectionTitle { out += "## \(oneLine(t))\n" }
                lastSection = .some(e.sectionTitle)
            }
            out += "[\(e.key)] \(e.text)\n"
        }
        return out
    }

    /// Keeps one entry per line and neutralizes our own delimiters inside note text.
    static func oneLine(_ s: String) -> String {
        s.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "</notes>", with: "</ notes>", options: .caseInsensitive)
            .replacingOccurrences(of: "<notes", with: "< notes", options: .caseInsensitive)
            .replacingOccurrences(of: "</conversation>", with: "</ conversation>", options: .caseInsensitive)
            .replacingOccurrences(of: "</memory>", with: "</ memory>", options: .caseInsensitive)
            .replacingOccurrences(of: "</message>", with: "</ message>", options: .caseInsensitive)
    }
}
