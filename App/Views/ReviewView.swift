import NeurovaDomain
import NeurovaStore
import SwiftUI

/// Side-by-side review: the original handwriting tile next to CORTANA's transcription.
/// Flagged items must be resolved or accepted before the import can be approved.
struct ReviewView: View {
    let importId: String
    @Environment(AppModel.self) private var model
    @Environment(\.strings) private var s
    @State private var detail: ImportDetail?
    @State private var segmentIndex = 0
    @State private var selectedBlock: String?
    @State private var zoom: CGFloat = 1
    @State private var error: String?

    var body: some View {
        Group {
            if let detail { content(detail) } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .background(Palette.background)
        .task(id: importId) { await observe() }
    }

    private func observe() async {
        guard let repo = model.importRepository else { return }
        do {
            for try await d in repo.observeDetail(importId) {
                detail = d
                // Closed elsewhere (approved/discarded): leave, unless navigation already moved on (e.g. to the new lesson).
                if let d, d.item.status != .awaitingReview {
                    if model.route == .review(importId) { model.route = .inbox }
                    return
                }
            }
        } catch { model.alertMessage = s("error.loadFailed") }
    }

    private func content(_ d: ImportDetail) -> some View {
        let segments = d.segments
        let seg = segments.indices.contains(segmentIndex) ? segments[segmentIndex] : segments.first
        return VStack(spacing: 0) {
            header(d)
            Divider()
            if let seg {
                HStack(spacing: 0) {
                    sourcePane(d, seg).frame(minWidth: 320, maxWidth: .infinity)
                    Divider()
                    blocksPane(d, seg).frame(minWidth: 360, maxWidth: .infinity)
                }
            }
        }
    }

    // MARK: Header

    private func header(_ d: ImportDetail) -> some View {
        let open = d.openFlagCount
        return HStack(spacing: Metrics.l) {
            Button { model.route = .inbox } label: { Image(systemName: "chevron.backward") }
                .buttonStyle(ClaySecondaryButtonStyle()).accessibilityLabel(s("nav.inbox"))
            VStack(alignment: .leading, spacing: 2) {
                Text(s("review.title", s.isolate(d.item.displayName))).nFont(.title).foregroundStyle(Palette.textPrimary).lineLimit(1)
                Text(open == 0 ? s("review.allChecked") : s("import.reviewFlags", s.number(open)))
                    .nFont(.callout).foregroundStyle(open == 0 ? Palette.tealLip : Palette.coral)
            }
            Spacer()
            if open > 0 {
                Button(s("review.nextFlag")) { jumpToNextFlag(d) }.buttonStyle(ClaySecondaryButtonStyle())
            }
            if let error { Text(error).nFont(.callout).foregroundStyle(Palette.coral) }
            Button { error = model.approveImport(importId) } label: { Label(s("review.approve"), systemImage: "checkmark.seal.fill") }
                .buttonStyle(ClayButtonStyle(fill: Palette.teal, lip: Palette.tealLip))
                .disabled(open > 0)
                .help(open > 0 ? s("review.notReady") : s("review.approveHelp"))
        }
        .padding(.horizontal, Metrics.xl).padding(.vertical, Metrics.m)
    }

    private func jumpToNextFlag(_ d: ImportDetail) {
        let openFlags = d.flags.filter { $0.status == .open }
        guard !openFlags.isEmpty else { return }
        let order = d.segments.map(\.id)
        let current = d.segments.indices.contains(segmentIndex) ? d.segments[segmentIndex].id : ""
        let sorted = openFlags.sorted { (order.firstIndex(of: $0.segmentId) ?? 0) < (order.firstIndex(of: $1.segmentId) ?? 0) }
        let next = sorted.first { (order.firstIndex(of: $0.segmentId) ?? 0) > (order.firstIndex(of: current) ?? -1) || ($0.segmentId == current && $0.blockId != selectedBlock) } ?? sorted[0]
        segmentIndex = order.firstIndex(of: next.segmentId) ?? 0
        selectedBlock = next.blockId
    }

    // MARK: Source (handwriting)

    private func sourcePane(_ d: ImportDetail, _ seg: SegmentRecord) -> some View {
        VStack(spacing: Metrics.s) {
            HStack {
                Button { segmentIndex = max(0, segmentIndex - 1); selectedBlock = nil } label: { Image(systemName: "chevron.left") }
                    .disabled(segmentIndex == 0).accessibilityLabel(s("review.prevPart"))
                let flagsHere = d.flags.filter { $0.segmentId == seg.id && $0.status == .open }.count
                Text(s("review.part", s.number(segmentIndex + 1), s.number(d.segments.count)))
                    .nFont(.headline).foregroundStyle(Palette.textPrimary)
                if flagsHere > 0 { Circle().fill(Palette.coral).frame(width: 8, height: 8) }
                Button { segmentIndex = min(d.segments.count - 1, segmentIndex + 1); selectedBlock = nil } label: { Image(systemName: "chevron.right") }
                    .disabled(segmentIndex >= d.segments.count - 1).accessibilityLabel(s("review.nextPart"))
                Spacer()
                if flagsHere > 0 {
                    // After looking at this part: accept its remaining flags and move on.
                    Button {
                        for f in d.flags where f.segmentId == seg.id && f.status == .open { model.resolveFlag(f, status: .accepted, resolution: nil) }
                        if segmentIndex < d.segments.count - 1 { segmentIndex += 1; selectedBlock = nil }
                    } label: { Label(s("review.partChecked", s.number(flagsHere)), systemImage: "checkmark.circle") }
                        .buttonStyle(.borderedProminent).tint(Palette.teal)
                        .help(s("review.partCheckedHelp"))
                }
                Button { zoom = max(0.5, zoom - 0.25) } label: { Image(systemName: "minus.magnifyingglass") }.accessibilityLabel(s("review.zoomOut"))
                Button { zoom = min(4, zoom + 0.25) } label: { Image(systemName: "plus.magnifyingglass") }.accessibilityLabel(s("review.zoomIn"))
            }
            .buttonStyle(.borderless)
            .environment(\.layoutDirection, .leftToRight)

            if seg.renderPath.isEmpty, let text = d.pages.first?.textLayer {
                ScrollView { Text(text).nFont(.body).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding() }
                    .background(Palette.surface).clipShape(RoundedRectangle(cornerRadius: 12))
            } else if let url = model.dataURL(seg.renderPath), let img = NSImage(contentsOf: url) {
                GeometryReader { geo in
                    ScrollView([.horizontal, .vertical]) {
                        let width = geo.size.width * zoom
                        let height = width * img.size.height / max(1, img.size.width)
                        ZStack(alignment: .topLeading) {
                            Image(nsImage: img).resizable().frame(width: width, height: height)
                            ForEach(d.currentBlocks(for: seg.id)) { b in
                                if let r = b.region {
                                    let flagged = d.flags.contains { $0.blockId == b.id && $0.status == .open }
                                    let selected = b.id == selectedBlock
                                    Rectangle()
                                        .fill((flagged ? Palette.coral : Palette.primary).opacity(selected ? 0.18 : 0.0001))
                                        .overlay(Rectangle().strokeBorder(flagged ? Palette.coral : Palette.primary,
                                                                          lineWidth: selected ? 3 : (flagged ? 1.5 : 0)))
                                        .frame(width: r.w * width, height: r.h * height)
                                        .offset(x: r.x * width, y: r.y * height)
                                        .onTapGesture { selectedBlock = b.id }
                                }
                            }
                        }
                        .environment(\.layoutDirection, .leftToRight)
                    }
                }
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                Text(s("review.imageMissing")).nFont(.callout).foregroundStyle(Palette.textSecondary).frame(maxHeight: .infinity)
            }
            if d.segments.filter({ $0.pageId == seg.pageId }).count > 1,
               let overview = model.dataURL(d.pages.first(where: { $0.id == seg.pageId })?.overviewPath), let img = NSImage(contentsOf: overview) {
                OverviewThumb(image: img, rect: seg.rect).frame(height: 120)
                    .accessibilityLabel(s("review.whereOnPage"))
            }
        }
        .padding(Metrics.l)
    }

    // MARK: Transcription

    private func blocksPane(_ d: ImportDetail, _ seg: SegmentRecord) -> some View {
        let blocks = d.currentBlocks(for: seg.id)
        let segFlags = d.flags.filter { $0.segmentId == seg.id }
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.m) {
                    ForEach(segFlags.filter { $0.blockId == nil }) { flag in
                        FlagBox(flag: flag, onAccept: { model.resolveFlag(flag, status: .accepted, resolution: nil) }, onPick: { _ in })
                    }
                    if blocks.isEmpty {
                        Text(s("review.noBlocks")).nFont(.callout).foregroundStyle(Palette.textSecondary)
                    }
                    ForEach(blocks) { b in
                        BlockReviewCard(block: b, flags: segFlags.filter { $0.blockId == b.id }, selected: b.id == selectedBlock,
                                        onSelect: { selectedBlock = b.id },
                                        onSave: { updated in save(updated, in: blocks, segment: seg.id) },
                                        onResolve: { flag, status, choice in resolve(flag, status: status, choice: choice, block: b, blocks: blocks, segment: seg.id) })
                            .id(b.id)
                    }
                }
                .padding(Metrics.l)
            }
            .onChange(of: selectedBlock) { _, id in if let id { withAnimation { proxy.scrollTo(id, anchor: .center) } } }
        }
    }

    private func save(_ updated: ExtractedBlock, in blocks: [ExtractedBlock], segment: String) {
        let new = blocks.map { $0.id == updated.id ? updated : $0 }
        model.saveReviewedBlocks(importId: importId, segmentId: segment, blocks: new)
    }

    /// Applies a chosen candidate to the block (if any) and closes the flag.
    private func resolve(_ flag: FlagRecord, status: FlagStatus, choice: String?, block: ExtractedBlock, blocks: [ExtractedBlock], segment: String) {
        if let choice {
            var b = block
            switch flag.kind {
            case .mathMismatch:
                if b.latex != nil { b.latex = choice } else { b.text = choice }
            case .uncertainReading:
                if let original = flag.candidates.first, original != choice, let range = b.text.range(of: original) {
                    b.text.replaceSubrange(range, with: choice)
                }
            default: break
            }
            if b != block { save(b, in: blocks, segment: segment) }
        }
        model.resolveFlag(flag, status: status, resolution: choice)
    }
}

