import SwiftUI
import WebKit

/// Renders LaTeX with the bundled KaTeX (offline). Untrusted input is passed as a JSON string literal,
/// KaTeX runs with `trust: false`, and the page has a strict Content-Security-Policy with no network access.
struct MathView: View {
    let latex: String
    var fontSize: CGFloat = 20
    @State private var height: CGFloat = 44

    var body: some View {
        MathWebView(latex: latex, fontSize: fontSize, height: $height)
            .frame(height: height)
            .accessibilityLabel(latex)
    }
}

private struct MathWebView: NSViewRepresentable {
    let latex: String
    let fontSize: CGFloat
    @Binding var height: CGFloat

    static var katexDir: URL? { Bundle.main.url(forResource: "katex", withExtension: nil, subdirectory: "Reader") }

    func makeCoordinator() -> Coordinator { Coordinator(height: $height) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        load(view, context: context)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        if context.coordinator.loaded != latex + "\(fontSize)" { load(view, context: context) }
    }

    private func load(_ view: WKWebView, context: Context) {
        context.coordinator.loaded = latex + "\(fontSize)"
        guard let dir = Self.katexDir else { return }
        let literal = (try? JSONSerialization.data(withJSONObject: latex, options: .fragmentsAllowed))
            .map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
        let html = """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; font-src 'self';">
        <link rel="stylesheet" href="katex.min.css"><script src="katex.min.js"></script>
        <style>html,body{margin:0;padding:6px 2px;background:transparent;color:CanvasText;font-size:\(Int(fontSize))px;overflow:hidden}
        .err{font:13px -apple-system;color:#d9534f}</style></head>
        <body><div id="m"></div><script>
        try { katex.render(\(literal), document.getElementById('m'), {displayMode:true, throwOnError:true, trust:false, strict:'ignore', maxSize:20, maxExpand:200}); }
        catch(e) { var d=document.getElementById('m'); d.className='err'; d.textContent='⚠︎ ' + \(literal); }
        </script></body></html>
        """
        view.loadHTMLString(html, baseURL: dir)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var height: Binding<CGFloat>
        var loaded = ""
        init(height: Binding<CGFloat>) { self.height = height }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            // Only the initial local document; never follow links.
            decisionHandler(action.navigationType == .other ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.evaluateJavaScript("document.body.scrollHeight") { [height] value, _ in
                if let h = value as? CGFloat, h > 0 { Task { @MainActor in height.wrappedValue = min(h + 4, 400) } }
            }
        }
    }
}
