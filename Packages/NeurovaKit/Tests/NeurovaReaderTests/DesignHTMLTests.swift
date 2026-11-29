import Foundation
import NeurovaDomain
import Testing
@testable import NeurovaReader

/// A synthetic lesson that uses every part of CORTANA's design layer.
func designSample() -> (LectureLayer, EnrichmentLayer) {
    func b(_ id: String, _ type: BlockType, _ text: String, latex: String? = nil) -> LectureBlock {
        LectureBlock(id: id, type: type, lang: .fa, text: text, latex: latex, sources: [])
    }
    let lecture = LectureLayer(sections: [
        LessonSection(id: "s1", title: "تولید ناخالص داخلی", blocks: [
            b("b1", .definition, "ارزش همه‌ی کالاها و خدمات نهایی تولیدشده در یک سال."),
            b("b2", .formula, "GDP = C + I + G + NX", latex: "GDP = C + I + G + NX"),
            b("b3", .listItem, "روش هزینه‌ای"), b("b4", .listItem, "روش درآمدی"),
        ]),
        LessonSection(id: "s2", title: "جریان دایره‌ای", blocks: [
            b("b5", .paragraph, "خانوارها نیروی کار می‌دهند و بنگاه‌ها کالا تولید می‌کنند."),
            b("b6", .paragraph, "تورم یعنی افزایش مداوم سطح عمومی قیمت‌ها."),
        ]),
    ])
    let design = DesignLayer(
        sections: ["s1": SectionStyle(art: .chartUp, accent: .blue, goal: "بفهمی GDP از چه اجزایی ساخته می‌شود."),
                   "s2": SectionStyle(art: .globe, accent: .teal, goal: "ببینی پول در اقتصاد چطور می‌چرخد.")],
        visuals: [
            Visual(id: "v1", anchorBlockId: "b2", kind: .formulaParts, title: "اجزای GDP", latex: "GDP = C + I + G + NX",
                   items: [VisualItem(label: "مصرف", latex: "C"), VisualItem(label: "سرمایه‌گذاری", latex: "I"),
                           VisualItem(label: "مخارج دولت", latex: "G"), VisualItem(label: "خالص صادرات", latex: "NX")]),
            Visual(id: "v2", anchorBlockId: "b3", kind: .compare, title: "دو روش محاسبه", columns: ["هزینه‌ای", "درآمدی"],
                   items: [VisualItem(label: "چه چیزی جمع می‌شود", values: ["مخارج", "درآمدها"]),
                           VisualItem(label: "فرمول", values: ["C+I+G+NX", "دستمزد+اجاره+سود"])]),
            Visual(id: "v3", anchorBlockId: "b5", kind: .cycle, title: "جریان دایره‌ای",
                   items: [VisualItem(label: "خانوار"), VisualItem(label: "بازار عوامل"), VisualItem(label: "بنگاه"), VisualItem(label: "بازار کالا")]),
            Visual(id: "v4", anchorBlockId: "b5", kind: .flow, title: "از کار تا مصرف",
                   items: [VisualItem(label: "نیروی کار", detail: "خانوار"), VisualItem(label: "تولید", detail: "بنگاه"), VisualItem(label: "مصرف")]),
            Visual(id: "v5", anchorBlockId: "b6", kind: .chart, title: "شکل کلی: قیمت در طول زمان",
                   chart: ChartSpec(style: .line, xLabel: "زمان", yLabel: "قیمت", series: [ChartSeries(name: "سطح قیمت", points: [[0, 1], [1, 2], [2, 2.6], [3, 3.8]])])),
            Visual(id: "v6", anchorBlockId: "b6", kind: .keyIdea, text: "تورم یعنی افزایش **مداوم**، نه یک‌باره."),
            Visual(id: "v7", anchorBlockId: "b1", kind: .hierarchy, title: "انواع کالا",
                   items: [VisualItem(label: "کالا"), VisualItem(label: "نهایی"), VisualItem(label: "واسطه‌ای")]),
            Visual(id: "v8", anchorBlockId: "b6", kind: .timeline, title: "مراحل",
                   items: [VisualItem(label: "افزایش تقاضا"), VisualItem(label: "بالا رفتن قیمت‌ها"), VisualItem(label: "تورم")]),
            Visual(id: "v9", anchorBlockId: "b6", kind: .examTip, text: "در امتحان «مداوم» را فراموش نکن."),
        ],
        checkpoints: [
            Checkpoint(id: "c1", anchorBlockId: "b4", question: "کدام جزء GDP نیست؟", options: ["مصرف", "کالای واسطه‌ای", "مخارج دولت"],
                       answer: 1, explanation: "کالای واسطه‌ای در GDP شمرده نمی‌شود."),
        ])
    return (lecture, EnrichmentLayer(blocks: [], design: design))
}

