import Foundation
import NeurovaDomain

/// Words used by the game-like parts of the reader (localized by the app).
public struct GameLabels: Sendable {
    public var level: String, xp: String, checkpoint: String, correct: String, wrong: String
    public var finishTitle: String, finishBody: String, keyIdea: String, examTip: String, mistake: String
    /// Names of CORTANA's teaching kinds (EnrichmentKind raw value → label), the roadmap title, visual tool tips.
    public var kinds: [String: String], roadmap: String, editVisual: String, fixVisual: String
    public init(level: String = "Level", xp: String = "XP", checkpoint: String = "Checkpoint", correct: String = "Correct!",
                wrong: String = "Not quite", finishTitle: String = "Lesson complete!", finishBody: String = "You reached the end.",
                keyIdea: String = "Key idea", examTip: String = "Exam tip", mistake: String = "Common mistake") {
        self.level = level; self.xp = xp; self.checkpoint = checkpoint; self.correct = correct; self.wrong = wrong
        self.finishTitle = finishTitle; self.finishBody = finishBody; self.keyIdea = keyIdea; self.examTip = examTip; self.mistake = mistake
        self.kinds = [:]; self.roadmap = "Your path"; self.editVisual = "Edit"; self.fixVisual = "Ask CORTANA to fix"
    }
}

/// What the student already did in this lesson (from the activity log).
public struct ReaderGame: Sendable, Equatable {
    public var answered: [String: Bool]
    public var levelsDone: Set<String>
    public var finished: Bool
    public init(answered: [String: Bool] = [:], levelsDone: Set<String> = [], finished: Bool = false) {
        self.answered = answered; self.levelsDone = levelsDone; self.finished = finished
    }
    public static let xpLevel = 20, xpCorrect = 15, xpTried = 5, xpFinish = 50
    public var xp: Int {
        levelsDone.count * Self.xpLevel + answered.values.reduce(0) { $0 + ($1 ? Self.xpCorrect : Self.xpTried) } + (finished ? Self.xpFinish : 0)
    }
}

/// HTML for CORTANA's design layer. All text is escaped; formulas go to KaTeX through data attributes.
enum DesignHTML {
    typealias E = LessonHTML

    static func hud(levels: Int, game: ReaderGame, labels: GameLabels) -> String {
        """
        <div class="hud" dir="auto"><span class="xp">\(ClayArt.star(size: 22))<b id="xp">\(game.xp)</b> \(E.escape(labels.xp))</span>\
        <span class="lv">\(E.escape(labels.level)) <b id="lvdone">\(game.levelsDone.count)</b>/\(levels)</span>\
        <span class="bar"><i id="lvbar" style="width:\(levels == 0 ? 0 : game.levelsDone.count * 100 / levels)%"></i></span></div>
        """
    }

    static func levelHero(index: Int, title: String?, style: SectionStyle?, done: Bool, labels: ReaderLabels, game: GameLabels) -> String {
        let art = style?.art ?? .book
        let goal = style?.goal.map { "<p class=\"goal\" dir=\"auto\"><span class=\"badge\" dir=\"ltr\">✦ \(E.escape(labels.cortana))</span> \(E.inline($0))</p>" } ?? ""
        return """
        <div class="hero\(done ? " done" : "")"><div class="art tilt">\(ClayArt.svg(art, size: 92))</div>\
        <div class="hero-text"><span class="chip">\(E.escape(game.level)) \(index)</span><span class="check" aria-hidden="true">✓</span>\
        \(title.map { "<h2 dir=\"auto\">\(E.inline($0))</h2>" } ?? "")\(goal)</div></div>
        """
    }

