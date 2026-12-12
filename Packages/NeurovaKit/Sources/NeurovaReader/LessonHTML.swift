import Foundation
import NeurovaDomain

/// Reading preferences (persisted in settings).
public struct ReaderPreferences: Codable, Sendable, Equatable {
    public var fontSize: Double = 18
    public var lineHeight: Double = 1.8
    public var wideColumn = false
    public var theme: Theme = .auto
    public var showEnrichment = true
    public enum Theme: String, Codable, Sendable, CaseIterable { case auto, light, sepia, dark }
    public init() {}
}

/// Labels shown inside the page (localized by the app).
public struct ReaderLabels: Sendable {
    public var cortana: String, yourNote: String, source: String, addNote: String, highlight: String, definition: String, example: String, diagram: String
    public var edit: String
    public init(cortana: String, yourNote: String, source: String, addNote: String, highlight: String,
                definition: String, example: String, diagram: String, edit: String = "Edit") {
        self.cortana = cortana; self.yourNote = yourNote; self.source = source; self.addNote = addNote; self.highlight = highlight
        self.edit = edit
        self.definition = definition; self.example = example; self.diagram = diagram
    }
}

public struct ReaderNote: Sendable, Equatable {
    public var id: String, anchorBlockId: String?, body: String
    public init(id: String, anchorBlockId: String?, body: String) { self.id = id; self.anchorBlockId = anchorBlockId; self.body = body }
}

/// Builds the offline reader page. All user/AI text is HTML-escaped; math is passed to KaTeX via data attributes
/// (never innerHTML), with `trust: false`. The page loads nothing from the network (strict CSP).
public enum LessonHTML {
    public static func render(title: String, subtitle: String, lecture: LectureLayer, enrichment: EnrichmentLayer,
                              notes: [ReaderNote], highlighted: Set<String>, labels: ReaderLabels,
                              prefs: ReaderPreferences, uiRightToLeft: Bool, forPrint: Bool = false,
                              game: ReaderGame = ReaderGame(), gameLabels: GameLabels = GameLabels()) -> String {
        let enrichmentByAnchor = Dictionary(grouping: prefs.showEnrichment ? enrichment.blocks : [], by: \.anchorBlockId)
        let notesByAnchor = Dictionary(grouping: notes, by: { $0.anchorBlockId ?? "" })
        // CORTANA's design: section heroes are always drawn; her visuals and checkpoints follow the "show CORTANA" switch.
        let design = enrichment.design
        let visualsByAnchor = Dictionary(grouping: prefs.showEnrichment ? design?.visuals ?? [] : [], by: \.anchorBlockId)
        let checksByAnchor = Dictionary(grouping: prefs.showEnrichment && !forPrint ? design?.checkpoints ?? [] : [], by: \.anchorBlockId)
        let gamified = design != nil && !forPrint
        var body = design != nil ? ClayArt.defs : ""
        if gamified { body += DesignHTML.hud(levels: lecture.sections.count, game: game, labels: gameLabels) }
        body += "<header><h1 dir=\"auto\">\(inline(title))</h1><p class=\"sub\" dir=\"auto\">\(escape(subtitle))</p></header>\n"
        if prefs.showEnrichment, let steps = design?.roadmap { body += DesignHTML.roadmap(steps, labels: gameLabels) }
        for (_, note) in (notesByAnchor[""] ?? []).enumerated() { body += noteHTML(note, labels) }
        for (index, section) in lecture.sections.enumerated() {
            let style = design?.sections[section.id]
            if design != nil {
                body += "<section id=\"\(attr(section.id))\" class=\"level acc-\((style?.accent ?? Accent.allCases[index % Accent.allCases.count]).rawValue)\" data-level=\"\(attr(section.id))\">\n"
                body += DesignHTML.levelHero(index: index + 1, title: section.title, style: style,
                                             done: game.levelsDone.contains(section.id), labels: labels, game: gameLabels)
            } else {
                body += "<section id=\"\(attr(section.id))\">\n"
                if let t = section.title { body += "<h2 dir=\"auto\">\(inline(t))</h2>\n" }
            }
            var listOpen = false
            var afterList = ""      // visuals anchored inside a list are drawn right after the list
            for block in section.blocks {
                let isList = block.type == .listItem
                if isList && !listOpen { body += "<ul>\n"; listOpen = true }
                if !isList && listOpen { body += "</ul>\n" + afterList; listOpen = false; afterList = "" }
                defer {
                    let shownTex = (block.latex ?? (block.type == .formula ? block.text : "")).filter { !$0.isWhitespace }
                    let extra = (visualsByAnchor[block.id] ?? []).map {
                        DesignHTML.visual($0, labels: labels, game: gameLabels,
                                          formulaShown: !shownTex.isEmpty && $0.latex?.filter { !$0.isWhitespace } == shownTex, tools: !forPrint)
                    }.joined()
                        + (checksByAnchor[block.id] ?? []).map { DesignHTML.checkpoint($0, answered: game.answered[$0.id], game: gameLabels) }.joined()
                    if isList { afterList += extra } else { body += extra }
                }
                if block.type == .heading, let title = section.title,
                   PersianText.searchKey(title) == PersianText.searchKey(block.text) {
                    body += "<span id=\"b-\(attr(block.id))\"></span>\n"   // already shown as the section title; keep the anchor
                    continue
                }
                body += blockHTML(block, highlighted: highlighted.contains(block.id), labels: labels, forPrint: forPrint)
                for e in enrichmentByAnchor[block.id] ?? [] { body += enrichmentHTML(e, labels, inList: isList, kinds: gameLabels.kinds) }
                for n in notesByAnchor[block.id] ?? [] { body += noteHTML(n, labels, inList: isList) }
            }
            if listOpen { body += "</ul>\n" }
            body += afterList
            if gamified { body += "<span class=\"lv-end\" data-level=\"\(attr(section.id))\"></span>" }
            body += "</section>\n"
        }
        if gamified { body += DesignHTML.finish(game: game, labels: gameLabels) }
        // Notes whose block isn't in this version (e.g. after a restore or re-organization) must never disappear.
        let present = Set(lecture.blocks.map(\.id))
        let orphans = notes.filter { $0.anchorBlockId.map { !present.contains($0) } ?? false }
        if !orphans.isEmpty {
            body += "<section id=\"orphan-notes\"><h2 dir=\"auto\">\(escape(labels.yourNote))</h2>\n"
            for n in orphans { body += noteHTML(n, labels) }
            body += "</section>\n"
        }
        return page(body: body, prefs: prefs, uiRightToLeft: uiRightToLeft, forPrint: forPrint)
    }

