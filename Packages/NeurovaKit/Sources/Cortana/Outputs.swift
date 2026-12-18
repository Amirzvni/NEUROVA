import Foundation
import NeurovaDomain

public enum OutputError: Error, Equatable, Sendable {
    case malformed(String)
}

// MARK: - Transcription output

struct TranscribeOutput: Decodable {
    struct RawRegion: Decodable { var x: Double; var y: Double; var w: Double; var h: Double }
    struct RawUncertainty: Decodable { var fragment: String; var reason: String; var alternatives: [String]?; var kind: String? }
    struct RawBlock: Decodable {
        var type: String; var lang: String; var text: String; var latex: String?
        var confidence: Double; var region: RawRegion?; var uncertainties: [RawUncertainty]?
    }
    var unreadable: Bool
    var blocks: [RawBlock]
}

public enum OutputDecoder {
    /// Decodes and sanitizes a transcription. Ids are assigned here (never trusted from the model):
    /// `s<segmentIndex>-b<n>` in reading order.
    public static func transcription(_ json: Data, segmentIndex: Int) throws -> (blocks: [ExtractedBlock], unreadable: Bool) {
        let raw: TranscribeOutput
        do { raw = try JSONDecoder().decode(TranscribeOutput.self, from: json) }
        catch { throw OutputError.malformed("transcription: \(error.localizedDescription)") }
        var blocks: [ExtractedBlock] = []
        for b in raw.blocks {
            let text = b.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let latex = b.latex?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            guard !text.isEmpty || latex != nil else { continue }
            var region = b.region.map { NormalizedRect(x: $0.x, y: $0.y, w: $0.w, h: $0.h) }
            if let r = region {
                // Clamp slightly-out-of-bounds boxes; drop nonsense.
                let c = NormalizedRect(x: max(0, r.x), y: max(0, r.y), w: min(r.w, 1 - max(0, r.x)), h: min(r.h, 1 - max(0, r.y)))
                region = c.isValid ? c : nil
            }
            let confidence = b.confidence.isFinite ? min(1, max(0, b.confidence)) : 0
            blocks.append(ExtractedBlock(
                id: "s\(segmentIndex)-b\(blocks.count)",
                type: BlockType(rawValue: b.type) ?? .paragraph,
                lang: BlockLanguage(rawValue: b.lang) ?? .mixed,
                text: text, latex: latex, region: region, confidence: confidence,
                uncertainties: (b.uncertainties ?? []).map {
                    Uncertainty(fragment: String($0.fragment.prefix(300)), reason: String($0.reason.prefix(300)),
                                alternatives: Array(($0.alternatives ?? []).prefix(5)), kind: $0.kind.flatMap(UncertaintyKind.init(rawValue:)))
                }))
        }
        return (blocks, raw.unreadable && blocks.isEmpty)
    }

    struct SettleOutput: Decodable {
        struct Item: Decodable { var id: String; var text: String; var latex: String?; var note: String? }
        var items: [Item]
    }

    /// CORTANA's final readings for doubtful blocks. Unknown ids and empty answers are dropped.
    public static func settlement(_ json: Data, expected: Set<String>) throws -> [String: (text: String, latex: String?, note: String?)] {
        let raw: SettleOutput
        do { raw = try JSONDecoder().decode(SettleOutput.self, from: json) }
        catch { throw OutputError.malformed("settlement: \(error.localizedDescription)") }
        var out: [String: (String, String?, String?)] = [:]
        for item in raw.items where expected.contains(item.id) {
            let text = PersianText.normalize(item.text.trimmingCharacters(in: .whitespacesAndNewlines))
            let latex = item.latex?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            guard !text.isEmpty || latex != nil else { continue }
            out[item.id] = (text.isEmpty ? (latex ?? "") : text, latex, item.note.map { String($0.prefix(300)) })
        }
        return out
    }

    struct VerifyOutput: Decodable {
        struct Item: Decodable { var id: String; var reading: String; var note: String? }
        var items: [Item]
    }

    /// Second readings keyed by block id; ids not in `expected` are ignored.
    public static func verification(_ json: Data, expected: Set<String>) throws -> [String: (reading: String, note: String?)] {
        let raw: VerifyOutput
        do { raw = try JSONDecoder().decode(VerifyOutput.self, from: json) }
        catch { throw OutputError.malformed("verification: \(error.localizedDescription)") }
        var out: [String: (String, String?)] = [:]
        for item in raw.items where expected.contains(item.id) { out[item.id] = (item.reading, item.note) }
        return out
    }

