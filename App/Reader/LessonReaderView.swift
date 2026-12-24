import NeurovaDomain
import NeurovaImport
import NeurovaReader
import NeurovaStore
import SwiftUI
import UniformTypeIdentifiers

/// A lesson read like a textbook: lecture content, CORTANA's additions and your notes, clearly separated.
struct LessonReaderView: View {
    let lessonId: String
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var reading: LessonReading?
    @State private var controller = ReaderController()
    @State private var search = ""
    @State private var matches: Int?
    @State private var sheet: ReaderSheet?
    @State private var showPrefs = false
    @State private var showTOC = true
    @State private var exporting = false
    /// Open by default in every lesson (user request); closing it is remembered.
    @AppStorage("lesson.chatOpen") private var showChat = true
    @State private var related: [RelatedLesson] = []
    /// The student's progress in this lesson's game. A reference box: the page updates itself on each event, so
    /// recording one must not re-render (and reload) the page; the next natural render picks the box up.
    @State private var game = GameBox()

    enum ReaderSheet: Identifiable {
        case source([SourceRef]), note(id: String?, anchor: String?, body: String), edit(LectureBlock), enrichment(EnrichmentBlock), versions
        case visual(Visual), fixVisual(Visual)
        var id: String {
            switch self {
            case .source(let r): "source-\(r.first?.blockId ?? "")"
            case .note(let id, let a, _): "note-\(id ?? a ?? "")"
            case .edit(let b): "edit-\(b.id)"
            case .enrichment(let e): "enr-\(e.id)"
            case .versions: "versions"
            case .visual(let v): "visual-\(v.id)"
            case .fixVisual(let v): "fix-\(v.id)"
            }
        }
    }

    var body: some View {
        // A plain side panel instead of `.inspector`: inside the split view's navigation stack the inspector's
        // toolbar bridge re-ran window constraint passes on every animation frame, which crashed the app.
        HStack(spacing: 0) {
            Group {
                if let reading { content(reading) } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            }
            if showChat {
                Divider()
                ChatPanel(scope: .lesson(lessonId), onCite: { c in
                    if c.lessonId == lessonId { controller.scrollTo(AppModel.anchor(for: c)) } else { model.openCitation(c) }
                }, compact: true)
                .frame(width: 360)
                .transition(.move(edge: .trailing))
            }
        }
        .background(Palette.background)
        .task(id: lessonId) {
            if model.pendingLessonId == lessonId { model.pendingLessonId = nil; model.pendingSubjectId = nil }   // navigation arrived
            if let anchor = model.pendingAnchor { model.pendingAnchor = nil; controller.scrollWhenReady(anchor) }   // from a chat citation
            await observe()
        }
        .sheet(item: $sheet) { which in sheetView(which).environment(model).environment(\.strings, s)
            .environment(\.layoutDirection, s.language.isRightToLeft ? .rightToLeft : .leftToRight) }
    }

