import AppKit
import SwiftUI
import WebKit

/// Lets SwiftUI ask the page to scroll, search, etc.
@MainActor @Observable
final class ReaderController {
    weak var webView: WKWebView?
    private var loaded = false
    private var pendingAnchor: String?

    func scrollTo(_ elementId: String) {
        let arg = Self.jsString(elementId)
        webView?.evaluateJavaScript("window.neurovaScrollTo(\(arg))")
    }

    /// Scrolls once the page has finished loading (e.g. arriving from a chat citation).
    func scrollWhenReady(_ elementId: String) {
        if loaded { scrollTo(elementId) } else { pendingAnchor = elementId }
    }

    func pageLoaded() {
        loaded = true
        if let anchor = pendingAnchor { pendingAnchor = nil; scrollTo(anchor) }
    }

    func find(_ term: String) async -> Int {
        guard let webView else { return 0 }
        let result = try? await webView.evaluateJavaScript("window.neurovaFind(\(Self.jsString(term)))")
        return (result as? Int) ?? 0
    }

    func visibleSection() async -> String? {
        try? await webView?.evaluateJavaScript("window.neurovaVisibleSection()") as? String
    }

    /// A JSON string literal: safe to embed in JavaScript.
    static func jsString(_ s: String) -> String {
        (try? JSONSerialization.data(withJSONObject: s, options: .fragmentsAllowed)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
    }
}

/// The reader page. Only local resources load; only known actions are accepted from the page.
struct ReaderWebView: NSViewRepresentable {
    let html: String
    let controller: ReaderController
    var onAction: (ReaderAction) -> Void

    enum ReaderAction: Equatable {
        case source(blockId: String), addNote(blockId: String), highlight(blockId: String), edit(blockId: String)
        case editNote(id: String), enrichment(id: String)
        case readToEnd
        case levelDone(sectionId: String), checkpoint(id: String, correct: Bool), finished
        case visual(id: String, fix: Bool)
    }

    func makeCoordinator() -> Coordinator { Coordinator(onAction: onAction, controller: controller) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(context.coordinator, name: "neurova")
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        view.allowsMagnification = true
        controller.webView = view
        context.coordinator.load(html, in: view)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.onAction = onAction
        controller.webView = view
        guard html != context.coordinator.lastHTML else { return }
        // Keep the reading position across re-renders (notes, highlights, new versions).
        view.evaluateJavaScript("window.scrollY") { y, _ in
            context.coordinator.pendingScroll = y as? Double
            context.coordinator.load(html, in: view)
        }
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "neurova")
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var onAction: (ReaderAction) -> Void
        var lastHTML = ""
        var pendingScroll: Double?
        weak var controller: ReaderController?
        init(onAction: @escaping (ReaderAction) -> Void, controller: ReaderController) {
            self.onAction = onAction; self.controller = controller
        }

        func load(_ html: String, in view: WKWebView) {
            lastHTML = html
            view.loadHTMLString(html, baseURL: Bundle.main.resourceURL)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.navigationType == .other ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            if let y = pendingScroll {
                webView.evaluateJavaScript("window.scrollTo(0, \(y))")
                pendingScroll = nil
            }
            // KaTeX layout settles right after load; scroll to a requested block after that.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                MainActor.assumeIsolated { self?.controller?.pageLoaded() }
            }
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let act = body["act"] as? String else { return }
            let block = (body["block"] as? String).map { String($0.prefix(64)) }
            switch act {
            case "source": if let block { onAction(.source(blockId: block)) }
            case "note": if let block { onAction(.addNote(blockId: block)) }
            case "highlight": if let block { onAction(.highlight(blockId: block)) }
            case "edit": if let block { onAction(.edit(blockId: block)) }
            case "end": onAction(.readToEnd)
            case "level": if let id = body["id"] as? String { onAction(.levelDone(sectionId: String(id.prefix(64)))) }
            case "checkpoint":
                if let id = body["id"] as? String, let correct = body["correct"] as? Bool { onAction(.checkpoint(id: String(id.prefix(64)), correct: correct)) }
            case "finish": onAction(.finished)
            case "visual": if let id = body["id"] as? String { onAction(.visual(id: String(id.prefix(64)), fix: (body["op"] as? String) == "fix")) }
            case "editNote": if let id = body["note"] as? String { onAction(.editNote(id: String(id.prefix(64)))) }
            case "enrichment": if let id = body["id"] as? String { onAction(.enrichment(id: String(id.prefix(64)))) }
            default: break   // "ready" and anything unknown
            }
        }
    }
}

/// Prints reader HTML to a paginated PDF (A4) using an off-screen web view.
@MainActor
final class PDFExporter: NSObject, WKNavigationDelegate {
    private var window: NSWindow?
    private var webView: WKWebView?
    private var loaded: CheckedContinuation<Void, Never>?
    private var printed: CheckedContinuation<Bool, Never>?

    static func export(html: String, to url: URL) async -> Bool {
        let exporter = PDFExporter()
        return await exporter.run(html: html, to: url)
    }

    private func run(html: String, to url: URL) async -> Bool {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 760, height: 1000), configuration: config)
        web.navigationDelegate = self
        let win = NSWindow(contentRect: web.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = web
        window = win; webView = web
        await withCheckedContinuation { c in loaded = c; web.loadHTMLString(html, baseURL: Bundle.main.resourceURL) }
        try? await Task.sleep(for: .milliseconds(700))   // KaTeX render

        let info = NSPrintInfo()
        info.paperSize = NSSize(width: 595, height: 842)
        info.topMargin = 36; info.bottomMargin = 36; info.leftMargin = 36; info.rightMargin = 36
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isVerticallyCentered = false
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
        let op = web.printOperation(with: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        op.view?.frame = web.bounds
        let ok = await withCheckedContinuation { c in
            printed = c
            op.runModal(for: win, delegate: self, didRun: #selector(printDone(_:success:context:)), contextInfo: nil)
        }
        window = nil; webView = nil
        return ok && FileManager.default.fileExists(atPath: url.path)
    }

    @objc private func printDone(_ op: NSPrintOperation, success: Bool, context: UnsafeMutableRawPointer?) {
        printed?.resume(returning: success); printed = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded?.resume(); loaded = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.navigationType == .other ? .allow : .cancel)
    }
}
