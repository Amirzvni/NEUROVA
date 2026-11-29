import Foundation
import NeurovaDomain

/// Localized words the chat transcript needs.
public struct ChatLabels: Sendable {
    public var you: String
    public var cortana: String
    public var outside: String
    public var retry: String
    public var remember: String
    public var dismiss: String
    public var saved: String
    public var rememberPrompt: String
    public var failure: @Sendable (ChatFailure) -> String
    public var citation: @Sendable (ChatCitation) -> String
    public var citationHelp: String

    public init(you: String, cortana: String, outside: String, retry: String, remember: String, dismiss: String, saved: String,
                rememberPrompt: String, citationHelp: String,
                failure: @escaping @Sendable (ChatFailure) -> String, citation: @escaping @Sendable (ChatCitation) -> String) {
        self.you = you; self.cortana = cortana; self.outside = outside; self.retry = retry; self.remember = remember
        self.dismiss = dismiss; self.saved = saved; self.rememberPrompt = rememberPrompt; self.citationHelp = citationHelp
        self.failure = failure; self.citation = citation
    }
}

/// The chat transcript as offline HTML (same KaTeX, fonts and bidi handling as the reader).
/// Only escaped text is emitted; actions go back to the app as typed messages.
public enum ChatHTML {
    public static func page(messages: [ChatMessage], labels: ChatLabels, uiRightToLeft: Bool) -> String {
        """
        <!doctype html>
        <html dir="\(uiRightToLeft ? "rtl" : "ltr")"><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; font-src 'self'; img-src 'self' data:;">
        <link rel="stylesheet" href="Reader/katex/katex.min.css">
        <script src="Reader/katex/katex.min.js"></script>
        <style>\(css)</style></head>
        <body><main id="chat">\(body(messages: messages, labels: labels))</main>
        <script>\(script)</script></body></html>
        """
    }

    public static func body(messages: [ChatMessage], labels: ChatLabels) -> String {
        messages.map { message($0, labels) }.joined(separator: "\n")
    }

    /// Paragraph direction from the text itself. `dir="auto"` would follow the first strong character, which may be
    /// a (Persian) label or chip in front of an English sentence.
    static func dir(_ text: String) -> String {
        PersianText.replyLanguage(for: text) == .persian ? "rtl" : "ltr"
    }