    /// `formulaShown`: the anchor block already displays this formula, so only its parts are drawn.
    static func visual(_ v: Visual, labels: ReaderLabels, game: GameLabels, formulaShown: Bool = false, tools: Bool = true) -> String {
        // Edit by hand, or ask CORTANA to fix it (D66). Not in printed PDFs.
        let vtools = tools ? "<span class=\"vtools\" dir=\"ltr\"><button data-vact=\"edit\" title=\"\(E.attr(game.editVisual))\" aria-label=\"\(E.attr(game.editVisual))\">✐</button><button data-vact=\"fix\" title=\"\(E.attr(game.fixVisual))\" aria-label=\"\(E.attr(game.fixVisual))\">✦</button></span>" : ""
        let title = v.title.map { "<figcaption dir=\"auto\">\(E.inline($0))</figcaption>" } ?? ""
        let body: String
        switch v.kind {
        case .keyIdea, .examTip, .mistake:
            let (art, name): (ArtKey, String) = v.kind == .keyIdea ? (.bulb, game.keyIdea) : v.kind == .examTip ? (.target, game.examTip) : (.lightning, game.mistake)
            return """
            <aside class="callout c-\(v.kind.rawValue)" id="v-\(E.attr(v.id))" data-visual="\(E.attr(v.id))" dir="auto">\(vtools)<div class="art">\(ClayArt.svg(art, size: 54))</div>\
            <div><b class="ctitle">\(E.escape(v.title ?? name))</b><p dir="auto">\(E.inline(v.text ?? ""))</p></div></aside>\n
            """
        case .flow:
            body = "<ol class=\"flow\">" + v.items.map { "<li dir=\"auto\">\(itemHTML($0))</li>" }.joined() + "</ol>"
        case .timeline:
            body = "<ol class=\"timeline\">" + v.items.map { "<li dir=\"auto\"><span class=\"dot\"></span>\(itemHTML($0))</li>" }.joined() + "</ol>"
        case .cycle:
            let n = v.items.count
            body = "<div class=\"cycle n\(n)\"><svg class=\"ring\" viewBox=\"0 0 200 200\" aria-hidden=\"true\"><circle cx=\"100\" cy=\"100\" r=\"70\"/>"
                + (0..<n).map { i -> String in
                    let a = (Double(i) + 0.5) / Double(n) * 2 * .pi - .pi / 2
                    let x = 100 + 70 * cos(a), y = 100 + 70 * sin(a), deg = a * 180 / .pi + 90
                    return String(format: "<path d=\"M-6 -5L6 0L-6 5z\" transform=\"translate(%.1f %.1f) rotate(%.1f)\"/>", x, y, deg)
                }.joined() + "</svg>"
                + v.items.enumerated().map { i, item in
                    let a = Double(i) / Double(n) * 360
                    return "<div class=\"node\" style=\"--a:\(Int(a))deg\" dir=\"auto\">\(itemHTML(item))</div>"
                }.joined() + "</div>"
        case .hierarchy:
            let root = v.items[0], kids = v.items.dropFirst()
            body = "<div class=\"tree\"><div class=\"root\" dir=\"auto\">\(itemHTML(root))</div><div class=\"kids\">"
                + kids.map { "<div class=\"kid\" dir=\"auto\">\(itemHTML($0))</div>" }.joined() + "</div></div>"
        case .compare:
            let cols = v.columns ?? []
            body = "<div class=\"compare\" style=\"--cols:\(cols.count)\"><div class=\"cell corner\"></div>"
                + cols.enumerated().map { "<div class=\"cell head h\($0.offset)\" dir=\"auto\">\(E.inline($0.element))</div>" }.joined()
                + v.items.map { row in
                    "<div class=\"cell rowh\" dir=\"auto\">\(E.inline(row.label))</div>"
                        + (0..<cols.count).map { i in
                            let value = (row.values ?? []).indices.contains(i) ? row.values![i] : ""
                            return "<div class=\"cell\" dir=\"auto\">\(E.inline(value))</div>"
                        }.joined()
                }.joined() + "</div>"
        case .formulaParts:
            body = (formulaShown ? "" : "<div class=\"md big\" data-tex=\"\(E.attr(v.latex ?? ""))\"></div>") + "<div class=\"parts\">"
                + v.items.map { item in
                    let sym = item.latex.map { "<span class=\"m sym\" dir=\"ltr\" data-tex=\"\(E.attr($0))\"></span>" } ?? ""
                    return "<span class=\"part\" dir=\"auto\">\(sym)<span>\(E.inline(item.label))</span></span>"
                }.joined() + "</div>"
        case .chart:
            body = v.chart.map(chartSVG) ?? ""
        }
        return """
        <figure class="viz viz-\(v.kind.rawValue)" id="v-\(E.attr(v.id))" data-visual="\(E.attr(v.id))">\(vtools)\(title)\(body)\
        <span class="badge corner-badge"><bdi dir="ltr">✦ \(E.escape(labels.cortana))</bdi></span></figure>\n
        """
    }

    /// The lesson's learning path: one stop per section (click to jump), then "what comes next".
    static func roadmap(_ steps: [RoadmapStep], labels: GameLabels) -> String {
        guard !steps.isEmpty else { return "" }
        return "<nav class=\"roadmap\" dir=\"auto\"><b class=\"rm-title\">\(E.escape(labels.roadmap))</b><ol>"
            + steps.enumerated().map { i, s in
                let target = s.sectionId.map { " data-goto=\"\(E.attr($0))\"" } ?? ""
                return "<li\(target) dir=\"auto\"><span class=\"rm-dot\">\(i + 1)</span><span><b>\(E.inline(s.title))</b>"
                    + (s.detail.map { "<span class=\"det\">\(E.inline($0))</span>" } ?? "") + "</span></li>"
            }.joined() + "</ol></nav>\n"
    }

    static func itemHTML(_ item: VisualItem) -> String {
        let math = item.latex.map { " <span class=\"m\" dir=\"ltr\" data-tex=\"\(E.attr($0))\"></span>" } ?? ""
        return "<b>\(E.inline(item.label))</b>\(math)" + (item.detail.map { "<span class=\"det\">\(E.inline($0))</span>" } ?? "")
    }

