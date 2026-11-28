import NeurovaDomain
import Testing
@testable import NeurovaReader

private let labels = ReaderLabels(cortana: "CORTANA", yourNote: "Your note", source: "Source", addNote: "Note",
                                  highlight: "Highlight", definition: "Definition", example: "Example", diagram: "Diagram")

private func block(_ id: String, _ type: BlockType, _ text: String, latex: String? = nil) -> LectureBlock {
    LectureBlock(id: id, type: type, lang: .fa, text: text, latex: latex, sources: [])
}

@Suite struct LessonHTMLTests {
    @Test func userAndAIContentIsEscaped() {
        let html = LessonHTML.render(title: "<img src=x onerror=alert(1)>", subtitle: "s",
                                     lecture: LectureLayer(sections: [LessonSection(id: "s1", title: "\"><script>bad()</script>",
                                                                                     blocks: [block("b1", .paragraph, "a <b>bold</b> & 'q'")])]),
                                     enrichment: EnrichmentLayer(blocks: [EnrichmentBlock(id: "e1", anchorBlockId: "b1", kind: .explanation, text: "</div><script>x()</script>")]),
                                     notes: [ReaderNote(id: "n1", anchorBlockId: "b1", body: "<iframe>")],
                                     highlighted: [], labels: labels, prefs: ReaderPreferences(), uiRightToLeft: false)
        #expect(!html.contains("<img src=x"))
        #expect(!html.contains("<script>bad()"))
        #expect(!html.contains("<script>x()"))
        #expect(!html.contains("<iframe>"))
        #expect(html.contains("a &lt;b&gt;bold&lt;/b&gt; &amp; &#39;q&#39;"))
        #expect(html.contains("Content-Security-Policy"))
        #expect(!html.contains("http://") && !html.contains("https://"))
    }