    static func message(_ m: ChatMessage, _ l: ChatLabels) -> String {
        let id = LessonHTML.escape(m.id)
        if m.role == .user {
            return "<div class=\"msg user\" dir=\"\(dir(m.text))\" aria-label=\"\(LessonHTML.escape(l.you))\"><p>\(LessonHTML.inline(m.text))</p></div>"
        }
        switch m.status {
        case .pending:
            return "<div class=\"msg cortana pending\" aria-label=\"\(LessonHTML.escape(l.cortana))\" aria-busy=\"true\"><span class=\"dots\"><i></i><i></i><i></i></span></div>"
        case .failed:
            let text = l.failure(m.error.flatMap(ChatFailure.init(rawValue:)) ?? .other)
            return """
            <div class="msg cortana failed" dir="auto"><p dir="auto">\(LessonHTML.escape(text))</p>\
            <button class="act" data-act="retry" data-msg="\(id)">\(LessonHTML.escape(l.retry))</button></div>
            """
        case .done:
            var html = "<div class=\"msg cortana\" aria-label=\"\(LessonHTML.escape(l.cortana))\">"
            for seg in m.segments {
                if seg.outsideNotes {
                    html += "<p class=\"seg outside\" dir=\"\(dir(seg.text))\"><bdi class=\"olabel\">\(LessonHTML.escape(l.outside))</bdi> \(LessonHTML.inline(seg.text))</p>"
                } else {
                    // One chip per lesson and layer (pointing at the first cited block); six identical chips are noise.
                    var seen = Set<String>()
                    let chips = seg.citations.filter { seen.insert("\($0.lessonId)|\($0.layer.rawValue)").inserted }
                    let cites = chips.map { c in
                        "<button class=\"cite c-\(c.layer.rawValue)\" data-lesson=\"\(LessonHTML.escape(c.lessonId))\" data-block=\"\(LessonHTML.escape(c.blockId))\" title=\"\(LessonHTML.escape(l.citationHelp))\">\(LessonHTML.escape(l.citation(c)))</button>"
                    }.joined()
                    html += "<p class=\"seg\" dir=\"\(dir(seg.text))\">\(LessonHTML.inline(seg.text))\(cites.isEmpty ? "" : " <bdi class=\"cites\">\(cites)</bdi>")</p>"
                }
            }
            for (i, p) in m.proposals.enumerated() {
                switch p.state {
                case .proposed:
                    html += """
                    <div class="proposal" dir="auto"><span>\(LessonHTML.escape(l.rememberPrompt)) «\(LessonHTML.inline(p.content))»</span>\
                    <button class="act" data-act="remember" data-msg="\(id)" data-idx="\(i)">\(LessonHTML.escape(l.remember))</button>\
                    <button class="act quiet" data-act="dismiss" data-msg="\(id)" data-idx="\(i)">\(LessonHTML.escape(l.dismiss))</button></div>
                    """
                case .saved:
                    html += "<div class=\"proposal done\" dir=\"auto\">✓ \(LessonHTML.escape(l.saved)) «\(LessonHTML.inline(p.content))»</div>"
                case .dismissed:
                    break
                }
            }
            return html + "</div>"
        }
    }

    static let css = """
    @font-face{font-family:Vazirmatn;src:url("Vazirmatn-Regular.ttf");font-weight:400}
    @font-face{font-family:Vazirmatn;src:url("Vazirmatn-SemiBold.ttf");font-weight:600}
    :root{--bg:transparent;--fg:#14213D;--muted:#5E6B86;--me:#2F7BFF;--me-fg:#fff;--her:#FFFFFF;--edge:#E3E9F5;
      --out:#FFF6D6;--out-edge:#E09F12;--cite:#EAF3FF;--accent:#2F7BFF}
    @media (prefers-color-scheme: dark){:root{--fg:#E8EEFF;--muted:#9EAACB;--her:#18213A;--edge:#24304D;--out:#3A2F10;--cite:#14284D}}
    html,body{background:var(--bg);color:var(--fg);margin:0}
    body{font-family:Vazirmatn,-apple-system,"SF Pro Text",sans-serif;font-size:14.5px;line-height:1.65;-webkit-font-smoothing:antialiased}
    main{display:flex;flex-direction:column;gap:.7rem;padding:1rem .9rem 1.2rem}
    .msg{max-width:88%;border-radius:16px;padding:.55rem .8rem}
    .msg p{margin:.15rem 0}
    .user{align-self:flex-end;background:var(--me);color:var(--me-fg);border-end-end-radius:5px}
    .cortana{align-self:flex-start;background:var(--her);border:1px solid var(--edge);border-end-start-radius:5px}
    .seg.outside{background:var(--out);border-inline-start:3px solid var(--out-edge);border-radius:8px;padding:.25rem .5rem;margin:.35rem 0}
    .olabel{font-size:.75em;font-weight:600;color:var(--out-edge);margin-inline-end:.3em}
    .cites{white-space:nowrap}
    .cite{border:none;background:var(--cite);color:var(--accent);border-radius:7px;font:inherit;font-size:.74em;font-weight:600;
      padding:.05em .45em;margin-inline-start:.25em;cursor:pointer;vertical-align:.1em}
    .cite.c-enrichment{font-style:italic}
    .cite.c-note{background:var(--out);color:var(--out-edge)}
    .cite:focus-visible,.act:focus-visible{outline:2px solid var(--accent)}
    .failed{border-color:#E5484D}
    .act{border:none;background:var(--accent);color:#fff;border-radius:8px;font:inherit;font-size:.8em;font-weight:600;padding:.2em .7em;
      margin-inline-start:.4em;cursor:pointer}
    .act.quiet{background:transparent;color:var(--muted)}
    .proposal{margin-top:.45rem;font-size:.85em;color:var(--muted);border-top:1px dashed var(--edge);padding-top:.4rem}
    .proposal.done{color:var(--accent)}
    .m{unicode-bidi:isolate;direction:ltr}
    .dots i{display:inline-block;width:7px;height:7px;margin:0 2px;border-radius:50%;background:var(--muted);animation:b 1.1s infinite ease-in-out}
    .dots i:nth-child(2){animation-delay:.15s}.dots i:nth-child(3){animation-delay:.3s}
    @keyframes b{0%,80%,100%{opacity:.25;transform:translateY(0)}40%{opacity:1;transform:translateY(-3px)}}
    @media (prefers-reduced-motion: reduce){.dots i{animation:none;opacity:.6}}
    """

    static let script = """
    (function(){
      function render(){
        document.querySelectorAll('.m').forEach(function(el){
          if (el.getAttribute('data-done')) return;
          var tex = el.getAttribute('data-tex') || '';
          try { katex.render(tex, el, {displayMode:false, throwOnError:true, trust:false, strict:'ignore', maxSize:20, maxExpand:300}); }
          catch(e){ el.textContent = tex; }
          el.setAttribute('data-done', '1');
        });
      }
      function post(msg){ try { window.webkit.messageHandlers.neurova.postMessage(msg); } catch(e){} }
      function bottom(){ window.scrollTo(0, document.body.scrollHeight); }
      document.addEventListener('click', function(ev){
        var c = ev.target.closest('button.cite');
        if (c) { post({act:'cite', lesson:c.getAttribute('data-lesson'), block:c.getAttribute('data-block')}); return; }
        var a = ev.target.closest('button[data-act]');
        if (a) { post({act:a.getAttribute('data-act'), msg:a.getAttribute('data-msg'), idx:parseInt(a.getAttribute('data-idx')||'0',10)}); }
      });
      window.neurovaSetMessages = function(html){
        var near = (window.innerHeight + window.scrollY) >= document.body.scrollHeight - 80;
        document.getElementById('chat').innerHTML = html; render(); if (near) bottom();
      };
      render(); bottom();
    })();
    """
}