@Suite struct DesignHTMLTests {
    @Test func rendersEveryVisualKindAndTheGameParts() {
        let (lecture, enrichment) = designSample()
        let html = LessonHTML.render(title: "جلسه ۳", subtitle: "اقتصاد کلان", lecture: lecture, enrichment: enrichment, notes: [],
                                     highlighted: [], labels: .init(cortana: "CORTANA", yourNote: "n", source: "s", addNote: "a",
                                                                    highlight: "h", definition: "تعریف", example: "مثال", diagram: "نمودار"),
                                     prefs: ReaderPreferences(), uiRightToLeft: true,
                                     game: ReaderGame(answered: ["c1": true], levelsDone: ["s1"]))
        for kind in ["formulaParts", "compare", "cycle", "flow", "chart", "hierarchy", "timeline"] { #expect(html.contains("viz-\(kind)")) }
        #expect(html.contains("c-keyIdea") && html.contains("c-examTip"))
        #expect(html.contains("class=\"hero done\""))                       // level 1 already done
        #expect(html.contains("checkpoint answered right"))
        #expect(html.contains("id=\"xp\">\(ReaderGame.xpLevel + ReaderGame.xpCorrect)<"))
        #expect(html.contains("id=\"finish\""))
        // A visual anchored inside a list is drawn after the list, never inside <ul>.
        let ul = html.range(of: "</ul>")!.lowerBound, cmp = html.range(of: "viz-compare")!.lowerBound
        #expect(cmp > ul)
        if let out = ProcessInfo.processInfo.environment["NEUROVA_DESIGN_SAMPLE"] { try? html.write(toFile: out, atomically: true, encoding: .utf8) }
    }

    @Test func modelTextIsEscapedEverywhere() {
        var (lecture, enrichment) = designSample()
        enrichment.design?.visuals[3].items[0].label = "<script>alert(1)</script>"
        enrichment.design?.checkpoints[0].question = "<img src=x onerror=alert(1)>"
        let html = LessonHTML.render(title: "t", subtitle: "s", lecture: lecture, enrichment: enrichment, notes: [], highlighted: [],
                                     labels: .init(cortana: "C", yourNote: "n", source: "s", addNote: "a", highlight: "h",
                                                   definition: "d", example: "e", diagram: "g"),
                                     prefs: ReaderPreferences(), uiRightToLeft: true)
        #expect(!html.contains("<script>alert(1)"))
        #expect(!html.contains("<img src=x"))
    }

    @Test func printAndPlainLessonsHaveNoGameParts() {
        let (lecture, enrichment) = designSample()
        let labels = ReaderLabels(cortana: "C", yourNote: "n", source: "s", addNote: "a", highlight: "h", definition: "d", example: "e", diagram: "g")
        let print = LessonHTML.render(title: "t", subtitle: "s", lecture: lecture, enrichment: enrichment, notes: [], highlighted: [],
                                      labels: labels, prefs: ReaderPreferences(), uiRightToLeft: true, forPrint: true)
        #expect(!print.contains("class=\"hud\"") && !print.contains("data-cp=") && print.contains("viz-cycle"))
        let plain = LessonHTML.render(title: "t", subtitle: "s", lecture: lecture, enrichment: EnrichmentLayer(), notes: [], highlighted: [],
                                      labels: labels, prefs: ReaderPreferences(), uiRightToLeft: true)
        #expect(!plain.contains("class=\"hud\"") && !plain.contains("class=\"hero"))
    }

    @Test func validatorDropsWhatCannotBeDrawn() {
        #expect(DesignValidator.clean(Visual(id: "", anchorBlockId: "", kind: .cycle, items: [VisualItem(label: "a"), VisualItem(label: "b")])) == nil)
        #expect(DesignValidator.clean(Visual(id: "", anchorBlockId: "", kind: .keyIdea, text: "  ")) == nil)
        #expect(DesignValidator.clean(Visual(id: "", anchorBlockId: "", kind: .chart,
                                             chart: ChartSpec(style: .line, xLabel: nil, yLabel: nil, series: [ChartSeries(name: "x", points: [[1, .nan], [2]])]))) == nil)
        #expect(DesignValidator.clean(Checkpoint(id: "", anchorBlockId: "", question: "q", options: ["a", "a"], answer: 0, explanation: "")) == nil)
        #expect(DesignValidator.clean(Checkpoint(id: "", anchorBlockId: "", question: "q", options: ["a", "b"], answer: 2, explanation: "")) == nil)
        #expect(DesignValidator.clean(Checkpoint(id: "", anchorBlockId: "", question: "q", options: ["a", "b"], answer: 1, explanation: "e")) != nil)
    }
}

@Suite struct ClayArtTests {
    @Test func everyArtIsWellFormedSVG() throws {
        var sheet = "<!doctype html><meta charset=utf-8><body style=\"margin:0;background:#FBFCFF;font:12px sans-serif\">" + ClayArt.defs
            + "<div style=\"display:grid;grid-template-columns:repeat(6,130px);gap:6px;padding:10px\">"
        for art in ArtKey.allCases {
            let svg = ClayArt.svg(art)
            #expect(svg.hasPrefix("<svg") && svg.hasSuffix("</svg>"))
            let doc = try XMLDocument(xmlString: svg)            // must parse as XML (no broken markup)
            #expect(doc.rootElement()?.name == "svg")
            sheet += "<div style=\"text-align:center\">\(svg)<div>\(art.rawValue)</div></div>"
        }
        _ = try XMLDocument(xmlString: ClayArt.trophy())
        if let out = ProcessInfo.processInfo.environment["NEUROVA_ART_SHEET"] { try sheet.write(toFile: out, atomically: true, encoding: .utf8) }
    }
}