    // MARK: Blocks

    static func blockHTML(_ b: LectureBlock, highlighted: Bool, labels: ReaderLabels, forPrint: Bool) -> String {
        let cls = "block lecture t-\(b.type.rawValue)" + (highlighted ? " hl" : "")
        let tools = forPrint ? "" : """
            <span class="tools" dir="ltr"><button data-act="source" title="\(attr(labels.source))" aria-label="\(attr(labels.source))">⌕</button>\
            <button data-act="note" title="\(attr(labels.addNote))" aria-label="\(attr(labels.addNote))">✎</button>\
            <button data-act="highlight" title="\(attr(labels.highlight))" aria-label="\(attr(labels.highlight))">★</button>\
            <button data-act="edit" title="\(attr(labels.edit))" aria-label="\(attr(labels.edit))">✐</button></span>
            """
        let content: String
        switch b.type {
        case .heading:
            content = "<h3 dir=\"auto\">\(inline(b.text))</h3>"
        case .formula where MathTextHeuristic.hasWords(b.latex ?? b.text):
            // Mostly Persian words with a few symbols (e.g. «نرخ بهره ↓ = بیکاری ↓»): typeset as text, not KaTeX,
            // which can't shape Persian well.
            content = "<p class=\"formula-text\" dir=\"auto\">\(inline(b.text))</p>"
        case .formula:
            let tex = b.latex ?? stripDollars(b.text)
            let showText = b.latex != nil && !b.text.isEmpty && MathTextHeuristic.hasWords(b.text)
            content = "<div class=\"md\" data-tex=\"\(attr(tex))\"></div>" + (showText ? "<p class=\"caption\" dir=\"auto\">\(inline(b.text))</p>" : "")
        case .definition:
            content = "<p dir=\"auto\"><span class=\"kind\">\(escape(labels.definition))</span> \(inline(b.text))</p>"
        case .example:
            content = "<p dir=\"auto\"><span class=\"kind\">\(escape(labels.example))</span> \(inline(b.text))</p>"
        case .diagram:
            content = "<p dir=\"auto\" class=\"diagram\"><span class=\"kind\">\(escape(labels.diagram))</span> \(inline(b.text))</p>"
        case .table:
            content = tableHTML(b.text) ?? "<p dir=\"auto\">\(inline(b.text))</p>"
        case .annotation:
            content = "<p dir=\"auto\" class=\"aside\">\(inline(b.text))</p>"
        default:
            content = "<p dir=\"auto\">\(inline(b.text))</p>" + (b.latex.map { "<div class=\"md\" data-tex=\"\(attr($0))\"></div>" } ?? "")
        }
        let tag = b.type == .listItem ? "li" : "div"
        return "<\(tag) class=\"\(cls)\" id=\"b-\(attr(b.id))\" data-block=\"\(attr(b.id))\" dir=\"auto\">\(tools)\(content)</\(tag)>\n"
    }

    static func enrichmentHTML(_ e: EnrichmentBlock, _ labels: ReaderLabels, inList: Bool = false, kinds: [String: String] = [:]) -> String {
        let tag = inList ? "li" : "div"
        let math = e.latex.map { "<div class=\"md\" data-tex=\"\(attr($0))\"></div>" } ?? ""
        // The teaching kinds (D65) get their own card and a name; the short ones stay a single line.
        let name = kinds[e.kind.rawValue].map { "<b class=\"tk-name\">\(escape($0))</b>" } ?? ""
        let long = e.text.count > 160 || e.text.contains("\n")
        return "<\(tag) class=\"layer-enrichment k-\(e.kind.rawValue)\(long ? " long" : "")\" id=\"e-\(attr(e.id))\" data-enrichment=\"\(attr(e.id))\" dir=\"auto\"><span class=\"badge\"><bdi dir=\"ltr\">✦ \(escape(labels.cortana))</bdi></span>\(name) \(inline(e.text))\(math)</\(tag)>\n"
    }

    static func noteHTML(_ n: ReaderNote, _ labels: ReaderLabels, inList: Bool = false) -> String {
        let tag = inList ? "li" : "div"
        return "<\(tag) class=\"layer-note\" id=\"n-\(attr(n.id))\" data-note=\"\(attr(n.id))\" dir=\"auto\"><span class=\"badge\">\(escape(labels.yourNote))</span> \(inline(n.body))</\(tag)>\n"
    }

