import NeurovaDomain
import NeurovaReader
import NeurovaStore
import SwiftUI
import WebKit

/// A conversation with CORTANA for one scope (lesson, subject or everything). History persists per scope.
struct ChatPanel: View {
    let scope: ChatScope
    /// Overrides what a citation tap does (the reader scrolls in place for its own lesson).
    var onCite: ((ChatCitation) -> Void)?
    var compact = false

    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var thread: ChatThread?
    @State private var messages: [ChatMessage] = []
    @State private var draft = ""
    @State private var error: String?
    @State private var archived: [ChatThread] = []
    @State private var viewing: ChatThread?
    @State private var confirmNew = false

    private var pending: ChatMessage? { messages.last { $0.role == .cortana && $0.status == .pending } }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ZStack {
                if messages.isEmpty {
                    emptyState
                } else {
                    ChatWebView(messages: messages, labels: model.chatLabels, rightToLeft: s.language.isRightToLeft) { handle($0) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            composer
        }
        .background(Palette.background)
        .task(id: scope) { await observe() }
        .sheet(item: $viewing) { t in
            ArchivedChatSheet(thread: t).environment(model).environment(\.strings, s)
                .environment(\.layoutDirection, s.language.isRightToLeft ? .rightToLeft : .leftToRight)
        }
        .confirmationDialog(s("chat.new.confirm"), isPresented: $confirmNew, titleVisibility: .visible) {
            Button(s("chat.new")) { model.newConversation(scope); Task { await observe() } }
            Button(s("common.cancel"), role: .cancel) {}
        } message: { Text(s("chat.new.body")) }
    }

    private var title: String {
        switch scope {
        case .lesson: s("chat.title.lesson")
        case .subject: s("chat.title.subject")
        case .global: s("chat.title.global")
        }
    }

    private var header: some View {
        HStack(spacing: Metrics.s) {
            MascotView(mood: pending == nil ? .happy : .thinking).frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).nFont(.headline).foregroundStyle(Palette.textPrimary)
                Text(s("chat.subtitle")).nFont(.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
            }
            Spacer()
            if !archived.isEmpty {
                Menu {
                    ForEach(archived) { t in
                        Button(s.date(t.archivedAt ?? t.updatedAt)) { viewing = t }
                    }
                } label: { Image(systemName: "clock.arrow.circlepath") }
                .menuStyle(.borderlessButton).fixedSize()
                .help(s("chat.history")).accessibilityLabel(s("chat.history"))
            }
            Button { confirmNew = true } label: { Image(systemName: "square.and.pencil") }
                .buttonStyle(.borderless).disabled(messages.isEmpty || pending != nil)
                .help(s("chat.new")).accessibilityLabel(s("chat.new"))
        }
        .padding(.horizontal, Metrics.m).padding(.vertical, Metrics.s)
    }

    private var emptyState: some View {
        VStack(spacing: Metrics.m) {
            MascotView(mood: .happy).frame(width: compact ? 70 : 100, height: compact ? 70 : 100)
            Text(s("chat.empty.title")).nFont(.headline).foregroundStyle(Palette.textPrimary)
            Text(s("chat.empty.body")).nFont(.callout).foregroundStyle(Palette.textSecondary)
                .multilineTextAlignment(.center).frame(maxWidth: 320)
        }
        .padding(Metrics.l)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let error { Text(error).nFont(.caption).foregroundStyle(Palette.coral) }
            HStack(alignment: .bottom, spacing: Metrics.s) {
                TextField(s("chat.placeholder"), text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...6)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Palette.surface))
                    .onSubmit(send)
                    // Return sends; Shift-Return adds a line (multi-line fields don't submit on Return by themselves).
                    .onKeyPress(.return, phases: .down) { press in
                        guard !press.modifiers.contains(.shift) else { return .ignored }
                        send()
                        return .handled
                    }
                    .accessibilityLabel(s("chat.placeholder"))
                if let pending {
                    Button { model.cancelChat(pending.id) } label: { Image(systemName: "stop.circle.fill").font(.title2) }
                        .buttonStyle(.borderless).foregroundStyle(Palette.coral)
                        .help(s("chat.stop")).accessibilityLabel(s("chat.stop"))
                } else {
                    Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                        .buttonStyle(.borderless).foregroundStyle(Palette.primary)
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .keyboardShortcut(.return, modifiers: .command)
                        .help(s("chat.send")).accessibilityLabel(s("chat.send"))
                }
            }
        }
        .padding(Metrics.m)
    }

    private func send() {
        let text = draft
        guard pending == nil, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        draft = ""
        error = nil
        Task {
            if let message = await model.sendChat(text, scope: scope) { error = message; draft = text }
            else if thread == nil { await observe() }
        }
    }

    private func handle(_ action: ChatWebView.Action) {
        switch action {
        case .cite(let lessonId, let blockId):
            guard let c = messages.lazy.flatMap(\.segments).flatMap(\.citations).first(where: { $0.lessonId == lessonId && $0.blockId == blockId }) else { return }
            if let onCite { onCite(c) } else { model.openCitation(c) }
        case .retry(let id): model.retryChat(id, scope: scope)
        case .remember(let id, let index): model.decideProposal(messageId: id, index: index, save: true, scope: scope)
        case .dismiss(let id, let index): model.decideProposal(messageId: id, index: index, save: false, scope: scope)
        }
    }

    private func observe() async {
        guard let db = model.database else { return }
        let chats = ChatRepository(db)
        archived = (try? chats.archivedThreads(scope)) ?? []
        guard let t = try? chats.thread(for: scope) else { return }
        thread = t
        do { for try await list in chats.observeMessages(t.id) { messages = list } } catch {}
    }
}

