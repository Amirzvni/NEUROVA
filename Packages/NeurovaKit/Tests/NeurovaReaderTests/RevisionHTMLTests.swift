import Foundation
import NeurovaDomain
import NeurovaLearning
import Testing
@testable import NeurovaReader

@Suite struct RevisionHTMLTests {
    let doc = RevisionDoc(topics: [
        RevisionTopic(id: "t1", title: "تورم", excerpts: [
            RevisionExcerpt(source: StudySource(lessonId: "l", blockId: "b1"), lessonNumber: 3, text: "تورم یعنی <b>افزایش</b> قیمت‌ها", latex: nil),
            RevisionExcerpt(source: StudySource(lessonId: "l", blockId: "b2"), lessonNumber: 3, text: "GDP", latex: "GDP = C + I"),
        ], summary: "خلاصه‌ی کورتانا", summarySources: [], notes: [RevisionNote(lessonId: "l", noteId: "n", anchorBlockId: "b1", body: "یادداشت من")]),
        RevisionTopic(id: "t2", title: "Second", excerpts: [RevisionExcerpt(source: StudySource(lessonId: "l", blockId: "b3"), lessonNumber: 4, text: "x", latex: nil)],
                      summary: nil, summarySources: [], notes: []),
    ], linesIncluded: 3, linesTotal: 5)

    func labels() -> RevisionLabels {
        RevisionLabels(title: "Midterm", subtitle: "Practice material", cortana: "CORTANA", yourNote: "Your note", fromNotes: "From your notes",
                       coverage: "3 of 5 lines", priorities: ["t2": ("Missed 3 of 4", .high)], lessonChip: { "L\($0)" }, sourceHelp: "Open")
    }

    @Test func topicsFollowPriorityOrderAndLayersStaySeparate() {
        let html = RevisionHTML.render(doc, order: ["t2", "t1"], labels: labels(), prefs: ReaderPreferences(), uiRightToLeft: true)
        let second = html.range(of: "Second")!, first = html.range(of: "تورم</h2>")!
        #expect(second.lowerBound < first.lowerBound)
        #expect(html.contains("<p class=\"prio prio-high\" dir=\"auto\">Missed 3 of 4</p>"))
        #expect(html.contains("data-block=\"b2\"><div class=\"md\" data-tex=\"GDP = C + I\"></div>"))
        #expect(!html.contains("<b>") && html.contains("&lt;"))                // student text is escaped, never interpreted
        let excerpt = html.range(of: "data-block=\"b1\"")!, summary = html.range(of: "خلاصه‌ی کورتانا")!, note = html.range(of: "یادداشت من")!
        #expect(excerpt.lowerBound < summary.lowerBound && summary.lowerBound < note.lowerBound)
        #expect(html.contains("class=\"layer-enrichment\"") && html.contains("class=\"layer-note\""))
        #expect(html.contains(">L3</button>") && html.contains("3 of 5 lines"))
        #expect(html.contains("default-src 'none'"))
    }
}