/// The whole page with the current tile outlined.
private struct OverviewThumb: View {
    let image: NSImage
    let rect: NormalizedRect
    var body: some View {
        GeometryReader { geo in
            let aspect = image.size.width / max(1, image.size.height)
            let h = geo.size.height, w = h * aspect
            ZStack(alignment: .topLeading) {
                Image(nsImage: image).resizable().frame(width: w, height: h)
                Rectangle().strokeBorder(Palette.coral, lineWidth: 2)
                    .frame(width: rect.w * w, height: rect.h * h).offset(x: rect.x * w, y: rect.y * h)
            }
            .frame(width: w, height: h)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .frame(maxWidth: .infinity)
            .environment(\.layoutDirection, .leftToRight)
        }
    }
}

struct FlagBox: View {
    let flag: FlagRecord
    var onAccept: () -> Void
    var onPick: (String) -> Void
    @Environment(\.strings) private var s

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(s("flag.\(flag.kind.rawValue)"), systemImage: icon).nFont(.headline)
                .foregroundStyle(flag.status == .open ? Palette.coral : Palette.tealLip)
            Text(flag.explanation).nFont(.callout).foregroundStyle(Palette.textPrimary).fixedSize(horizontal: false, vertical: true)
            if flag.status == .open {
                if !flag.candidates.isEmpty {
                    Text(s("flag.pick")).nFont(.caption).foregroundStyle(Palette.textSecondary)
                    FlowButtons(items: flag.candidates, isMath: flag.kind == .mathMismatch, onPick: onPick)
                }
                Button(s("flag.accept"), action: onAccept).buttonStyle(ClaySecondaryButtonStyle())
            } else {
                Text(flag.resolution.map { s("flag.resolvedWith", $0) } ?? s("flag.accepted")).nFont(.caption).foregroundStyle(Palette.tealLip)
            }
        }
        .padding(Metrics.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill((flag.status == .open ? Palette.coral : Palette.teal).opacity(0.1)))
    }

    private var icon: String {
        switch flag.kind {
        case .mathMismatch: "function"; case .uncertainReading: "questionmark.circle.fill"
        case .lowConfidence: "eye.trianglebadge.exclamationmark"; case .unreadable: "eye.slash.fill"
        }
    }
}