    @Test func mathGoesToDataAttributesOnly() {
        let out = LessonHTML.inline(#"نرخ رشد $g = \frac{Y_1 - Y_0}{Y_0}$ و \$5"#)
        #expect(out.contains(#"<span class="m" dir="ltr" data-tex="g = \frac{Y_1 - Y_0}{Y_0}"></span>"#))
        #expect(out.contains("$5"))
        let tricky = LessonHTML.inline(#"$x"><script>alert(1)</script>$"#)
        #expect(!tricky.contains("<script>"))
        #expect(LessonHTML.inline("unclosed $x + 1") == "unclosed $x + 1")
    }

    @Test func layersAreDistinctAndOrdered() {
        let lecture = LectureLayer(sections: [LessonSection(id: "s", title: "GDP", blocks: [
            block("f", .formula, "GDP = C + I + G + (X − M)", latex: "GDP = C + I + G + (X - M)"),
            block("l1", .listItem, "C: مصرف"), block("l2", .listItem, "I: سرمایه‌گذاری"),
        ])])
        let html = LessonHTML.render(title: "t", subtitle: "s", lecture: lecture,
                                     enrichment: EnrichmentLayer(blocks: [EnrichmentBlock(id: "e", anchorBlockId: "f", kind: .explanation, text: "NX = X − M")]),
                                     notes: [ReaderNote(id: "n", anchorBlockId: "l1", body: "امتحان میاد")],
                                     highlighted: ["l2"], labels: labels, prefs: ReaderPreferences(), uiRightToLeft: true)
        let f = html.range(of: "id=\"b-f\"")!.lowerBound, e = html.range(of: "data-enrichment=\"e\"")!.lowerBound
        let l1 = html.range(of: "id=\"b-l1\"")!.lowerBound, n = html.range(of: "data-note=\"n\"")!.lowerBound
        #expect(f < e && e < l1 && l1 < n)
        #expect(html.contains(#"<div class="md" data-tex="GDP = C + I + G + (X - M)"></div>"#))
        #expect(html.components(separatedBy: "<ul>").count == 2)                 // consecutive list items share one list
        #expect(html.contains("block lecture t-list_item hl"))
        #expect(html.contains("dir=\"rtl\""))

        var prefs = ReaderPreferences(); prefs.showEnrichment = false
        let hidden = LessonHTML.render(title: "t", subtitle: "s", lecture: lecture,
                                       enrichment: EnrichmentLayer(blocks: [EnrichmentBlock(id: "e", anchorBlockId: "f", kind: .explanation, text: "NX")]),
                                       notes: [], highlighted: [], labels: labels, prefs: prefs, uiRightToLeft: true)
        #expect(!hidden.contains("data-enrichment=\""))
    }

    @Test func pipeTablesAndPrintMode() {
        let table = LessonHTML.tableHTML("| شاخص | مقدار |\n|---|---|\n| GDP | ۲۰۰ |")
        #expect(table?.contains("<th dir=\"auto\">شاخص</th>") == true)
        #expect(table?.contains("<td dir=\"auto\">۲۰۰</td>") == true)
        let html = LessonHTML.render(title: "t", subtitle: "s", lecture: LectureLayer(sections: [LessonSection(id: "s", title: nil, blocks: [block("p", .paragraph, "x")])]),
                                     enrichment: EnrichmentLayer(), notes: [], highlighted: [], labels: labels,
                                     prefs: ReaderPreferences(), uiRightToLeft: false, forPrint: true)
        #expect(!html.contains("data-act=\"source\""))
        #expect(html.contains("@page"))
    }
}

@Suite struct BidiAndLayoutTests {
    @Test func latinRunsInPersianAreIsolatedWithoutBreakingEntities() {
        let out = LessonHTML.inline("روش هزینه‌ای (GDP = C + G + I + NX) & «سود»")
        #expect(out.contains(#"<bdi dir="ltr">(GDP = C + G + I + NX)</bdi>"#))
        #expect(out.contains("&amp;"))
        #expect(!out.contains("<bdi dir=\"ltr\">amp"))
        #expect(LessonHTML.inline("plain English only") == "plain English only")
    }

    @Test func sectionTitleHeadingIsNotRepeatedAndPersianFormulaIsText() {
        let lecture = LectureLayer(sections: [LessonSection(id: "s", title: "بازار بر چه اساس حرکت می‌کنه؟", blocks: [
            LectureBlock(id: "h", type: .heading, lang: .fa, text: "بازار بر چه اساس حرکت می‌کنه؟", sources: []),
            LectureBlock(id: "f", type: .formula, lang: .mixed, text: "نرخ بهره ↓ = بیکاری ↓", latex: #"\text{نرخ بهره}\downarrow = \text{بیکاری}\downarrow"#, sources: []),
        ])])
        let html = LessonHTML.render(title: "t", subtitle: "s", lecture: lecture, enrichment: EnrichmentLayer(), notes: [],
                                     highlighted: [], labels: labels, prefs: ReaderPreferences(), uiRightToLeft: true)
        #expect(html.components(separatedBy: "بازار بر چه اساس").count == 2)   // once, as the section title
        #expect(html.contains("<span id=\"b-h\"></span>"))
        #expect(html.contains("class=\"formula-text\""))
        #expect(!html.contains(#"data-tex="\text{نرخ"#))
    }
}

@Suite struct OrphanNoteTests {
    @Test func notesForMissingBlocksAreStillShown() {
        let lecture = LectureLayer(sections: [LessonSection(id: "s", title: nil, blocks: [
            LectureBlock(id: "kept", type: .paragraph, lang: .fa, text: "x", sources: [])])])
        let html = LessonHTML.render(title: "t", subtitle: "s", lecture: lecture, enrichment: EnrichmentLayer(),
                                     notes: [ReaderNote(id: "n1", anchorBlockId: "gone-after-restore", body: "یادداشت مهم"),
                                             ReaderNote(id: "n2", anchorBlockId: "kept", body: "کنار بلوک")],
                                     highlighted: [], labels: labels, prefs: ReaderPreferences(), uiRightToLeft: true)
        #expect(html.contains("id=\"orphan-notes\""))
        #expect(html.contains("یادداشت مهم"))
        #expect(html.components(separatedBy: "data-note=\"n2\"").count == 2)    // anchored note shown once, in place
    }
}
