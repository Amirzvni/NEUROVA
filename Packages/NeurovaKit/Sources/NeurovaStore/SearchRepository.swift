import Foundation
import GRDB
import NeurovaDomain

public enum SearchKind: String, Codable, Sendable, CaseIterable {
    case campus, term, subject, lesson, block, enrichment, note, card, question, chat, memory, calendar
    case importItem = "import", examPrep = "exam_prep"
}

/// A piece of a snippet: original text, with matched words flagged.
public struct SnippetPart: Sendable, Equatable {
    public var text: String
    public var match: Bool
}

public struct SearchHit: Sendable, Equatable, Identifiable {
    public var id: String { "\(kind.rawValue):\(refId)" }
    public var kind: SearchKind
    public var refId: String
    public var subjectId: String?
    public var lessonId: String?
    /// Entity name (lesson title, subject name, card front, …).
    public var title: String
    /// Where it lives ("Macro · Lesson 3").
    public var context: String
    public var snippet: [SnippetPart]
    public var lessonNumber: Int?
    public var score: Double
}

/// A query: AND of prefix terms (plain search), or OR of term groups (CORTANA's rewrite).
public struct SearchQuery: Sendable, Equatable {
    public var groups: [[String]]          // each group: words that must all match; groups are alternatives
    public var kinds: Set<SearchKind>?
    public var subjectId: String?
    public init(groups: [[String]], kinds: Set<SearchKind>? = nil, subjectId: String? = nil) {
        self.groups = groups; self.kinds = kinds; self.subjectId = subjectId
    }

    /// Plain typed search: every word must match (as a prefix), after Persian normalization.
    public static func plain(_ text: String, kinds: Set<SearchKind>? = nil, subjectId: String? = nil) -> SearchQuery {
        SearchQuery(groups: [SearchText.terms(text)].filter { !$0.isEmpty }, kinds: kinds, subjectId: subjectId)
    }

    public var isEmpty: Bool { groups.allSatisfy(\.isEmpty) }
}

/// Normalization shared by indexing and querying, so «كتاب», «کتاب» and «ک‌تاب», or «۳» and «3», match.
public enum SearchText {
    public static func normalize(_ s: String) -> String { PersianText.searchKey(s) }

    /// What goes into the index: the normalized text, plus a ZWNJ-joined variant when the text has ZWNJ,
    /// so «می‌شود», «می شود» and «میشود» all find it.
    public static func indexForm(_ s: String) -> String {
        let base = normalize(s)
        guard s.unicodeScalars.contains("\u{200C}") else { return base }   // ZWNJ joins the previous character in Swift strings
        return base + "\n" + normalize(s.replacingOccurrences(of: "\u{200C}", with: ""))
    }

    /// Query words: normalized, split on anything that isn't a letter or digit.
    public static func terms(_ s: String) -> [String] {
        normalize(s).split { !($0.isLetter || $0.isNumber) }.map(String.init).filter { !$0.isEmpty }.prefix(12).map { $0 }
    }

    static func matchExpression(_ q: SearchQuery) -> String {
        let groups = q.groups.map { g in g.map { "\"\($0.replacingOccurrences(of: "\"", with: ""))\"*" }.joined(separator: " ") }
            .filter { !$0.isEmpty }
        return groups.count == 1 ? groups[0] : groups.map { "(\($0))" }.joined(separator: " OR ")
    }

    /// A short window of the original text around the first matching word, with matches flagged.
    public static func snippet(_ text: String, terms: [String], radius: Int = 9) -> [SnippetPart] {
        let words = text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).map(String.init)
        guard !words.isEmpty else { return [] }
        func matches(_ w: String) -> Bool {
            let n = normalize(w).split { !($0.isLetter || $0.isNumber) }.map(String.init)
            return n.contains { word in terms.contains { word.hasPrefix($0) } }
        }
        let first = words.firstIndex(where: matches) ?? 0
        let lo = max(0, first - radius), hi = min(words.count, first + radius + 1)
        var parts: [SnippetPart] = []
        if lo > 0 { parts.append(SnippetPart(text: "… ", match: false)) }
        for i in lo..<hi {
            let w = words[i] + (i < hi - 1 ? " " : "")
            if matches(words[i]) {
                parts.append(SnippetPart(text: w, match: true))
            } else if var last = parts.last, !last.match {
                last.text += w; parts[parts.count - 1] = last
            } else {
                parts.append(SnippetPart(text: w, match: false))
            }
        }
        if hi < words.count { parts.append(SnippetPart(text: " …", match: false)) }
        return parts
    }
}