/// Candidate choices; math candidates are rendered with KaTeX so signs and exponents are easy to compare.
private struct FlowButtons: View {
    let items: [String]
    let isMath: Bool
    var onPick: (String) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, c in
                Button { onPick(c) } label: {
                    HStack {
                        if isMath { MathView(latex: c, fontSize: 17).frame(maxWidth: .infinity) }
                        else {
                            Text(c).nFont(.body).frame(maxWidth: .infinity, alignment: .leading)
                                .environment(\.layoutDirection, PersianText.containsArabicScript(c) ? .rightToLeft : .leftToRight)
                        }
                        Image(systemName: "checkmark.circle")
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Palette.surface))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.stroke))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

struct BlockReviewCard: View {
    let block: ExtractedBlock
    let flags: [FlagRecord]
    let selected: Bool
    var onSelect: () -> Void
    var onSave: (ExtractedBlock) -> Void
    var onResolve: (FlagRecord, FlagStatus, String?) -> Void
    @Environment(\.strings) private var s
    @State private var editing = false
    @State private var draftText = ""
    @State private var draftLatex = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.s) {
            HStack {
                Text(s("block.\(block.type.rawValue)")).nFont(.caption).foregroundStyle(Palette.textSecondary)
                Text("\(s.number(Int((block.confidence * 100).rounded())))%").nFont(.caption)
                    .foregroundStyle(block.confidence < 0.7 ? Palette.coral : Palette.textSecondary)
                Spacer()
                Button(editing ? s("common.cancel") : s("common.edit")) {
                    if !editing { draftText = block.text; draftLatex = block.latex ?? "" }
                    editing.toggle()
                }
                .buttonStyle(.borderless)
            }
            if editing {
                TextEditor(text: $draftText).nFont(.body).frame(minHeight: 60)
                    .environment(\.layoutDirection, block.lang == .fa ? .rightToLeft : .leftToRight)
                    .scrollContentBackground(.hidden).padding(4)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Palette.background))
                if block.latex != nil || block.type == .formula {
                    TextField("LaTeX", text: $draftLatex).font(.system(.body, design: .monospaced)).textFieldStyle(.roundedBorder)
                        .environment(\.layoutDirection, .leftToRight)
                    if !draftLatex.isEmpty { MathView(latex: draftLatex) }
                }
                Button(s("common.save")) {
                    var b = block
                    b.text = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
                    b.latex = draftLatex.trimmingCharacters(in: .whitespaces).isEmpty ? nil : draftLatex
                    onSave(b)
                    for f in flags where f.status == .open { onResolve(f, .resolved, nil) }   // a manual correction settles it
                    editing = false
                }
                .buttonStyle(ClayButtonStyle())
            } else {
                if let latex = block.latex { MathView(latex: latex) }
                Text(block.text).nFont(block.type == .heading ? .headline : .body).foregroundStyle(Palette.textPrimary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .environment(\.layoutDirection, PersianText.containsArabicScript(block.text) ? .rightToLeft : .leftToRight)
                    .textSelection(.enabled)
            }
            ForEach(flags) { flag in
                FlagBox(flag: flag, onAccept: { onResolve(flag, .accepted, nil) }, onPick: { onResolve(flag, .resolved, $0) })
            }
        }
        .padding(Metrics.m)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(selected ? Palette.primary : (flags.contains { $0.status == .open } ? Palette.coral.opacity(0.6) : Palette.stroke),
                          lineWidth: selected ? 2.5 : 1.5))
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
    }
}
