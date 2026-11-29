import NeurovaDomain
import NeurovaReader
import SwiftUI
import WebKit

/// Text that may contain inline `$…$` math (cards, quiz questions). Plain text renders natively; text with math
/// renders offline with the reader's KaTeX and bidi handling, sized to its content.
struct RichText: View {
    let text: String
    var size: CGFloat = 17
    var weight: Font.Weight = .regular
    var alignment: TextAlignment = .leading
    @State private var height: CGFloat = 30

    var body: some View {
        if text.contains("$") {
            RichTextWebView(text: text, size: size, bold: [.semibold, .bold, .heavy, .black].contains(weight), centered: alignment == .center, height: $height)
                .frame(height: height)
                .accessibilityElement()
                .accessibilityLabel(text.replacingOccurrences(of: "$", with: ""))
        } else {
            let rtl = PersianText.replyLanguage(for: text) == .persian
            // The paragraph direction must come from the text's language, not its first letter:
            // «NFP چه زمانی منتشر می‌شود؟» starts with Latin but is a Persian sentence.
            Text((rtl ? "\u{200F}" : "\u{200E}") + text)
                .font(Typography.font(size: size, weight: weight, persian: PersianText.containsArabicScript(text)))
                .multilineTextAlignment(alignment)
                .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }
}

private struct RichTextWebView: NSViewRepresentable {
    let text: String
    let size: CGFloat
    let bold: Bool
    let centered: Bool
    @Binding var height: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(height: $height) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(context.coordinator, name: "size")
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        load(view, context)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        if context.coordinator.loaded != key { load(view, context) }
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "size")
    }

    private var key: String { "\(text)|\(size)|\(bold)|\(centered)" }

    private func load(_ view: WKWebView, _ context: Context) {
        context.coordinator.loaded = key
        let dir = PersianText.replyLanguage(for: text) == .persian ? "rtl" : "ltr"
        let html = """
        <!doctype html><html dir="\(dir)"><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; font-src 'self';">
        <link rel="stylesheet" href="Reader/katex/katex.min.css"><script src="Reader/katex/katex.min.js"></script>
        <style>
        @font-face{font-family:Vazirmatn;src:url("Vazirmatn-Regular.ttf");font-weight:400}
        @font-face{font-family:Vazirmatn;src:url("Vazirmatn-SemiBold.ttf");font-weight:600}
        html,body{margin:0;padding:2px 0;background:transparent;color:CanvasText;overflow:hidden}
        body{font-family:Vazirmatn,-apple-system,sans-serif;font-size:\(Int(size))px;line-height:1.6;font-weight:\(bold ? 600 : 400);
          text-align:\(centered ? "center" : "start");-webkit-font-smoothing:antialiased}
        .m{unicode-bidi:isolate;direction:ltr}
        </style></head><body><div id="t">\(LessonHTML.inline(text))</div><script>
        document.querySelectorAll('.m').forEach(function(el){
          try { katex.render(el.getAttribute('data-tex')||'', el, {throwOnError:true, trust:false, strict:'ignore', maxSize:20, maxExpand:200}); }
          catch(e){ el.textContent = el.getAttribute('data-tex'); }
        });
        function report(){ try { window.webkit.messageHandlers.size.postMessage(document.getElementById('t').getBoundingClientRect().height + 6); } catch(e){} }
        new ResizeObserver(report).observe(document.body); report();
        </script></body></html>
        """
        view.loadHTMLString(html, baseURL: Bundle.main.resourceURL)
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var height: Binding<CGFloat>
        var loaded = ""
        init(height: Binding<CGFloat>) { self.height = height }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.navigationType == .other ? .allow : .cancel)
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let h = (message.body as? NSNumber)?.doubleValue, h > 0 else { return }
            let value = min(CGFloat(h), 600)
            if abs(height.wrappedValue - value) > 0.5 { height.wrappedValue = value }
        }
    }
}