    static func checkpoint(_ c: Checkpoint, answered: Bool?, game: GameLabels) -> String {
        let state = answered.map { $0 ? " answered right" : " answered wrong" } ?? ""
        let options = c.options.enumerated().map { i, o in
            let cls = answered != nil ? (i == c.answer ? " correct" : "") : ""
            return "<button class=\"opt\(cls)\" data-i=\"\(i)\" dir=\"auto\"\(answered != nil ? " disabled" : "")>\(E.inline(o))</button>"
        }.joined()
        return """
        <div class="checkpoint\(state)" id="c-\(E.attr(c.id))" data-cp="\(E.attr(c.id))" data-answer="\(c.answer)">\
        <div class="cp-head"><div class="art">\(ClayArt.svg(.puzzle, size: 44))</div><b>\(E.escape(game.checkpoint))</b>\
        <span class="cp-xp" dir="auto"><bdi dir="ltr">+\(ReaderGame.xpCorrect)</bdi> \(E.escape(game.xp))</span></div>\
        <p class="q" dir="auto">\(E.inline(c.question))</p><div class="opts">\(options)</div>\
        <p class="verdict ok">\(E.escape(game.correct))</p><p class="verdict no">\(E.escape(game.wrong))</p>\
        <p class="why" dir="auto">\(E.inline(c.explanation))</p></div>\n
        """
    }

    static func finish(game: ReaderGame, labels: GameLabels) -> String {
        """
        <div class="finish\(game.finished ? " unlocked" : "")" id="finish"><div class="art tilt">\(ClayArt.trophy(size: 120))</div>\
        <h2 dir="auto">\(E.escape(labels.finishTitle))</h2><p dir="auto">\(E.escape(labels.finishBody))</p>\
        <span class="chip" dir="auto"><bdi dir="ltr">+\(ReaderGame.xpFinish)</bdi> \(E.escape(labels.xp))</span><div class="confetti" aria-hidden="true">\
        \((0..<18).map { "<i style=\"--i:\($0)\"></i>" }.joined())</div></div>
        """
    }

    // MARK: Chart

    static func chartSVG(_ chart: ChartSpec) -> String {
        let pts = chart.series.flatMap(\.points)
        let xs = pts.map { $0[0] }, ys = pts.map { $0[1] }
        guard let minX = xs.min(), let maxX = xs.max(), let maxY0 = ys.max() else { return "" }
        let minY = min(0, ys.min() ?? 0), maxY = maxY0 == minY ? minY + 1 : maxY0
        let w = 320.0, h = 190.0, l = 34.0, b = 26.0, t = 12.0, r = 12.0
        func px(_ x: Double) -> Double { maxX == minX ? (l + w - r) / 2 : l + (x - minX) / (maxX - minX) * (w - l - r) }
        func py(_ y: Double) -> Double { h - b - (y - minY) / (maxY - minY) * (h - b - t) }
        let colors = ["#2F7BFF", "#FF6B6B", "#19C3B1", "#8B5CF6"]
        var s = "<svg class=\"chart\" viewBox=\"0 0 \(Int(w)) \(Int(h))\" role=\"img\">"
        s += "<path d=\"M\(l) \(t)V\(h - b)H\(w - r)\" class=\"axis\"/>"
        for (i, series) in chart.series.enumerated() {
            let c = colors[i % colors.count]
            if chart.style == .bar {
                let n = Double(chart.series.count), slot = (w - l - r) / Double(max(1, series.points.count)) / n
                for p in series.points {
                    let x = px(p[0]) - slot * n / 2 + slot * Double(i), y = py(p[1])
                    s += String(format: "<rect x=\"%.1f\" y=\"%.1f\" width=\"%.1f\" height=\"%.1f\" rx=\"4\" fill=\"%@\"/>",
                                x + 2, y, max(2, slot - 4), max(0, h - b - y), c)
                }
            } else {
                let d = series.points.sorted { $0[0] < $1[0] }.enumerated()
                    .map { String(format: "%@%.1f %.1f", $0.offset == 0 ? "M" : "L", px($0.element[0]), py($0.element[1])) }.joined()
                s += "<path d=\"\(d)\" fill=\"none\" stroke=\"\(c)\" stroke-width=\"4\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/>"
            }
        }
        if let xl = chart.xLabel { s += "<text x=\"\(w - r)\" y=\"\(h - 6)\" text-anchor=\"end\" class=\"lbl\">\(E.escape(xl))</text>" }
        if let yl = chart.yLabel { s += "<text x=\"\(l + 4)\" y=\"\(t + 10)\" class=\"lbl\">\(E.escape(yl))</text>" }
        s += "</svg>"
        if chart.series.count > 1 || !(chart.series.first?.name.isEmpty ?? true) {
            s += "<div class=\"legend\">" + chart.series.enumerated().map { i, se in
                "<span dir=\"auto\"><i style=\"background:\(colors[i % colors.count])\"></i>\(E.escape(se.name))</span>"
            }.joined() + "</div>"
        }
        return s
    }
}