public struct RelatedLesson: Sendable, Equatable, Identifiable {
    public var id: String { lessonId }
    public var lessonId: String
    public var number: Int
    public var title: String
    public var subjectName: String
    /// Distinctive words both lessons share (the reason they are linked).
    public var sharedTerms: [String]
    public var score: Double
}

/// The search index and its queries. The index is derived data: `rebuild()` recreates it from the source tables.
public struct SearchRepository: Sendable {
    let db: AppDatabase
    public init(_ db: AppDatabase) { self.db = db }

    /// Tables whose changes make the index stale.
    public static let sourceTables: Set<String> = [
        "campus", "term", "subject", "lesson", "lesson_version", "personal_note", "card", "quiz", "quiz_question",
        "chat_message", "agent_memory", "calendar_item", "import_item", "exam_prep",
    ]

    // MARK: Index

    /// Emits whenever any searchable source table changes (the index itself is not tracked, so rebuilding can't loop).
    public func observeSourceChanges() -> AsyncValueObservation<UUID> {
        ValueObservation.tracking(regions: Self.sourceTables.sorted().map { Table($0) }) { _ in UUID() }.values(in: db.writer)
    }

    @discardableResult
    public func rebuild() throws -> Int {
        try db.writer.write { db in
            try db.execute(sql: "DELETE FROM search_index")
            var n = 0
            func add(_ kind: SearchKind, _ ref: String, subject: String?, lesson: String?, title: String, body: String) throws {
                let display = body.isEmpty ? title : body
                try db.execute(sql: """
                    INSERT INTO search_index(kind, ref_id, subject_id, lesson_id, title, body, display) VALUES (?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [kind.rawValue, ref, subject, lesson, SearchText.indexForm(title), SearchText.indexForm(body), display])
                n += 1
            }
            // Live hierarchy only: anything in the Trash (itself or an ancestor) is not searchable.
            let liveSubjects = """
                SELECT s.id, s.name, t.id AS term_id, t.name AS term_name, c.id AS campus_id, c.name AS campus_name
                FROM subject s JOIN term t ON t.id = s.term_id JOIN campus c ON c.id = t.campus_id
                WHERE s.trashed_at IS NULL AND t.trashed_at IS NULL AND c.trashed_at IS NULL
                """
            for r in try Row.fetchAll(db, sql: "SELECT id, name FROM campus WHERE trashed_at IS NULL") {
                try add(.campus, r["id"], subject: nil, lesson: nil, title: r["name"], body: "")
            }
            for r in try Row.fetchAll(db, sql: "SELECT t.id, t.name FROM term t JOIN campus c ON c.id = t.campus_id WHERE t.trashed_at IS NULL AND c.trashed_at IS NULL") {
                try add(.term, r["id"], subject: nil, lesson: nil, title: r["name"], body: "")
            }
            let subjects = try Row.fetchAll(db, sql: liveSubjects)
            let live = Set(subjects.map { $0["id"] as String })
            for r in subjects { try add(.subject, r["id"], subject: r["id"], lesson: nil, title: r["name"], body: "") }

            let lessons = try Row.fetchAll(db, sql: "SELECT id, subject_id, number, title FROM lesson WHERE trashed_at IS NULL")
                .filter { live.contains($0["subject_id"]) }
            for l in lessons {
                let id: String = l["id"], sid: String = l["subject_id"]
                try add(.lesson, id, subject: sid, lesson: id, title: l["title"], body: "")
                guard let v = try LessonContentRepository.currentVersion(db, lessonId: id) else { continue }
                for b in v.lecture.blocks {
                    try add(.block, b.id, subject: sid, lesson: id, title: "", body: [b.text, b.latex].compactMap { $0 }.joined(separator: " "))
                }
                for e in v.enrichment.blocks { try add(.enrichment, e.id, subject: sid, lesson: id, title: "", body: e.text) }
                for n in try Row.fetchAll(db, sql: "SELECT id, body FROM personal_note WHERE lesson_id = ?", arguments: [id]) {
                    try add(.note, n["id"], subject: sid, lesson: id, title: "", body: n["body"])
                }
            }
            let liveLessons = Set(lessons.map { $0["id"] as String })
            for c in try Row.fetchAll(db, sql: "SELECT id, subject_id, lesson_id, front, back FROM card WHERE deleted_at IS NULL")
                where liveLessons.contains(c["lesson_id"]) {
                try add(.card, c["id"], subject: c["subject_id"], lesson: c["lesson_id"], title: c["front"], body: c["back"])
            }
            for q in try Row.fetchAll(db, sql: """
                SELECT x.id, x.prompt, x.options_json, x.answer_text, x.explanation, x.lesson_id, z.subject_id FROM quiz_question x
                JOIN quiz z ON z.id = x.quiz_id WHERE z.deleted_at IS NULL
                """) where liveLessons.contains(q["lesson_id"]) {
                let options = (try? JSONDecoder().decode([String].self, from: Data((q["options_json"] as String).utf8))) ?? []
                try add(.question, q["id"], subject: q["subject_id"], lesson: q["lesson_id"], title: q["prompt"],
                        body: (options + [q["answer_text"] ?? "", q["explanation"] ?? ""]).joined(separator: " "))
            }
            for m in try Row.fetchAll(db, sql: """
                SELECT m.id, m.text, t.lesson_id, COALESCE(t.subject_id, (SELECT subject_id FROM lesson WHERE id = t.lesson_id)) AS subject_id
                FROM chat_message m JOIN chat_thread t ON t.id = m.thread_id WHERE m.status = 'done' AND m.text != ''
                """) {
                if let sid = m["subject_id"] as String?, !live.contains(sid) { continue }
                try add(.chat, m["id"], subject: m["subject_id"], lesson: m["lesson_id"], title: "", body: m["text"])
            }
            for m in try Row.fetchAll(db, sql: "SELECT id, content, subject_id FROM agent_memory") {
                try add(.memory, m["id"], subject: m["subject_id"], lesson: nil, title: "", body: m["content"])
            }
            for c in try Row.fetchAll(db, sql: "SELECT id, subject_id, title, notes FROM calendar_item") {
                if let sid = c["subject_id"] as String?, !live.contains(sid) { continue }
                try add(.calendar, c["id"], subject: c["subject_id"], lesson: nil, title: c["title"], body: c["notes"])
            }
            for i in try Row.fetchAll(db, sql: "SELECT id, display_name FROM import_item WHERE status != 'discarded'") {
                try add(.importItem, i["id"], subject: nil, lesson: nil, title: i["display_name"], body: "")
            }
            for p in try Row.fetchAll(db, sql: "SELECT id, subject_id, title FROM exam_prep WHERE deleted_at IS NULL") where live.contains(p["subject_id"]) {
                try add(.examPrep, p["id"], subject: p["subject_id"], lesson: nil, title: p["title"], body: "")
            }
            return n
        }
    }

    // MARK: Query

    /// Ranked hits. Titles weigh more than body text; names and lessons get a small boost over single lines.
    public func search(_ q: SearchQuery, limit: Int = 60) throws -> [SearchHit] {
        guard !q.isEmpty else { return [] }
        let terms = q.groups.flatMap { $0 }
        return try db.writer.read { db in
            var sql = """
                SELECT i.kind, i.ref_id, i.subject_id, i.lesson_id, i.display, bm25(search_index, 0, 0, 0, 0, 3.0, 1.0, 0) AS rank,
                  s.name AS subject_name, l.number AS lesson_number, l.title AS lesson_title
                FROM search_index i LEFT JOIN subject s ON s.id = i.subject_id LEFT JOIN lesson l ON l.id = i.lesson_id
                WHERE search_index MATCH ?
                """
            var args: [DatabaseValueConvertible?] = [SearchText.matchExpression(q)]
            if let kinds = q.kinds, !kinds.isEmpty {
                sql += " AND i.kind IN (\(databaseQuestionMarks(count: kinds.count)))"
                args += kinds.map(\.rawValue).sorted()
            }
            if let sid = q.subjectId { sql += " AND i.subject_id = ?"; args.append(sid) }
            sql += " ORDER BY rank LIMIT ?"
            args.append(limit * 2)
            let rows = try Row.fetchAll(db, sql: sql, arguments: StatementArguments(args))
            let boost: [SearchKind: Double] = [.subject: 1.6, .lesson: 1.5, .examPrep: 1.4, .calendar: 1.3, .campus: 1.2, .term: 1.2, .card: 1.1]
            return rows.compactMap { r -> SearchHit? in
                guard let kind = SearchKind(rawValue: r["kind"]) else { return nil }
                let display: String = r["display"]
                let lessonTitle: String? = r["lesson_title"]
                let subjectName: String? = r["subject_name"]
                let title: String
                switch kind {
                case .block, .enrichment, .note, .chat: title = lessonTitle ?? subjectName ?? ""
                default: title = display
                }
                let number: Int? = r["lesson_number"]
                let context = [subjectName, number.map { "#\($0)" }].compactMap { $0 }.joined(separator: " · ")
                return SearchHit(kind: kind, refId: r["ref_id"], subjectId: r["subject_id"], lessonId: r["lesson_id"], title: title,
                                 context: context, snippet: SearchText.snippet(display, terms: terms), lessonNumber: number,
                                 score: -(r["rank"] as Double) * (boost[kind] ?? 1))
            }
            .sorted { $0.score > $1.score }
            .prefix(limit).map { $0 }
        }
    }

    // MARK: Related lessons

    static let stopwords: Set<String> = [
        "the", "and", "for", "with", "that", "this", "from", "are", "was", "not", "but", "have", "has",
        "که", "از", "به", "در", "با", "را", "این", "آن", "است", "هست", "می", "ها", "های", "یا", "هم", "تا", "برای", "اگر",
        "بر", "شود", "شده", "کرد", "کند", "یک", "بین", "ولی", "پس", "چه", "چی", "نه", "باید", "میشه", "بعد", "قبل",
    ]

    /// Other lessons that share this lesson's distinctive words (tf-idf over lecture lines). Local, no AI.
    public func relatedLessons(_ lessonId: String, limit: Int = 5) throws -> [RelatedLesson] {
        try db.writer.read { db in
            let bodies = try String.fetchAll(db, sql: "SELECT body FROM search_index WHERE kind = 'block' AND lesson_id = ?", arguments: [lessonId])
            guard !bodies.isEmpty else { return [] }
            var tf: [String: Int] = [:]
            for b in bodies {
                for w in b.split(whereSeparator: { !($0.isLetter || $0.isNumber) }) where w.count >= 3 && !w.allSatisfy(\.isNumber) {
                    let s = String(w); if !Self.stopwords.contains(s) { tf[s, default: 0] += 1 }
                }
            }
            let lessonCount = max(1, try Int.fetchOne(db, sql: "SELECT COUNT(DISTINCT lesson_id) FROM search_index WHERE kind = 'block'") ?? 1)
            guard lessonCount > 1 else { return [] }
            var scored: [(term: String, idf: Double, lessons: Set<String>, weight: Double)] = []
            for (term, count) in tf.sorted(by: { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }).prefix(40) {
                let others = Set(try String.fetchAll(db, sql: """
                    SELECT DISTINCT lesson_id FROM search_index WHERE kind = 'block' AND search_index MATCH ? AND lesson_id != ?
                    """, arguments: ["body: \"\(term)\"", lessonId]))
                let df = others.count + 1
                guard df < lessonCount || lessonCount <= 2 else { continue }   // a word in every lesson links nothing
                let idf = log(Double(lessonCount + 1) / Double(df))
                scored.append((term, idf, others, Double(count) * idf))
            }
            let top = scored.sorted { $0.weight > $1.weight }.prefix(15)
            var byLesson: [String: (score: Double, terms: [String])] = [:]
            for t in top { for l in t.lessons { byLesson[l, default: (0, [])].score += t.idf; byLesson[l, default: (0, [])].terms.append(t.term) } }
            return try byLesson.filter { $0.value.terms.count >= 2 }
                .sorted { $0.value.score != $1.value.score ? $0.value.score > $1.value.score : $0.key < $1.key }
                .prefix(limit)
                .compactMap { id, v -> RelatedLesson? in
                    guard let r = try Row.fetchOne(db, sql: """
                        SELECT l.number, l.title, s.name FROM lesson l JOIN subject s ON s.id = l.subject_id WHERE l.id = ?
                        """, arguments: [id]) else { return nil }
                    return RelatedLesson(lessonId: id, number: r["number"], title: r["title"], subjectName: r["name"],
                                         sharedTerms: Array(v.terms.prefix(4)), score: v.score)
                }
        }
    }
}
