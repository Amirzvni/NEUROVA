import Foundation
import NeurovaDomain
import NeurovaLearning

public struct RevisionLabels: Sendable {
    public enum Level: String, Sendable { case high, medium, low }
    public var title: String
    public var subtitle: String
    public var cortana: String
    public var yourNote: String
    public var fromNotes: String
    public var coverage: String
    /// Topic id → (reason shown under the title, priority level).
    public var priorities: [String: (text: String, level: Level)]
    /// "L3" chip text for a lesson number.
    public var lessonChip: @Sendable (Int) -> String
    public var sourceHelp: String

    public init(title: String, subtitle: String, cortana: String, yourNote: String, fromNotes: String, coverage: String,
                priorities: [String: (text: String, level: Level)], lessonChip: @escaping @Sendable (Int) -> String, sourceHelp: String) {
        self.title = title; self.subtitle = subtitle; self.cortana = cortana; self.yourNote = yourNote; self.fromNotes = fromNotes
        self.coverage = coverage; self.priorities = priorities; self.lessonChip = lessonChip; self.sourceHelp = sourceHelp
    }
}

/// The revision guide: topics in priority order; each quotes the student's lines verbatim (with links to the lesson),
/// then CORTANA's short summary (separate, labeled), then the student's own notes on those lines.
public enum RevisionHTML {
    public static func render(_ doc: RevisionDoc, order: [String], labels: RevisionLabels, prefs: ReaderPreferences,
                              uiRightToLeft: Bool, forPrint: Bool = false) -> String {
        let byId = Dictionary(uniqueKeysWithValues: doc.topics.map { ($0.id, $0) })
        let ordered = order.compactMap { byId[$0] } + doc.topics.filter { !order.contains($0.id) }
        var body = "<header><h1 dir=\"auto\">\(LessonHTML.escape(labels.title))</h1><p class=\"sub\" dir=\"auto\">\(LessonHTML.escape(labels.subtitle))</p></header>\n"
        for (i, t) in ordered.enumerated() {
            body += "<section id=\"\(LessonHTML.attr(t.id))\">\n"
            body += "<h2 dir=\"auto\">\(i + 1). \(LessonHTML.inline(t.title))</h2>\n"
            if let p = labels.priorities[t.id] {
                body += "<p class=\"prio prio-\(p.level.rawValue)\" dir=\"auto\">\(LessonHTML.escape(p.text))</p>\n"
            }
            body += "<div class=\"from\" dir=\"auto\">\(LessonHTML.escape(labels.fromNotes))</div>\n"
            for e in t.excerpts {
                let chip = "<span class=\"tools-inline\"><button class=\"chip\" data-act=\"source\" title=\"\(LessonHTML.attr(labels.sourceHelp))\">\(LessonHTML.escape(labels.lessonChip(e.lessonNumber)))</button></span>"
                if let latex = e.latex {
                    body += "<div class=\"block excerpt\" data-block=\"\(LessonHTML.attr(e.source.blockId))\"><div class=\"md\" data-tex=\"\(LessonHTML.attr(latex))\"></div>\(chip)</div>\n"
                } else {
                    body += "<p class=\"block excerpt\" data-block=\"\(LessonHTML.attr(e.source.blockId))\" dir=\"auto\">\(LessonHTML.inline(e.text)) \(chip)</p>\n"
                }
            }
            if let s = t.summary {
                body += "<div class=\"layer-enrichment\" dir=\"auto\"><span class=\"badge\" dir=\"ltr\">✦ \(LessonHTML.escape(labels.cortana))</span> \(LessonHTML.inline(s))</div>\n"
            }
            for n in t.notes {
                body += "<div class=\"layer-note\" dir=\"auto\"><span class=\"badge\">\(LessonHTML.escape(labels.yourNote))</span> \(LessonHTML.inline(n.body))</div>\n"
            }
            body += "</section>\n"
        }
        body += "<p class=\"coverage\" dir=\"auto\">\(LessonHTML.escape(labels.coverage))</p>\n"
        let page = LessonHTML.page(body: body, prefs: prefs, uiRightToLeft: uiRightToLeft, forPrint: forPrint)
        return page.replacingOccurrences(of: "</style>", with: css + "</style>")
    }

    static let css = """
    .prio{display:inline-block;font-size:.8em;font-weight:600;border-radius:8px;padding:.15em .6em;margin:-.3rem 0 .6rem}
    .prio-high{background:rgba(255,122,89,.16);color:#D9533A}
    .prio-medium{background:rgba(255,194,61,.22);color:#9A6A00}
    .prio-low{background:rgba(25,201,168,.16);color:#0E8C74}
    .from{font-size:.72em;font-weight:700;letter-spacing:.03em;color:var(--muted);text-transform:uppercase;margin:.4rem 0 .2rem}
    .excerpt{border-inline-start:3px solid var(--rule);padding-inline-start:.7rem!important;margin-inline:0!important}
    .tools-inline{white-space:nowrap}
    .chip{border:none;background:var(--ai);color:var(--accent);border-radius:7px;font:inherit;font-size:.72em;font-weight:600;
      padding:.05em .45em;margin-inline-start:.3em;cursor:pointer;vertical-align:.1em}
    .coverage{color:var(--muted);font-size:.82em;margin-top:2.5rem;border-top:1px solid var(--rule);padding-top:.8rem}
    @media print{.chip{display:none}}
    """
}