    /// Markdown-style pipe tables ("| a | b |" lines) → HTML table.
    static func tableHTML(_ text: String) -> String? {
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard lines.count >= 2, lines.allSatisfy({ $0.contains("|") }) else { return nil }
        let rows = lines.filter { !$0.replacingOccurrences(of: "|", with: "").allSatisfy { "-: ".contains($0) } }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "|")).split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) } }
        guard let head = rows.first else { return nil }
        var html = "<table dir=\"auto\"><thead><tr>" + head.map { "<th dir=\"auto\">\(inline($0))</th>" }.joined() + "</tr></thead><tbody>"
        for r in rows.dropFirst() { html += "<tr>" + r.map { "<td dir=\"auto\">\(inline($0))</td>" }.joined() + "</tr>" }
        return html + "</tbody></table>"
    }

    // MARK: Inline text

    /// Escapes text, turns `$…$` into KaTeX spans and `**bold**` into <strong>.
    public static func inline(_ text: String) -> String {
        var out = ""
        var buffer = ""
        var inMath = false
        var i = text.startIndex
        while i < text.endIndex {
            let c = text[i]
            if c == "\\", text.index(after: i) < text.endIndex, text[text.index(after: i)] == "$" {
                buffer.append("$"); i = text.index(i, offsetBy: 2); continue
            }
            if c == "$" {
                if inMath {
                    out += "<span class=\"m\" dir=\"ltr\" data-tex=\"\(attr(buffer))\"></span>"
                } else {
                    out += formatText(buffer)
                }
                buffer = ""; inMath.toggle()
            } else {
                buffer.append(c)
            }
            i = text.index(after: i)
        }
        out += inMath ? formatText("$" + buffer) : formatText(buffer)   // unclosed $ → literal
        return out
    }

    static func formatText(_ s: String) -> String {
        var t = escape(s)
        // In Persian text, isolate Latin/number/math runs (incl. surrounding parentheses) so they can't be torn apart,
        // e.g. «روش هزینه‌ای (GDP = C + G + I + NX)».
        if s.unicodeScalars.contains(where: { (0x0600...0x06FF).contains($0.value) }) {
            // The lookbehind keeps HTML entities (&amp; &#39; …) intact.
            t = t.replacingOccurrences(of: #"(?<![&#A-Za-z0-9])(?:[(\[]?[A-Za-z][A-Za-z0-9 +\-=*/^_.,:×−%]*[A-Za-z0-9)\]%]|[(\[]?[A-Za-z])"#,
                                       with: "<bdi dir=\"ltr\">$0</bdi>", options: .regularExpression)
        }
        t = t.replacingOccurrences(of: #"\*\*(.+?)\*\*"#, with: "<strong>$1</strong>", options: .regularExpression)
        return t.replacingOccurrences(of: "\n", with: "<br>")
    }

    static func stripDollars(_ s: String) -> String {
        s.trimmingCharacters(in: CharacterSet(charactersIn: "$ ").union(.whitespacesAndNewlines))
    }

    public static func escape(_ s: String) -> String {
        var r = ""
        r.reserveCapacity(s.count)
        for ch in s {
            switch ch {
            case "&": r += "&amp;"
            case "<": r += "&lt;"
            case ">": r += "&gt;"
            case "\"": r += "&quot;"
            case "'": r += "&#39;"
            default: r.append(ch)
            }
        }
        return r
    }

    static func attr(_ s: String) -> String { escape(s) }

    // MARK: Page

    static func page(body: String, prefs: ReaderPreferences, uiRightToLeft: Bool, forPrint: Bool) -> String {
        let themeAttr = prefs.theme == .auto ? "" : " data-theme=\"\(prefs.theme.rawValue)\""
        return """
        <!doctype html>
        <html lang="fa" dir="\(uiRightToLeft ? "rtl" : "ltr")"\(themeAttr)><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; font-src 'self'; img-src 'self' data:;">
        <link rel="stylesheet" href="Reader/katex/katex.min.css">
        <script src="Reader/katex/katex.min.js"></script>
        <style>\(css(prefs: prefs, forPrint: forPrint))</style></head>
        <body><article>
        \(body)
        </article>
        <script>\(script)</script></body></html>
        """
    }

    static func css(prefs: ReaderPreferences, forPrint: Bool) -> String {
        """
        @font-face{font-family:Vazirmatn;src:url("Vazirmatn-Regular.ttf");font-weight:400}
        @font-face{font-family:Vazirmatn;src:url("Vazirmatn-Medium.ttf");font-weight:500}
        @font-face{font-family:Vazirmatn;src:url("Vazirmatn-SemiBold.ttf");font-weight:600}
        @font-face{font-family:Vazirmatn;src:url("Vazirmatn-Bold.ttf");font-weight:700}
        :root{--bg:#FBFCFF;--fg:#14213D;--muted:#5E6B86;--rule:#E3E9F5;--accent:#2F7BFF;--ai:#EAF3FF;--ai-edge:#2F7BFF;
          --note:#FFF6D6;--note-edge:#E09F12;--hl:rgba(255,194,61,.32);--fs:\(prefs.fontSize)px;--lh:\(prefs.lineHeight);
          --measure:\(prefs.wideColumn ? 58 : 42)rem}
        @media (prefers-color-scheme: dark){:root:not([data-theme]){--bg:#0F1526;--fg:#E8EEFF;--muted:#9EAACB;--rule:#24304D;
          --ai:#14284D;--note:#3A2F10;--hl:rgba(255,194,61,.22)}}
        :root[data-theme=dark]{--bg:#0F1526;--fg:#E8EEFF;--muted:#9EAACB;--rule:#24304D;--ai:#14284D;--note:#3A2F10;--hl:rgba(255,194,61,.22)}
        :root[data-theme=sepia]{--bg:#F7F0E1;--fg:#3B2F22;--muted:#7A6A55;--rule:#E5D9C2;--ai:#EFE6D2;--note:#FBEFC5}
        :root[data-theme=light]{--bg:#FBFCFF;--fg:#14213D}
        html{background:var(--bg);color:var(--fg)}
        body{margin:0;font-family:Vazirmatn,-apple-system,"SF Pro Text",sans-serif;font-size:var(--fs);line-height:var(--lh);
          -webkit-font-smoothing:antialiased;text-rendering:optimizeLegibility}
        article{max-width:var(--measure);margin:0 auto;padding:\(forPrint ? "0" : "3rem 2rem 6rem")}
        header{margin-bottom:2rem;border-bottom:1px solid var(--rule);padding-bottom:1rem}
        h1{font-size:2em;line-height:1.25;margin:0 0 .3rem;font-weight:700}
        .sub{color:var(--muted);margin:0;font-size:.85em}
        h2{font-size:1.4em;margin:2.2rem 0 .8rem;line-height:1.35;font-weight:700}
        h3{font-size:1.15em;margin:1.4rem 0 .4rem;font-weight:600}
        p{margin:.5rem 0}
        ul{padding-inline-start:1.4rem;margin:.4rem 0}
        li{margin:.25rem 0}
        .block{position:relative;border-radius:8px;padding:.1rem .4rem;margin-inline:-.4rem;transition:background .15s}
        .block.hl{background:var(--hl)}
        .block.flash{outline:2px solid var(--accent)}
        .md{margin:.9rem 0;overflow-x:auto;overflow-y:hidden;direction:ltr;text-align:center;font-size:1.05em}
        .m{unicode-bidi:isolate;direction:ltr}
        .caption{color:var(--muted);text-align:center;font-size:.9em;margin-top:-.3rem}
        .formula-text{text-align:center;font-size:1.08em;margin:.9rem 0}
        .kind{display:inline-block;font-size:.72em;font-weight:600;color:var(--accent);border:1px solid var(--accent);
          border-radius:6px;padding:0 .4em;margin-inline-end:.35em;vertical-align:.12em}
        .diagram{font-style:italic;color:var(--muted)}
        .aside{color:var(--muted);font-size:.92em;border-inline-start:3px solid var(--rule);padding-inline-start:.7rem}
        table{border-collapse:collapse;margin:1rem 0;width:100%;font-size:.92em}
        th,td{border:1px solid var(--rule);padding:.4rem .6rem;text-align:start}
        th{background:var(--ai)}
        .layer-enrichment{background:var(--ai);border-inline-start:4px solid var(--ai-edge);border-radius:10px;
          padding:.55rem .8rem;margin:.6rem 0;font-size:.93em;list-style:none}
        .layer-note{background:var(--note);border-inline-start:4px solid var(--note-edge);border-radius:10px;
          padding:.55rem .8rem;margin:.6rem 0;font-size:.93em;cursor:pointer;list-style:none}
        .badge{font-size:.72em;font-weight:700;letter-spacing:.02em;margin-inline-end:.4em;opacity:.85}
        .layer-enrichment .badge{color:var(--ai-edge)}
        .layer-note .badge{color:var(--note-edge)}
        .tools{position:absolute;inset-inline-end:.3rem;top:-1.05rem;z-index:3;display:flex;flex-direction:row;gap:3px;padding:3px;
          border-radius:10px;background:var(--bg);box-shadow:0 3px 12px rgba(20,33,61,.18);opacity:0;pointer-events:none;transition:opacity .15s}
        .block:hover .tools,.tools:focus-within{opacity:1;pointer-events:auto}
        .block:hover{background:var(--ai)}
        .tools button{border:none;background:var(--ai);color:var(--accent);border-radius:6px;width:1.7rem;height:1.7rem;
          cursor:pointer;font-size:.8rem;padding:0}
        mark.find{background:#FFC23D;color:#14213D;border-radius:3px}
        \(designCSS)
        \(forPrint ? "@page{margin:18mm 16mm}.tools{display:none!important}.block{margin:0;padding:0}h2{break-after:avoid}.md,.layer-enrichment,.layer-note,table{break-inside:avoid}" : "")
        """
    }

    /// The game-like design: clay cards, levels, diagrams, checkpoints. Colours come from the NEUROVA palette.
    static let designCSS = """
    .layer-enrichment.long{padding:.8rem 1rem;line-height:1.75}
    .tk-name{display:inline-block;font-size:.78em;margin-inline-end:.35em;color:var(--ai-edge)}
    .k-overview{background:linear-gradient(135deg,rgba(47,123,255,.13),rgba(25,195,177,.10));border-inline-start-color:#2F7BFF}
    .k-deepDive{background:rgba(139,92,246,.10);border-inline-start-color:#8B5CF6}.k-deepDive .tk-name{color:#6A3FD1}
    .k-workedExample{background:rgba(25,195,177,.11);border-inline-start-color:#19C3B1}.k-workedExample .tk-name{color:#0E8F82}
    .k-analogy{background:rgba(255,194,61,.16);border-inline-start-color:#E09F12}.k-analogy .tk-name{color:#B8800A}
    .k-connection{background:rgba(47,123,255,.08);border-inline-start-color:#5E9BFF;border-inline-start-style:dashed}
    .k-pitfall{background:rgba(255,107,107,.11);border-inline-start-color:#FF6B6B}.k-pitfall .tk-name{color:#D94848}
    .k-summary{background:rgba(74,222,128,.13);border-inline-start-color:#22B35A}.k-summary .tk-name{color:#17863F}
    .roadmap{margin:0 0 2rem;padding:1rem 1.1rem;border-radius:20px;background:var(--ai);box-shadow:0 5px 0 rgba(47,123,255,.15)}
    .roadmap .rm-title{display:block;font-size:.85em;color:var(--accent);margin-bottom:.6rem}
    .roadmap ol{list-style:none;margin:0;padding:0;position:relative}
    .roadmap ol::before{content:"";position:absolute;inset-inline-start:.85rem;top:.9rem;bottom:.9rem;width:3px;border-radius:2px;
      background:linear-gradient(#2F7BFF,#19C3B1)}
    .roadmap li{position:relative;display:flex;gap:.7rem;align-items:flex-start;margin:.45rem 0;font-size:.9em}
    .roadmap li[data-goto]{cursor:pointer}
    .roadmap li[data-goto]:hover b{color:var(--accent)}
    .rm-dot{flex:none;width:1.75rem;height:1.75rem;border-radius:50%;display:grid;place-items:center;font-weight:800;font-size:.8em;
      color:#fff;background:#2F7BFF;box-shadow:0 3px 0 #1D56C9;position:relative}
    .vtools{position:absolute;top:.5rem;inset-inline-start:.6rem;display:flex;gap:3px;opacity:0;transition:opacity .15s;z-index:2}
    figure.viz:hover .vtools,.callout:hover .vtools,.vtools:focus-within{opacity:1}
    .vtools button{border:none;background:var(--bg);color:var(--accent);border-radius:7px;width:1.7rem;height:1.7rem;cursor:pointer;
      font-size:.8rem;padding:0;box-shadow:0 2px 6px rgba(20,33,61,.15)}
    .callout{position:relative}
    .acc-blue{--acc:#2F7BFF;--acc-lip:#1D56C9;--acc-soft:rgba(47,123,255,.12)}
    .acc-teal{--acc:#19C3B1;--acc-lip:#0E8F82;--acc-soft:rgba(25,195,177,.13)}
    .acc-coral{--acc:#FF6B6B;--acc-lip:#D94848;--acc-soft:rgba(255,107,107,.12)}
    .acc-sun{--acc:#E9A91A;--acc-lip:#B8800A;--acc-soft:rgba(255,194,61,.16)}
    .acc-violet{--acc:#8B5CF6;--acc-lip:#6A3FD1;--acc-soft:rgba(139,92,246,.12)}
    .acc-mint{--acc:#22B35A;--acc-lip:#17863F;--acc-soft:rgba(74,222,128,.14)}
    .hud{position:sticky;top:0;z-index:5;display:flex;align-items:center;gap:.9rem;padding:.55rem 1rem;margin:0 -1rem 1.2rem;
      background:color-mix(in srgb,var(--bg) 88%,transparent);backdrop-filter:blur(10px);-webkit-backdrop-filter:blur(10px);
      border-bottom:1px solid var(--rule);font-size:.82em;font-weight:600}
    .hud .xp{display:inline-flex;align-items:center;gap:.3rem;color:#B8800A}
    .hud .xp b{font-size:1.15em}
    .hud .bar{flex:1;height:.6rem;border-radius:1rem;background:var(--rule);overflow:hidden}
    .hud .bar i{display:block;height:100%;border-radius:1rem;background:linear-gradient(90deg,#19C3B1,#2F7BFF);transition:width .6s cubic-bezier(.2,.8,.2,1.2)}
    .hud .pop{animation:pop .5s}
    @keyframes pop{40%{transform:scale(1.35)}}
    section.level{margin:2.6rem 0 1rem}
    .hero{display:flex;gap:1.1rem;align-items:center;padding:1.1rem 1.2rem;margin:0 0 1.1rem;border-radius:22px;
      background:linear-gradient(135deg,var(--acc-soft),transparent 75%),var(--bg);border:1.5px solid var(--acc-soft);
      box-shadow:0 6px 0 var(--acc-soft),0 14px 28px rgba(20,33,61,.08);position:relative}
    .hero h2{margin:.25rem 0 .2rem;font-size:1.45em}
    .hero .goal{margin:0;color:var(--muted);font-size:.9em}
    .hero .goal .badge{color:var(--acc)}
    .chip{display:inline-block;font-size:.7em;font-weight:700;letter-spacing:.04em;color:#fff;background:var(--acc,#2F7BFF);
      border-radius:999px;padding:.12em .75em;box-shadow:0 3px 0 var(--acc-lip,#1D56C9)}
    .hero .check{position:absolute;inset-inline-end:1rem;top:1rem;width:1.9rem;height:1.9rem;border-radius:50%;display:grid;place-items:center;
      background:var(--rule);color:transparent;font-weight:800;transition:all .4s}
    .hero.done .check{background:#22B35A;color:#fff;box-shadow:0 3px 0 #17863F;transform:scale(1.05)}
    .art{flex:none;line-height:0}
    .tilt{transition:transform .25s ease;transform-style:preserve-3d;animation:float 5s ease-in-out infinite}
    .tilt:hover{transform:perspective(500px) rotateX(10deg) rotateY(-14deg) scale(1.06)}
    @keyframes float{50%{translate:0 -5px}}
    @media (prefers-reduced-motion: reduce){.tilt{animation:none}.hud .bar i{transition:none}}
    figure.viz{position:relative;margin:1.2rem 0;padding:1rem 1.1rem 1.1rem;border-radius:20px;background:var(--acc-soft,var(--ai));
      border:1.5px solid color-mix(in srgb,var(--acc,#2F7BFF) 25%,transparent);box-shadow:0 5px 0 color-mix(in srgb,var(--acc,#2F7BFF) 16%,transparent)}
    figure.viz figcaption{font-weight:700;margin:0 0 .7rem;font-size:.95em;color:var(--acc-lip,var(--fg));padding-inline-end:5.5rem}
    .corner-badge{position:absolute;top:.6rem;inset-inline-end:.8rem;font-size:.62em;color:var(--acc,#2F7BFF);opacity:.8}
    .viz b{font-weight:700}
    .det{display:block;font-size:.82em;color:var(--muted);margin-top:.15rem}
    .flow{list-style:none;display:flex;flex-wrap:wrap;gap:.5rem 1.6rem;padding:0;margin:0;align-items:stretch}
    .flow li{position:relative;flex:1 1 9rem;background:var(--bg);border-radius:14px;padding:.6rem .8rem;font-size:.9em;
      box-shadow:0 4px 0 color-mix(in srgb,var(--acc,#2F7BFF) 30%,transparent)}
    .flow li:not(:last-child)::after{content:"→";position:absolute;inset-inline-end:-1.3rem;top:50%;translate:0 -50%;color:var(--acc);font-weight:800}
    .flow li:not(:last-child):dir(rtl)::after{content:"←"}
    .timeline{list-style:none;margin:0;padding:0;position:relative}
    .timeline::before{content:"";position:absolute;inset-inline-start:.55rem;top:.4rem;bottom:.4rem;width:3px;border-radius:2px;background:var(--acc)}
    .timeline li{position:relative;padding-inline-start:2rem;margin:.55rem 0;font-size:.92em}
    .timeline .dot{position:absolute;inset-inline-start:.1rem;top:.35rem;width:1.05rem;height:1.05rem;border-radius:50%;background:var(--bg);
      border:3px solid var(--acc);box-shadow:0 2px 0 var(--acc-lip)}
    .cycle{position:relative;width:min(100%,24rem);aspect-ratio:1;margin:0 auto}
    .cycle .ring{position:absolute;inset:12%;width:76%;height:76%}
    .cycle .ring circle{fill:none;stroke:var(--acc);stroke-width:3;stroke-dasharray:6 6;opacity:.7}
    .cycle .ring path{fill:var(--acc)}
    .cycle .node{position:absolute;left:50%;top:50%;width:8.5rem;max-width:36%;text-align:center;font-size:.82em;background:var(--bg);
      border-radius:14px;padding:.45rem .5rem;box-shadow:0 4px 0 color-mix(in srgb,var(--acc) 35%,transparent);
      transform:translate(-50%,-50%) rotate(var(--a)) translateY(-9.4rem) rotate(calc(-1 * var(--a)))}
    .tree{display:flex;flex-direction:column;align-items:center;gap:1.2rem}
    .tree .root{background:var(--acc);color:#fff;border-radius:16px;padding:.55rem 1.2rem;box-shadow:0 5px 0 var(--acc-lip);position:relative}
    .tree .root .det{color:rgba(255,255,255,.85)}
    .tree .root::after{content:"";position:absolute;left:50%;bottom:-1.2rem;width:3px;height:1.2rem;background:var(--acc);translate:-50% 0}
    .tree .kids{display:flex;flex-wrap:wrap;justify-content:center;gap:.6rem;border-top:3px solid var(--acc);padding-top:.8rem;width:100%}
    .tree .kid{flex:1 1 8rem;max-width:14rem;background:var(--bg);border-radius:14px;padding:.5rem .7rem;font-size:.88em;text-align:center;
      box-shadow:0 4px 0 color-mix(in srgb,var(--acc) 30%,transparent)}
    .compare{display:grid;grid-template-columns:minmax(6rem,.8fr) repeat(var(--cols),1fr);gap:.4rem;font-size:.88em}
    .compare .cell{background:var(--bg);border-radius:12px;padding:.45rem .6rem}
    .compare .corner{background:transparent}
    .compare .head{color:#fff;font-weight:700;text-align:center;box-shadow:0 4px 0 rgba(0,0,0,.15)}
    .compare .h0{background:#2F7BFF}.compare .h1{background:#FF6B6B}.compare .h2{background:#19C3B1}
    .compare .rowh{font-weight:700;background:transparent;color:var(--acc-lip)}
    .md.big{font-size:1.3em}
    .parts{display:flex;flex-wrap:wrap;gap:.45rem;justify-content:center}
    .part{display:inline-flex;align-items:center;gap:.45rem;background:var(--bg);border-radius:999px;padding:.25rem .8rem;font-size:.85em;
      box-shadow:0 3px 0 color-mix(in srgb,var(--acc) 30%,transparent)}
    .part .sym{color:var(--acc-lip);font-weight:700}
    svg.chart{width:100%;max-width:30rem;display:block;margin:0 auto;direction:ltr}
    svg.chart .axis{fill:none;stroke:var(--muted);stroke-width:2}
    svg.chart .lbl{fill:var(--muted);font-size:11px;font-family:Vazirmatn,sans-serif}
    .legend{display:flex;gap:1rem;justify-content:center;font-size:.8em;color:var(--muted);margin-top:.4rem}
    .legend i{display:inline-block;width:.8rem;height:.8rem;border-radius:3px;margin-inline-end:.3rem;vertical-align:-.1rem}
    .callout{display:flex;gap:.8rem;align-items:center;margin:1.1rem 0;padding:.8rem 1rem;border-radius:18px;font-size:.93em}
    .callout p{margin:.15rem 0 0}
    .callout .ctitle{font-size:.85em;letter-spacing:.02em}
    .c-keyIdea{background:rgba(255,194,61,.18);box-shadow:0 5px 0 rgba(224,159,18,.25)}
    .c-keyIdea .ctitle{color:#B8800A}
    .c-examTip{background:rgba(255,107,107,.12);box-shadow:0 5px 0 rgba(217,72,72,.2)}
    .c-examTip .ctitle{color:#D94848}
    .c-mistake{background:rgba(139,92,246,.12);box-shadow:0 5px 0 rgba(106,63,209,.2)}
    .c-mistake .ctitle{color:#6A3FD1}
    .checkpoint{margin:1.4rem 0;padding:1rem 1.1rem;border-radius:20px;background:var(--bg);border:2px dashed var(--acc,#2F7BFF)}
    .cp-head{display:flex;align-items:center;gap:.6rem;font-size:.85em}
    .cp-xp{margin-inline-start:auto;font-weight:700;color:#B8800A}
    .checkpoint .q{font-weight:600;margin:.6rem 0}
    .opts{display:grid;gap:.45rem}
    .opt{font:inherit;font-size:.92em;text-align:start;cursor:pointer;border:none;border-radius:14px;padding:.6rem .9rem;color:var(--fg);
      background:var(--acc-soft,var(--ai));box-shadow:0 4px 0 color-mix(in srgb,var(--acc,#2F7BFF) 30%,transparent);transition:transform .1s}
    .opt:hover:not([disabled]){transform:translateY(-2px)}
    .opt:active:not([disabled]){transform:translateY(3px);box-shadow:none}
    .opt[disabled]{cursor:default;opacity:.65}
    .opt.correct{background:#22B35A;color:#fff;opacity:1;box-shadow:0 4px 0 #17863F}
    .opt.picked-wrong{background:#FF6B6B;color:#fff;opacity:1;box-shadow:0 4px 0 #D94848;animation:shake .4s}
    @keyframes shake{25%{translate:-5px}75%{translate:5px}}
    .verdict,.why{display:none;margin:.6rem 0 0}
    .verdict{font-weight:800}
    .verdict.ok{color:#22B35A}.verdict.no{color:#D94848}
    .answered .why{display:block;color:var(--muted);font-size:.9em}
    .answered.right .verdict.ok,.answered.wrong .verdict.no{display:block}
    .finish{text-align:center;margin:3rem 0 1rem;padding:1.6rem;border-radius:26px;position:relative;overflow:hidden;
      background:linear-gradient(160deg,rgba(255,194,61,.2),rgba(139,92,246,.12));filter:grayscale(.9);opacity:.55;transition:all .8s}
    .finish.unlocked{filter:none;opacity:1}
    .finish h2{margin:.4rem 0 .2rem}
    .confetti i{position:absolute;top:-10%;left:calc(var(--i) * 5.5%);width:.5rem;height:.9rem;border-radius:2px;opacity:0;
      background:hsl(calc(var(--i) * 40),90%,60%)}
    .finish.celebrate .confetti i{animation:fall 1.8s ease-in calc(var(--i) * 40ms) forwards}
    @keyframes fall{0%{opacity:1;transform:translateY(0) rotate(0)}100%{opacity:0;transform:translateY(22rem) rotate(540deg)}}
    """

    /// Renders math, wires block tools to the native app, and supports find & scroll.
    static let script = """
    (function(){
      function render(){
        document.querySelectorAll('.m,.md').forEach(function(el){
          var tex = el.getAttribute('data-tex') || '';
          try { katex.render(tex, el, {displayMode: el.classList.contains('md'), throwOnError: true, trust: false, strict: 'ignore', maxSize: 20, maxExpand: 300}); }
          catch(e){ el.textContent = tex; el.style.color = '#D9534F'; }
        });
      }
      function post(msg){ try { window.webkit.messageHandlers.neurova.postMessage(msg); } catch(e){} }
      document.addEventListener('click', function(ev){
        var vbtn = ev.target.closest('button[data-vact]');
        if (vbtn) { var fig = vbtn.closest('[data-visual]'); post({act: 'visual', id: fig.getAttribute('data-visual'), op: vbtn.getAttribute('data-vact')}); ev.preventDefault(); return; }
        var stop = ev.target.closest('.roadmap li[data-goto]');
        if (stop) { window.neurovaScrollTo(stop.getAttribute('data-goto')); return; }
        var btn = ev.target.closest('button[data-act]');
        if (btn) { var b = btn.closest('[data-block]'); post({act: btn.getAttribute('data-act'), block: b.getAttribute('data-block')}); ev.preventDefault(); return; }
        var note = ev.target.closest('[data-note]');
        if (note) { post({act: 'editNote', note: note.getAttribute('data-note')}); return; }
        var enr = ev.target.closest('[data-enrichment]');
        if (enr) { post({act: 'enrichment', id: enr.getAttribute('data-enrichment')}); }
      });
      window.neurovaScrollTo = function(id){ var el = document.getElementById(id); if(!el) return;
        el.scrollIntoView({behavior:'smooth', block:'center'}); el.classList.add('flash'); setTimeout(function(){ el.classList.remove('flash'); }, 1400); };
      window.neurovaFind = function(term){
        document.querySelectorAll('mark.find').forEach(function(m){ m.replaceWith(document.createTextNode(m.textContent)); });
        document.body.normalize();
        if (!term) return 0;
        var needle = term.toLowerCase(), count = 0, first = null;
        var walker = document.createTreeWalker(document.querySelector('article'), NodeFilter.SHOW_TEXT, {acceptNode: function(n){
          return (n.parentElement.closest('.katex,.tools,script,style')) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT; }});
        var nodes = []; while (walker.nextNode()) nodes.push(walker.currentNode);
        nodes.forEach(function(node){
          var text = node.nodeValue, lower = text.toLowerCase(), idx = lower.indexOf(needle); if (idx < 0) return;
          var frag = document.createDocumentFragment(), last = 0;
          while (idx >= 0) { frag.appendChild(document.createTextNode(text.slice(last, idx)));
            var m = document.createElement('mark'); m.className = 'find'; m.textContent = text.slice(idx, idx + needle.length);
            frag.appendChild(m); if (!first) first = m; count++; last = idx + needle.length; idx = lower.indexOf(needle, last); }
          frag.appendChild(document.createTextNode(text.slice(last))); node.replaceWith(frag);
        });
        if (first) first.scrollIntoView({behavior:'smooth', block:'center'});
        return count;
      };
      window.neurovaVisibleSection = function(){
        var secs = document.querySelectorAll('section'), best = null;
        secs.forEach(function(s){ if (s.getBoundingClientRect().top < 140) best = s.id; });
        return best;
      };
      // Game layer: XP, levels, checkpoints, finish. The app stores each event; the page only shows it.
      var xpEl = document.getElementById('xp');
      function addXP(n){ if (!xpEl) return; xpEl.textContent = String(parseInt(xpEl.textContent || '0', 10) + n);
        xpEl.parentElement.classList.remove('pop'); void xpEl.offsetWidth; xpEl.parentElement.classList.add('pop'); }
      document.addEventListener('click', function(ev){
        var opt = ev.target.closest('.checkpoint .opt'); if (!opt || opt.disabled) return;
        var cp = opt.closest('.checkpoint'), answer = parseInt(cp.getAttribute('data-answer'), 10), picked = parseInt(opt.getAttribute('data-i'), 10);
        var right = picked === answer;
        cp.querySelectorAll('.opt').forEach(function(b){ b.disabled = true; if (parseInt(b.getAttribute('data-i'), 10) === answer) b.classList.add('correct'); });
        if (!right) opt.classList.add('picked-wrong');
        cp.classList.add('answered', right ? 'right' : 'wrong');
        addXP(right ? \(ReaderGame.xpCorrect) : \(ReaderGame.xpTried));
        post({act: 'checkpoint', id: cp.getAttribute('data-cp'), correct: right});
      });
      var levels = document.querySelectorAll('section.level'), doneCount = document.querySelectorAll('.hero.done').length;
      var lvDone = document.getElementById('lvdone'), lvBar = document.getElementById('lvbar'), finish = document.getElementById('finish');
      function finishUp(){ if (!finish || finish.classList.contains('unlocked')) return;
        finish.classList.add('unlocked', 'celebrate'); addXP(\(ReaderGame.xpFinish)); post({act: 'finish'}); }
      // Levels count only once the student actually reads: after they scroll, or after 20 s on a lesson that fits
      // the screen. (While the page loads, everything is briefly "visible", which must not count.)
      var armed = false;
      function arm(){ if (armed || !io) return; armed = true;
        document.querySelectorAll('.lv-end').forEach(function(el){ io.unobserve(el); io.observe(el); }); }
      var io = null;
      if ('IntersectionObserver' in window) {
        window.addEventListener('scroll', function(){ if (window.scrollY > 40) arm(); }, {passive: true});
        setTimeout(function(){ if (document.body.scrollHeight <= window.innerHeight + 40) arm(); }, 20000);
        io = new IntersectionObserver(function(entries){ entries.forEach(function(en){
          if (!armed || !en.isIntersecting) return;
          var id = en.target.getAttribute('data-level'), sec = document.querySelector('section.level[data-level="' + id + '"]');
          var hero = sec && sec.querySelector('.hero'); io.unobserve(en.target);
          if (!hero || hero.classList.contains('done')) return;
          hero.classList.add('done'); doneCount++; addXP(\(ReaderGame.xpLevel)); post({act: 'level', id: id});
          if (lvDone) lvDone.textContent = String(doneCount);
          if (lvBar && levels.length) lvBar.style.width = (doneCount * 100 / levels.length) + '%';
          if (doneCount >= levels.length) finishUp();
        }); }, {threshold: 1});
        document.querySelectorAll('.lv-end').forEach(function(el){ io.observe(el); });
        if (finish) new IntersectionObserver(function(es, o){ if (armed && es[0].isIntersecting && doneCount >= levels.length) { finishUp(); o.disconnect(); } },
                                             {threshold: .6}).observe(finish);
      }
      render();
      post({act: 'ready'});
      // "Read to the end": scrolled to the bottom, or a lesson that fits on screen stayed open for 30 s.
      var endSent = false;
      function atEnd(){ return (window.innerHeight + window.scrollY) >= document.body.scrollHeight - 40; }
      function checkEnd(){ if (!endSent && atEnd() && document.body.scrollHeight > window.innerHeight + 40) { endSent = true; post({act: 'end'}); } }
      window.addEventListener('scroll', checkEnd, {passive: true});
      setTimeout(function(){ if (!endSent && document.body.scrollHeight <= window.innerHeight + 40) { endSent = true; post({act: 'end'}); } }, 30000);
    })();
    """
}

/// Decides whether a formula's text has real words worth showing as a caption.
enum MathTextHeuristic {
    static func hasWords(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x0600...0x06FF).contains($0.value) }
    }
}