    /// More pages for this lesson (e.g. the second half of the lecture): straight into the lesson, no Inbox detour.
    private func addNotes() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = InboxView.types
        if panel.runModal() == .OK { model.importFiles(panel.urls, intoLesson: lessonId) }
    }

    private func observe() async {
        guard let db = model.database else { return }
        do { for try await r in LessonContentRepository(db).observeReading(lessonId) { reading = r } }
        catch { model.alertMessage = s("error.loadFailed") }
    }

    // MARK: Layout

    private func content(_ r: LessonReading) -> some View {
        VStack(spacing: 0) {
            toolbar(r)
            banners(r)
            Divider()
            if let version = r.version {
                HStack(spacing: 0) {
                    if showTOC { toc(r, version).frame(width: 230); Divider() }
                    ReaderWebView(html: html(r, version), controller: controller) { handle($0, r) }
                        .background(Palette.surface)
                }
            } else {
                // Inside a ScrollView like every other empty state: wrapping text in an HStack without one made
                // SwiftUI's layout diverge here, which blanked the whole window (and with the old mascot, crashed it).
                ScrollView {
                    EmptyLessonView(lessonId: lessonId).frame(maxWidth: 900).frame(maxWidth: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func toolbar(_ r: LessonReading) -> some View {
        HStack(spacing: Metrics.m) {
            Button { showTOC.toggle() } label: { Image(systemName: "sidebar.leading") }
                .accessibilityLabel(s("reader.contents"))
            VStack(alignment: .leading, spacing: 0) {
                Text(s("reader.lessonLine", s.number(r.lesson.number)) + " · " + s.isolate(r.lesson.title)).nFont(.headline).foregroundStyle(Palette.textPrimary).lineLimit(1)
                Text(s.path(r.path)).nFont(.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
            }
            Spacer()
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.textSecondary)
                TextField(s("reader.search"), text: $search).textFieldStyle(.plain).frame(width: 150)
                    .onSubmit { Task { matches = await controller.find(search) } }
                if let matches { Text(s("reader.matches", s.number(matches))).nFont(.caption).foregroundStyle(Palette.textSecondary) }
            }
            .padding(6).background(RoundedRectangle(cornerRadius: 8).fill(Palette.surface))
            Button { addBookmark(r) } label: { Image(systemName: "bookmark") }.accessibilityLabel(s("reader.bookmark"))
            Button { showPrefs.toggle() } label: { Image(systemName: "textformat.size") }
                .accessibilityLabel(s("reader.prefs"))
                .popover(isPresented: $showPrefs) { ReaderPrefsView().environment(model).environment(\.strings, s).padding() }
            Button { sheet = .versions } label: { Label(s("reader.versions", s.number(r.versionCount)), systemImage: "clock.arrow.circlepath") }
            Button { exportPDF(r) } label: { Image(systemName: exporting ? "hourglass" : "square.and.arrow.up") }
                .disabled(exporting || r.version == nil).accessibilityLabel(s("reader.exportPDF"))
            Button { addNotes() } label: { Image(systemName: "square.and.arrow.down") }
                .help(s("lesson.addNotes")).accessibilityLabel(s("lesson.addNotes"))
            Menu {
                Button(s("generate.cards.lesson")) {
                    if let sid = try? model.libraryRepository?.location(ofLesson: lessonId)?.subjectId {
                        model.studyRoute = .generate(subjectId: sid, lessonIds: [lessonId], kind: .cards)
                    }
                }
                Button(s("generate.quiz.lesson")) {
                    if let sid = try? model.libraryRepository?.location(ofLesson: lessonId)?.subjectId {
                        model.studyRoute = .generate(subjectId: sid, lessonIds: [lessonId], kind: .quiz)
                    }
                }
                Divider()
                Button(s("design.redo")) { recompose() }
                Button(s("teach.redo")) { if let p = model.pipeline { Task { try? await p.requestTeach(lessonId: lessonId) } } }
            } label: { Image(systemName: "rectangle.stack.badge.plus") }
            .menuStyle(.borderlessButton).fixedSize()
            .help(s("generate.title")).accessibilityLabel(s("generate.title"))
            Button { showChat.toggle() } label: { Image(systemName: "bubble.left.and.text.bubble.right.fill") }
                .help(s("chat.ask.lesson")).accessibilityLabel(s("chat.ask"))
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, Metrics.l).padding(.vertical, Metrics.s)
    }

    @ViewBuilder private func banners(_ r: LessonReading) -> some View {
        // A lesson without CORTANA's design (e.g. her first try was interrupted): one tap to get it (D73).
        if let v = r.version, v.enrichment.design == nil, !r.composing, !r.cortanaUpdating, r.composeError == nil {
            banner(icon: "wand.and.stars", text: s("design.missing"), color: Palette.primary) {
                Button(s("design.now")) { recompose() }.buttonStyle(ClayButtonStyle())
            }
        }
        if r.cortanaUpdating && !r.composing {
            banner(icon: "sparkles", text: s("teach.updating"), color: Palette.primary) { ProgressView().controlSize(.small) }
        }
        if r.composing {
            banner(icon: "sparkles", text: s("reader.composing"), color: Palette.primary) { ProgressView().controlSize(.small) }
        } else if let error = r.composeError {
            banner(icon: "exclamationmark.triangle.fill", text: s("reader.composeFailed", error), color: Palette.coral) {
                Button(s("import.retry")) { recompose() }.buttonStyle(ClaySecondaryButtonStyle())
            }
        }
        if let v = r.version, v.createdBy == .cortana, let report = v.report, !report.isClean {
            banner(icon: "checkmark.shield.fill", text: reportText(report), color: Palette.teal) { EmptyView() }
        }
        if r.lesson.status == .inReview, r.version != nil, !r.composing {
            banner(icon: "eye.fill", text: s("reader.reviewPrompt"), color: Palette.sunLip) {
                Button(s("reader.publish")) { publish() }.buttonStyle(ClayButtonStyle(fill: Palette.teal, lip: Palette.tealLip))
            }
        }
    }

    private func banner<A: View>(icon: String, text: String, color: Color, @ViewBuilder action: () -> A) -> some View {
        HStack(spacing: Metrics.m) {
            Image(systemName: icon).foregroundStyle(color)
            // No vertical fixedSize: measured at zero width it claimed ~1000 pt and pushed the window content under the toolbar.
            Text(text).nFont(.callout).foregroundStyle(Palette.textPrimary).lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer()
            action()
        }
        .padding(.horizontal, Metrics.l).padding(.vertical, Metrics.s)
        .background(color.opacity(0.1))
    }

    private func reportText(_ r: CompositionReport) -> String {
        var parts: [String] = []
        if r.restoredSources > 0 { parts.append(s("report.restored", s.number(r.restoredSources))) }
        if r.revertedToOriginal > 0 { parts.append(s("report.reverted", s.number(r.revertedToOriginal))) }
        if r.movedToEnrichment > 0 { parts.append(s("report.moved", s.number(r.movedToEnrichment))) }
        if r.trimmedEnrichment + r.droppedUnanchored > 0 { parts.append(s("report.trimmed", s.number(r.trimmedEnrichment + r.droppedUnanchored))) }
        return s("report.prefix") + " " + parts.joined(separator: s("list.separator"))
    }

    private func toc(_ r: LessonReading, _ v: LessonVersion) -> some View {
        List {
            Section(s("reader.contents")) {
                ForEach(Array(v.lecture.sections.enumerated()), id: \.element.id) { i, sec in
                    Button { controller.scrollTo(sec.id) } label: {
                        Text(sec.title ?? s("reader.part", s.number(i + 1))).nFont(.callout).lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }
            }
            if !r.bookmarks.isEmpty {
                Section(s("reader.bookmarks")) {
                    ForEach(r.bookmarks) { b in
                        Button { controller.scrollTo(b.blockId.map { "b-\($0)" } ?? b.label) } label: {
                            Label(b.label, systemImage: "bookmark.fill").nFont(.callout).lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(s("common.delete"), role: .destructive) {
                                if let db = model.database { try? LessonContentRepository(db).removeBookmark(b.id) }
                            }
                        }
                    }
                }
            }
            if !r.notes.isEmpty {
                Section(s("reader.notes")) {
                    ForEach(r.notes) { n in
                        Button { n.anchorBlockId.map { controller.scrollTo("b-\($0)") } } label: {
                            Text(n.body).nFont(.callout).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if !related.isEmpty {
                Section(s("reader.related")) {
                    ForEach(related) { l in
                        Button { model.openLesson(l.lessonId) } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(s("reader.lessonLine", s.number(l.number)) + " · " + s.isolate(l.title)).nFont(.callout).lineLimit(2)
                                Text(s("reader.related.why", s.list(l.sharedTerms))).nFont(.caption).foregroundStyle(Palette.textSecondary).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .task(id: lessonId) { related = (try? model.search?.relatedLessons(lessonId)) ?? [] }
    }

    // MARK: Rendering

    private func html(_ r: LessonReading, _ v: LessonVersion) -> String {
        // One tiny indexed read, once per lesson; afterwards the box is kept current by the page's events.
        if game.lessonId != lessonId { game.load(lessonId, from: model.learning) }
        return LessonHTML.render(
            title: r.lesson.title,
            subtitle: s("reader.lessonLine", s.number(r.lesson.number)) + " · " + s.path(r.path) + " · "
                + s("reader.versionLine", s.number(v.number), s("author.\(v.createdBy.rawValue)")),
            lecture: v.lecture, enrichment: v.enrichment,
            notes: r.notes.map { ReaderNote(id: $0.id, anchorBlockId: $0.anchorBlockId, body: $0.body) },
            highlighted: Set(r.highlights.map(\.blockId)), labels: labels, prefs: model.readerPreferences,
            uiRightToLeft: s.language.isRightToLeft, game: game.value, gameLabels: gameLabels)
    }

    private var gameLabels: GameLabels {
        var g = GameLabels(level: s("game.level"), xp: s("game.xp"), checkpoint: s("game.checkpoint"), correct: s("game.correct"),
                           wrong: s("game.wrong"), finishTitle: s("game.finishTitle"), finishBody: s("game.finishBody"),
                           keyIdea: s("game.keyIdea"), examTip: s("game.examTip"), mistake: s("game.mistake"))
        g.kinds = Dictionary(uniqueKeysWithValues: ["overview", "deepDive", "workedExample", "analogy", "connection", "pitfall", "summary", "example"]
            .map { ($0, s("teach.\($0)")) })
        g.roadmap = s("teach.roadmap"); g.editVisual = s("visual.edit"); g.fixVisual = s("visual.fix")
        return g
    }

    private func recordGame(_ event: LearningRepository.LessonGameEvent) {
        do { try model.learning?.recordGame(event, lessonId: lessonId) } catch { /* progress only; never interrupt reading */ }
    }

    private var labels: ReaderLabels {
        ReaderLabels(cortana: "CORTANA", yourNote: s("reader.yourNote"), source: s("reader.source"), addNote: s("reader.addNote"),
                     highlight: s("reader.highlight"), definition: s("block.definition"), example: s("block.example"),
                     diagram: s("block.diagram"), edit: s("common.edit"))
    }

    // MARK: Actions

    private func handle(_ action: ReaderWebView.ReaderAction, _ r: LessonReading) {
        guard let v = r.version, let db = model.database else { return }
        let repo = LessonContentRepository(db)
        func block(_ id: String) -> LectureBlock? { v.lecture.blocks.first { $0.id == id } }
        switch action {
        case .source(let id): if let b = block(id) { sheet = .source(b.sources) }
        case .addNote(let id): sheet = .note(id: nil, anchor: id, body: "")
        case .highlight(let id): _ = try? repo.toggleHighlight(lessonId: lessonId, blockId: id)
        case .edit(let id): if let b = block(id) { sheet = .edit(b) }
        case .editNote(let id): if let n = r.notes.first(where: { $0.id == id }) { sheet = .note(id: n.id, anchor: n.anchorBlockId, body: n.body) }
        case .enrichment(let id): if let e = v.enrichment.blocks.first(where: { $0.id == id }) { sheet = .enrichment(e) }
        case .readToEnd: model.recordLessonRead(lessonId)
        case .levelDone(let id): recordGame(.level(sectionId: id)); game.value.levelsDone.insert(id)
        case .checkpoint(let id, let correct):
            if game.value.answered[id] == nil { game.value.answered[id] = correct }
            recordGame(.checkpoint(id: id, correct: correct))
        case .finished: recordGame(.finished); game.value.finished = true
        case .visual(let id, let fix):
            if let visual = v.enrichment.design?.visuals.first(where: { $0.id == id }) { sheet = fix ? .fixVisual(visual) : .visual(visual) }
        }
    }

    private func addBookmark(_ r: LessonReading) {
        Task {
            let section = await controller.visibleSection()
            let title = r.version?.lecture.sections.first { $0.id == section }?.title ?? r.lesson.title
            let firstBlock = r.version?.lecture.sections.first { $0.id == section }?.blocks.first?.id
            try? model.lessonContent?.addBookmark(lessonId: lessonId, blockId: firstBlock, label: title)
        }
    }

    private func publish() {
        do { try model.lessonContent?.publish(lessonId) } catch { model.alertMessage = s("error.saveFailed") }
    }

    private func recompose() {
        guard let p = model.pipeline else { return }
        Task { try? await p.recompose(lessonId: lessonId) }
    }

    private func exportPDF(_ r: LessonReading) {
        guard let v = r.version else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "\(r.lesson.number) - \(r.lesson.title).pdf"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var prefs = model.readerPreferences
        prefs.theme = .light
        let html = LessonHTML.render(title: r.lesson.title, subtitle: s("reader.lessonLine", s.number(r.lesson.number)) + " · " + s.path(r.path),
                                     lecture: v.lecture, enrichment: v.enrichment,
                                     notes: r.notes.map { ReaderNote(id: $0.id, anchorBlockId: $0.anchorBlockId, body: $0.body) },
                                     highlighted: Set(r.highlights.map(\.blockId)), labels: labels, prefs: prefs,
                                     uiRightToLeft: s.language.isRightToLeft, forPrint: true)
        exporting = true
        Task {
            let ok = await PDFExporter.export(html: html, to: url)
            exporting = false
            if ok { NSWorkspace.shared.activateFileViewerSelecting([url]) } else { model.alertMessage = s("reader.exportFailed") }
        }
    }

    @ViewBuilder private func sheetView(_ which: ReaderSheet) -> some View {
        switch which {
        case .source(let refs): SourceSheet(refs: refs)
        case .note(let id, let anchor, let body): NoteSheet(lessonId: lessonId, noteId: id, anchor: anchor, initial: body)
        case .edit(let b): BlockEditSheet(lessonId: lessonId, block: b)
        case .enrichment(let e): EnrichmentSheet(lessonId: lessonId, block: e)
        case .versions: VersionsSheet(lessonId: lessonId)
        case .visual(let v): VisualEditSheet(lessonId: lessonId, visual: v)
        case .fixVisual(let v): VisualFixSheet(lessonId: lessonId, visual: v)
        }
    }
}

/// Holds the lesson game state without being observed (see `LessonReaderView.game`).
final class GameBox {
    var lessonId: String?
    var value = ReaderGame()

    func load(_ lessonId: String, from learning: LearningRepository?) {
        self.lessonId = lessonId
        let r = (try? learning?.gameRecord(lessonId: lessonId)) ?? .init()
        value = ReaderGame(answered: r.answered, levelsDone: r.levels, finished: r.finished)
    }
}