/// A read-only earlier conversation.
private struct ArchivedChatSheet: View {
    let thread: ChatThread
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @Environment(\.dismiss) private var dismiss
    @State private var messages: [ChatMessage] = []

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(s("chat.archived", s.date(thread.archivedAt ?? thread.updatedAt))).nFont(.headline)
                Spacer()
                Button(s("common.done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(Metrics.m)
            Divider()
            ChatWebView(messages: messages, labels: model.chatLabels, rightToLeft: s.language.isRightToLeft) { action in
                if case .cite(let l, let b) = action,
                   let c = messages.lazy.flatMap(\.segments).flatMap(\.citations).first(where: { $0.lessonId == l && $0.blockId == b }) {
                    dismiss(); model.openCitation(c)
                }
            }
        }
        .frame(width: 560, height: 620)
        .task { messages = (try? model.database.map { try ChatRepository($0).messages(thread.id) }) ?? [] }
    }
}

/// Offline transcript view. Updates replace the message list in place (no reload, no flicker).
struct ChatWebView: NSViewRepresentable {
    let messages: [ChatMessage]
    let labels: ChatLabels
    let rightToLeft: Bool
    var onAction: (Action) -> Void

    enum Action: Equatable {
        case cite(lessonId: String, blockId: String), retry(String), remember(String, Int), dismiss(String, Int)
    }

    func makeCoordinator() -> Coordinator { Coordinator(onAction: onAction) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(context.coordinator, name: "neurova")
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        context.coordinator.lastBody = ChatHTML.body(messages: messages, labels: labels)
        context.coordinator.direction = rightToLeft
        view.loadHTMLString(ChatHTML.page(messages: messages, labels: labels, uiRightToLeft: rightToLeft), baseURL: Bundle.main.resourceURL)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.onAction = onAction
        if context.coordinator.direction != rightToLeft {
            context.coordinator.direction = rightToLeft
            context.coordinator.lastBody = ChatHTML.body(messages: messages, labels: labels)
            view.loadHTMLString(ChatHTML.page(messages: messages, labels: labels, uiRightToLeft: rightToLeft), baseURL: Bundle.main.resourceURL)
            return
        }
        let body = ChatHTML.body(messages: messages, labels: labels)
        guard body != context.coordinator.lastBody else { return }
        context.coordinator.lastBody = body
        view.evaluateJavaScript("window.neurovaSetMessages(\(ReaderController.jsString(body)))")
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "neurova")
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var onAction: (Action) -> Void
        var lastBody = ""
        var direction = false
        init(onAction: @escaping (Action) -> Void) { self.onAction = onAction }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.navigationType == .other ? .allow : .cancel)
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let act = body["act"] as? String else { return }
            func id(_ key: String) -> String? { (body[key] as? String).map { String($0.prefix(64)) } }
            let index = min(max((body["idx"] as? Int) ?? 0, 0), 8)
            switch act {
            case "cite": if let l = id("lesson"), let b = id("block") { onAction(.cite(lessonId: l, blockId: b)) }
            case "retry": if let m = id("msg") { onAction(.retry(m)) }
            case "remember": if let m = id("msg") { onAction(.remember(m, index)) }
            case "dismiss": if let m = id("msg") { onAction(.dismiss(m, index)) }
            default: break
            }
        }
    }
}
