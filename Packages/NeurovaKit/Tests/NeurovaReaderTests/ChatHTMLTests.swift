import Foundation
import NeurovaDomain
import Testing
@testable import NeurovaReader

@Suite struct ChatHTMLTests {
    let labels = ChatLabels(you: "You", cortana: "CORTANA", outside: "Outside your notes", retry: "Retry", remember: "Remember",
                            dismiss: "No thanks", saved: "Remembered", rememberPrompt: "Remember this?", citationHelp: "Open in lesson",
                            failure: { $0 == .notLoggedIn ? "Log in to Claude Code." : "Something went wrong." },
                            citation: { "L\($0.lessonNumber)" })

    func reply(_ segments: [ChatSegment], proposals: [MemoryProposal] = [], status: ChatMessageStatus = .done, error: String? = nil) -> ChatMessage {
        ChatMessage(id: "r1", threadId: "t", role: .cortana, text: "", segments: segments, proposals: proposals, status: status,
                    error: error, createdAt: .now)
    }

    @Test func citationsOutsideLabelsAndMath() {
        let c = ChatCitation(lessonId: "lesson-1", blockId: "lb-9", lessonNumber: 3, lessonTitle: "GDP", layer: .lecture)
        let html = ChatHTML.body(messages: [
            ChatMessage(id: "q", threadId: "t", role: .user, text: "GDP چیه؟", status: .done, createdAt: .now),
            reply([ChatSegment(text: "طبق جزوه $GDP = C + I + G$ است.", citations: [c], outsideNotes: false),
                   ChatSegment(text: "In general, GDP excludes transfers.", citations: [], outsideNotes: true)]),
        ], labels: labels)
        #expect(html.contains("class=\"msg user\""))
        #expect(html.contains("data-lesson=\"lesson-1\" data-block=\"lb-9\""))
        #expect(html.contains(">L3</button>"))
        #expect(html.contains("data-tex=\"GDP = C + I + G\""))
        // Direction comes from the sentence, not from the label or chips in front of it.
        #expect(html.contains("<p class=\"seg outside\" dir=\"ltr\"><bdi class=\"olabel\">Outside your notes</bdi>"))
        #expect(html.contains("<p class=\"seg\" dir=\"rtl\">"))
        #expect(html.contains("class=\"msg user\" dir=\"rtl\""))
    }

    @Test func oneChipPerLessonAndLayer() {
        func c(_ b: String, _ layer: ChatCitation.Layer = .lecture) -> ChatCitation {
            ChatCitation(lessonId: "L", blockId: b, lessonNumber: 3, lessonTitle: "t", layer: layer)
        }
        let html = ChatHTML.body(messages: [reply([ChatSegment(text: "x", citations: [c("b1"), c("b2"), c("b3"), c("n1", .note)], outsideNotes: false)])],
                                 labels: labels)
        #expect(html.components(separatedBy: "class=\"cite ").count - 1 == 2)
        #expect(html.contains("data-block=\"b1\"") && !html.contains("data-block=\"b2\""))
        #expect(html.contains("data-block=\"n1\""))
    }

    @Test func everythingIsEscaped() {
        let html = ChatHTML.body(messages: [
            ChatMessage(id: "q\"><script>", threadId: "t", role: .user, text: "<img src=x onerror=alert(1)>", status: .done, createdAt: .now),
            reply([ChatSegment(text: "<script>alert(1)</script>", citations: [], outsideNotes: false)],
                  proposals: [MemoryProposal(kind: .fact, content: "<b>x</b>")]),
        ], labels: labels)
        #expect(!html.contains("<script>"))
        #expect(!html.contains("<img"))
        #expect(!html.contains("<b>x"))
        #expect(html.contains("&lt;script&gt;"))
    }

    @Test func pendingFailedAndProposalStates() {
        let pending = ChatHTML.body(messages: [reply([], status: .pending)], labels: labels)
        #expect(pending.contains("aria-busy=\"true\""))
        let failed = ChatHTML.body(messages: [reply([], status: .failed, error: ChatFailure.notLoggedIn.rawValue)], labels: labels)
        #expect(failed.contains("Log in to Claude Code.") && failed.contains("data-act=\"retry\" data-msg=\"r1\""))
        let seg = [ChatSegment(text: "ok", citations: [], outsideNotes: false)]
        let proposed = ChatHTML.body(messages: [reply(seg, proposals: [MemoryProposal(kind: .preference, content: "Prefers English")])], labels: labels)
        #expect(proposed.contains("data-act=\"remember\" data-msg=\"r1\" data-idx=\"0\""))
        let saved = ChatHTML.body(messages: [reply(seg, proposals: [MemoryProposal(kind: .preference, content: "x", state: .saved),
                                                                    MemoryProposal(kind: .goal, content: "gone", state: .dismissed)])], labels: labels)
        #expect(saved.contains("Remembered") && !saved.contains("gone") && !saved.contains("data-act=\"remember\""))
    }

    @Test func pageIsOfflineWithStrictCSP() {
        let page = ChatHTML.page(messages: [], labels: labels, uiRightToLeft: true)
        #expect(page.contains("default-src 'none'"))
        #expect(page.contains("dir=\"rtl\""))
        #expect(!page.contains("http://") && !page.contains("https://"))
    }
}