    struct RouteOutput: Decodable {
        var subjectId: String?; var newSubjectName: String?; var lessonNumber: Int?; var continuesLessonId: String?
        var title: String; var confidence: Double; var reason: String
    }

    /// Decodes a routing suggestion; ids not in the library are dropped (never trusted).
    public static func route(_ json: Data, subjectIds: Set<String>, lessonIds: Set<String>) throws -> DestinationSuggestion {
        let raw: RouteOutput
        do { raw = try JSONDecoder().decode(RouteOutput.self, from: json) }
        catch { throw OutputError.malformed("route: \(error.localizedDescription)") }
        return DestinationSuggestion(
            subjectId: raw.subjectId.flatMap { subjectIds.contains($0) ? $0 : nil },
            newSubjectName: raw.newSubjectName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty.map { String($0.prefix(120)) },
            lessonNumber: raw.lessonNumber.flatMap { (1...999).contains($0) ? $0 : nil },
            continuesLessonId: raw.continuesLessonId.flatMap { lessonIds.contains($0) ? $0 : nil },
            title: String(raw.title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)),
            confidence: raw.confidence.isFinite ? min(1, max(0, raw.confidence)) : 0,
            reason: String(raw.reason.prefix(400)))
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

// MARK: - Math comparison

/// Compares two independent readings of the same math. Formatting differences are ignored;
/// any difference in symbols, signs, exponents or numbers counts.
public enum MathComparator {
    public static func normalizeLatex(_ s: String) -> String {
        var t = PersianDigits.toLatin(s)
        let replacements: [(String, String)] = [
            ("\u{2212}", "-"), ("\u{2013}", "-"), ("×", "\\times"), ("÷", "\\div"), ("·", "\\cdot"), ("≤", "\\leq"),
            ("≥", "\\geq"), ("≠", "\\neq"), ("\\le ", "\\leq "), ("\\ge ", "\\geq "), ("\\dfrac", "\\frac"), ("\\tfrac", "\\frac"),
            ("\\left", ""), ("\\right", ""), ("\\,", ""), ("\\;", ""), ("\\!", ""), ("\\:", ""), ("\\quad", ""), ("\\qquad", ""),
            ("\\displaystyle", ""), ("\\ ", ""), ("$", ""),
        ]
        for (a, b) in replacements { t = t.replacingOccurrences(of: a, with: b) }
        // \text{..} / \mathrm{..} / \operatorname{..} → contents
        t = t.replacingOccurrences(of: #"\\(?:text|mathrm|operatorname|mathit|textrm)\{([^{}]*)\}"#, with: "$1", options: .regularExpression)
        t = t.filter { !$0.isWhitespace }
        // {x} → x for single tokens, repeatedly (^{2} → ^2)
        var previous = ""
        while previous != t {
            previous = t
            t = t.replacingOccurrences(of: #"\{([A-Za-z0-9])\}"#, with: "$1", options: .regularExpression)
        }
        while let last = t.last, ".,;".contains(last) { t.removeLast() }
        return t
    }

    /// The numbers and math operators in a piece of text, in order (for non-formula blocks with numbers).
    public static func numericSignature(_ s: String) -> [String] {
        let t = PersianDigits.toLatin(s).replacingOccurrences(of: "\u{2212}", with: "-").replacingOccurrences(of: "٪", with: "%")
        var out: [String] = [], current = ""
        for ch in t {
            if ch.isASCII && ch.isNumber || (ch == "." && !current.isEmpty) { current.append(ch); continue }
            if !current.isEmpty { out.append(current); current = "" }
            if "+-=×÷^/<>%".contains(ch) { out.append(String(ch)) }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    /// The mathematical skeleton of a reading: words (\\text{..}, Persian letters), connector arrows (← →)
    /// and ellipses are removed, so only symbols, signs, exponents, digits and variables are compared.
    /// Vertical arrows (↑ ↓, "increases/decreases") are kept because they carry meaning.
    public static func mathSkeleton(_ s: String) -> String {
        var t = s
        t = t.replacingOccurrences(of: #"\\(?:text|textrm|mbox)\{[^{}]*\}"#, with: "", options: .regularExpression)
        // Pure presentation (underline/box/color) is not math.
        t = t.replacingOccurrences(of: #"\\(?:color|textcolor)\{[^{}]*\}"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\\(?:underline|boxed)\{([^{}]*)\}"#, with: "$1", options: .regularExpression)
        for (a, b) in [("\\uparrow", "↑"), ("\\downarrow", "↓"), ("\\Uparrow", "↑"), ("\\Downarrow", "↓")] { t = t.replacingOccurrences(of: a, with: b) }
        for arrow in ["\\longrightarrow", "\\longleftarrow", "\\rightarrow", "\\leftarrow", "\\Rightarrow", "\\Leftarrow",
                      "\\to", "\\gets", "\\ldots", "\\dots", "\\cdots", "←", "→", "⟵", "⟶", "⇒", "⇐", "…"] {
            t = t.replacingOccurrences(of: arrow, with: "")
        }
        t = PersianDigits.toLatin(t)
        t = String(t.unicodeScalars.filter { $0.isASCII || "↑↓×÷·≤≥≠−–πΔ∑∫√∞αβγθλμσ".unicodeScalars.contains($0) }.map(Character.init))
        return normalizeLatex(t)
    }

    /// True when the two readings agree. An empty second reading (region not found) is not a disagreement.
    public static func agree(first block: ExtractedBlock, second reading: String) -> Bool {
        guard !reading.trimmingCharacters(in: .whitespaces).isEmpty else { return true }
        if block.type == .formula || block.latex != nil {
            let a = mathSkeleton(block.latex ?? block.text), b = mathSkeleton(reading)
            if a == b { return true }
            // Equality chains read in the opposite order (a=b=c vs c=b=a) are the same statement.
            let pa = a.split(separator: "=").map(String.init), pb = b.split(separator: "=").map(String.init)
            return pa.count > 1 && pa.count == pb.count && pa.sorted() == pb.sorted()
        }
        // Text with numbers: the numbers must match, in order.
        let numbers = { (s: String) in numericSignature(s).filter { $0.first?.isNumber == true } }
        return numbers(block.text) == numbers(reading)
    }
}

public enum PersianDigits {
    public static func toLatin(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.map { u in
            switch u.value {
            case 0x06F0...0x06F9: Unicode.Scalar(u.value - 0x06F0 + 0x30)!
            case 0x0660...0x0669: Unicode.Scalar(u.value - 0x0660 + 0x30)!
            default: u
            }
        }))
    }
}

// MARK: - Flags

public enum FlagBuilder {
    public static let lowConfidenceThreshold = 0.7

    /// Review flags for one segment, from the first reading and (optionally) the independent second reading.
    public static func flags(segmentId: String, blocks: [ExtractedBlock], unreadable: Bool,
                             secondReadings: [String: (reading: String, note: String?)]) -> [NewFlagSpec] {
        var out: [NewFlagSpec] = []
        if unreadable && blocks.isEmpty {
            out.append(NewFlagSpec(segmentId: segmentId, blockId: nil, kind: .unreadable,
                                   explanation: "CORTANA could not read this part of the page.", candidates: []))
        }
        for b in blocks {
            var flagged = false
            if let second = secondReadings[b.id], !MathComparator.agree(first: b, second: second.reading) {
                let first = b.latex ?? b.text
                let note = second.note.map { " Note: \($0)" } ?? ""
                out.append(NewFlagSpec(segmentId: segmentId, blockId: b.id, kind: .mathMismatch,
                                       explanation: "Two independent readings of this math differ.\(note)",
                                       candidates: [first, second.reading]))
                flagged = true
            }
            // Ignore "uncertainties" whose alternatives only differ in spacing/ZWNJ/letter variants (ی/ي): same word.
            let meaningful = b.uncertainties.filter { u in
                guard u.kind != .cutOff else { return false }   // tiling artifact: the neighbouring tile has it
                return u.alternatives.isEmpty || u.alternatives.contains { PersianText.searchKey($0).replacingOccurrences(of: " ", with: "")
                    != PersianText.searchKey(u.fragment).replacingOccurrences(of: " ", with: "") }
            }
            if !meaningful.isEmpty {
                let reasons = meaningful.map { "«\u{2068}\($0.fragment)\u{2069}»: \($0.reason)" }.joined(separator: " · ")
                var candidates = meaningful.flatMap { [$0.fragment] + $0.alternatives }
                candidates = candidates.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
                out.append(NewFlagSpec(segmentId: segmentId, blockId: b.id, kind: .uncertainReading,
                                       explanation: reasons, candidates: Array(candidates.prefix(8))))
                flagged = true
            }
            if !flagged, b.confidence < lowConfidenceThreshold {
                out.append(NewFlagSpec(segmentId: segmentId, blockId: b.id, kind: .lowConfidence,
                                       explanation: "Low confidence (\(Int(b.confidence * 100))%). Please compare with the original.",
                                       candidates: []))
            }
        }
        return out
    }
}

/// Flag description independent of the store layer.
public struct NewFlagSpec: Sendable, Equatable {
    public var segmentId: String, blockId: String?, kind: FlagKind, explanation: String, candidates: [String]
}

// MARK: - Composition output

struct ComposeOutput: Decodable {
    struct Block: Decodable { var type: String?; var lang: String?; var text: String?; var latex: String?; var from: [String] }
    struct Style: Decodable { var art: String; var accent: String; var goal: String? }
    struct Section: Decodable { var title: String?; var blocks: [Block]; var style: Style? }
    struct Enrichment: Decodable { var anchor: String; var kind: String; var text: String; var latex: String? }
    struct Item: Decodable { var label: String; var detail: String?; var latex: String?; var values: [String]? }
    struct Visual: Decodable {
        var anchor: String; var kind: String; var title: String?; var text: String?; var latex: String?
        var columns: [String]?; var items: [Item]?; var chart: ChartSpec?
    }
    struct Check: Decodable { var anchor: String; var question: String; var options: [String]; var answer: Int; var explanation: String }
    var sections: [Section]
    var enrichment: [Enrichment]
    var visuals: [Visual]?
    var checkpoints: [Check]?
}

/// Everything CORTANA proposed for one lesson.
public struct CompositionProposal: Sendable {
    public var sections: [ComposedSection]
    public var enrichment: [ComposedEnrichment]
    public var styles: [SectionStyle?]
    public var visuals: [ProposedVisual]
    public var checkpoints: [ProposedCheckpoint]
}

extension OutputDecoder {
    public static func composition(_ json: Data) throws -> CompositionProposal {
        let raw: ComposeOutput
        do { raw = try JSONDecoder().decode(ComposeOutput.self, from: json) }
        catch { throw OutputError.malformed("composition: \(error.localizedDescription)") }
        let sections = raw.sections.map { s in
            ComposedSection(title: s.title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty.map { String($0.prefix(120)) },
                            blocks: s.blocks.compactMap { b in
                                let text = (b.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                                let latex = b.latex?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                                guard !text.isEmpty || latex != nil else {
                                    // Only placed: keep the units exactly as they are (D72).
                                    return b.from.isEmpty ? nil : ComposedBlock(type: .paragraph, lang: .mixed, text: "", latex: nil, from: b.from, verbatim: true)
                                }
                                return ComposedBlock(type: b.type.flatMap(BlockType.init(rawValue:)) ?? .paragraph, lang: b.lang.flatMap(BlockLanguage.init(rawValue:)) ?? .mixed,
                                                     text: text, latex: latex, from: b.from)
                            })
        }
        let enrichment = raw.enrichment.map {
            ComposedEnrichment(anchorUnit: $0.anchor, kind: EnrichmentKind(rawValue: $0.kind) ?? .explanation,
                               text: String($0.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(600)),
                               latex: $0.latex?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty)
        }
        // Unknown art/accent/kind values are dropped (the reader only draws what it knows).
        let styles: [SectionStyle?] = raw.sections.map { s in
            guard let st = s.style, let art = ArtKey(rawValue: st.art) else { return nil }
            return SectionStyle(art: art, accent: Accent(rawValue: st.accent) ?? .blue, goal: st.goal)
        }
        let visuals: [ProposedVisual] = (raw.visuals ?? []).compactMap { v in
            guard let kind = VisualKind(rawValue: v.kind) else { return nil }
            let items = (v.items ?? []).map { VisualItem(label: $0.label, detail: $0.detail, latex: $0.latex, values: $0.values) }
            return ProposedVisual(anchorUnit: v.anchor, visual: Visual(id: "", anchorBlockId: "", kind: kind, title: v.title, text: v.text,
                                                                       latex: v.latex, columns: v.columns, items: items, chart: v.chart))
        }
        let checkpoints: [ProposedCheckpoint] = (raw.checkpoints ?? []).map {
            ProposedCheckpoint(anchorUnit: $0.anchor, checkpoint: Checkpoint(id: "", anchorBlockId: "", question: $0.question,
                                                                             options: $0.options, answer: $0.answer, explanation: $0.explanation))
        }
        return CompositionProposal(sections: sections, enrichment: enrichment, styles: styles, visuals: visuals, checkpoints: checkpoints)
    }
}
