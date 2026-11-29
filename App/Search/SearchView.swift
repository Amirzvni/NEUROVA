import Cortana
import NeurovaDomain
import NeurovaStore
import SwiftUI

/// Search everything: instant full-text search (works offline), or ask CORTANA to turn a question into a search.
struct SearchView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var hits: [SearchHit] = []
    @State private var filter: Filter = .all
    @State private var rewritten: RewrittenQuery?
    @State private var asking = false
    @State private var askError: String?
    @FocusState private var focused: Bool

    enum Filter: String, CaseIterable {
        case all, lessons, notes, study, chat, other
        var kinds: Set<SearchKind>? {
            switch self {
            case .all: nil
            case .lessons: [.lesson, .block, .enrichment, .subject, .campus, .term]
            case .notes: [.note]
            case .study: [.card, .question, .examPrep]
            case .chat: [.chat, .memory]
            case .other: [.calendar, .importItem]
            }
        }
    }

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Metrics.m) {
                HStack(spacing: Metrics.s) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Palette.textSecondary)
                    TextField(s("search.placeholder"), text: $model.searchText)
                        .textFieldStyle(.plain).nFont(.title).focused($focused)
                        .onSubmit { run() }
                        .accessibilityLabel(s("search.placeholder"))
                    if asking { ProgressView().controlSize(.small) }
                    Button { ask() } label: { Label(s("search.ask"), systemImage: "sparkles") }
                        .buttonStyle(ClaySecondaryButtonStyle())
                        .disabled(model.searchText.trimmingCharacters(in: .whitespaces).isEmpty || asking)
                        .help(s("search.ask.help"))
                }
                .padding(Metrics.m)
                .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Palette.surface))
                Picker("", selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { Text(s("search.filter.\($0.rawValue)")).tag($0) }
                }
                .labelsHidden().pickerStyle(.segmented)
                if let r = rewritten {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "sparkles").foregroundStyle(Palette.primary)
                        Text(s("search.rewritten", s.list(r.phrases))).nFont(.caption).foregroundStyle(Palette.textSecondary)
                        Button(s("search.plain")) { rewritten = nil; run() }.buttonStyle(.borderless).nFont(.caption)
                    }
                }
                if let askError { Text(askError).nFont(.caption).foregroundStyle(Palette.coral) }
            }
            .padding(Metrics.xl)
            Divider()
            results
        }
        .background(Palette.background)
        .onAppear { focused = true; run() }
        .onChange(of: model.searchText) { _, _ in rewritten = nil; askError = nil; run() }
        .onChange(of: filter) { _, _ in run() }
    }

    @ViewBuilder private var results: some View {
        if model.searchText.trimmingCharacters(in: .whitespaces).isEmpty {
            ScrollView { EmptyState(mood: .happy, title: s("search.empty.title"), message: s("search.empty.body")).padding(Metrics.xl) }
            Spacer()
        } else if hits.isEmpty {
            ScrollView { EmptyState(mood: .thinking, title: s("search.none.title"), message: s("search.none.body")).padding(Metrics.xl) }
            Spacer()
        } else {
            List(hits) { hit in
                Button { model.open(hit) } label: { row(hit) }.buttonStyle(.plain)
            }
            .listStyle(.inset)
        }
    }

    private func row(_ hit: SearchHit) -> some View {
        HStack(alignment: .top, spacing: Metrics.m) {
            Image(systemName: icon(hit.kind)).foregroundStyle(Palette.primary).frame(width: 22).padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(s.isolate(hit.title.isEmpty ? s("search.kind.\(hit.kind.rawValue)") : hit.title)).nFont(.headline)
                        .foregroundStyle(Palette.textPrimary).lineLimit(1)
                    Text(s("search.kind.\(hit.kind.rawValue)")).nFont(.caption).foregroundStyle(Palette.textSecondary)
                        .padding(.horizontal, 6).background(Capsule().fill(Palette.stroke.opacity(0.6)))
                }
                if !hit.snippet.isEmpty, ![.lesson, .subject, .campus, .term].contains(hit.kind) {
                    snippet(hit.snippet).lineLimit(2)
                }
                if !hit.context.isEmpty {
                    Text(context(hit)).nFont(.caption).foregroundStyle(Palette.textSecondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private func snippet(_ parts: [SnippetPart]) -> Text {
        let rtl = PersianText.replyLanguage(for: parts.map(\.text).joined()) == .persian
        return parts.reduce(Text(rtl ? "\u{200F}" : "\u{200E}")) { acc, p in
            acc + (p.match ? Text(p.text).bold().foregroundColor(Palette.primary) : Text(p.text).foregroundColor(Palette.textPrimary))
        }
        .font(Typography.font(size: 14, weight: .regular, persian: rtl))
    }

    private func context(_ hit: SearchHit) -> String {
        var parts: [String] = []
        if let sid = hit.subjectId, let name = model.subjectList.first(where: { $0.id == sid })?.name { parts.append(name) }
        if let n = hit.lessonNumber, hit.kind != .lesson { parts.append(s("reader.lessonLine", s.number(n))) }
        return s.path(parts)
    }

    private func icon(_ k: SearchKind) -> String {
        switch k {
        case .campus: "building.columns.fill"
        case .term: "calendar"
        case .subject: "book.closed.fill"
        case .lesson: "doc.text.fill"
        case .block: "text.alignleft"
        case .enrichment: "sparkles"
        case .note: "note.text"
        case .card: "rectangle.stack.fill"
        case .question: "checklist"
        case .chat: "bubble.left.and.bubble.right.fill"
        case .memory: "brain.head.profile"
        case .calendar: "flag.checkered"
        case .importItem: "tray.and.arrow.down.fill"
        case .examPrep: "graduationcap.fill"
        }
    }

    // MARK: Running

    private func run() {
        guard let repo = model.search else { return }
        var query = rewritten?.query ?? .plain(model.searchText)
        if let k = filter.kinds { query.kinds = query.kinds.map { $0.intersection(k) } ?? k }
        hits = (try? repo.search(query)) ?? []
    }

    private func ask() {
        guard let rewriter = model.searchRewriter else { askError = s("search.ask.failed"); return }
        asking = true
        askError = nil
        let question = model.searchText
        let subjects = model.subjectList
        Task {
            do {
                let r = try await rewriter.rewrite(question, subjects: subjects)
                if model.searchText == question { rewritten = r; run() }
            } catch {
                askError = s("search.ask.failed")                 // plain results stay on screen
            }
            asking = false
        }
    }
}
