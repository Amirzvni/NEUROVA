import Foundation

/// Where a piece of lecture content came from: an import's segment (tile) and the transcribed block in it.
public struct SourceRef: Codable, Hashable, Sendable {
    public var importId: String
    public var segmentId: String
    public var blockId: String
    public init(importId: String, segmentId: String, blockId: String) {
        self.importId = importId; self.segmentId = segmentId; self.blockId = blockId
    }
}

/// LAYER 1 — the student's own lecture content. Always traceable to the handwriting.
public struct LectureBlock: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var type: BlockType
    public var lang: BlockLanguage
    /// Markdown-light text; inline math as `$...$`.
    public var text: String
    /// Display math (LaTeX) for formula blocks.
    public var latex: String?
    public var sources: [SourceRef]
    public init(id: String, type: BlockType, lang: BlockLanguage, text: String, latex: String? = nil, sources: [SourceRef]) {
        self.id = id; self.type = type; self.lang = lang; self.text = text; self.latex = latex; self.sources = sources
    }
}

public struct LessonSection: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String?
    public var blocks: [LectureBlock]
    public init(id: String, title: String?, blocks: [LectureBlock]) { self.id = id; self.title = title; self.blocks = blocks }
}

public struct LectureLayer: Codable, Hashable, Sendable {
    public var sections: [LessonSection]
    public init(sections: [LessonSection]) { self.sections = sections }
    public var blocks: [LectureBlock] { sections.flatMap(\.blocks) }
    public var wordCount: Int { blocks.reduce(0) { $0 + ContentRules.words($1.text) } }
}

public enum EnrichmentKind: String, Codable, Sendable, CaseIterable {
    case explanation, example, clarification
    // The teaching layer (D65): CORTANA goes beyond the notes, clearly as herself.
    case overview, deepDive, workedExample, analogy, connection, pitfall, summary
}

/// LAYER 2 — CORTANA's short additions. Always anchored to a lecture block, always visibly separate.
public struct EnrichmentBlock: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var anchorBlockId: String
    public var kind: EnrichmentKind
    public var text: String
    public var latex: String?
    public init(id: String, anchorBlockId: String, kind: EnrichmentKind, text: String, latex: String? = nil) {
        self.id = id; self.anchorBlockId = anchorBlockId; self.kind = kind; self.text = text; self.latex = latex
    }
}

public struct EnrichmentLayer: Codable, Hashable, Sendable {
    public var blocks: [EnrichmentBlock]
    /// CORTANA's design (levels, visuals, checkpoints). Absent in versions made before it existed.
    public var design: DesignLayer?
    public init(blocks: [EnrichmentBlock] = [], design: DesignLayer? = nil) { self.blocks = blocks; self.design = design }
    public var wordCount: Int { blocks.reduce(0) { $0 + ContentRules.words($1.text) } }
}

public enum VersionAuthor: String, Codable, Sendable {
    /// Built directly from approved transcriptions, no AI rewriting.
    case `import`
    /// Organized by CORTANA (sections, merges, enrichment), validated.
    case cortana
    case user
    case restore
}

// MARK: - Rules that keep CORTANA an editor, not an author

public enum ContentRules {
    /// Enrichment may add at most this share of the lecture's words.
    public static let enrichmentRatio = 0.25
    /// Max share of a lecture block's words that may not appear in its sources.
    public static let maxNovelty = 0.25

    public static func words(_ s: String) -> Int {
        tokens(s).count
    }

    /// Normalized word/number/symbol tokens (Persian variants unified, math delimiters removed).
    public static func tokens(_ s: String) -> [String] {
        let cleaned = PersianText.searchKey(s)
            .replacingOccurrences(of: "$", with: " ")
            .replacingOccurrences(of: #"\\[a-zA-Z]+"#, with: " ", options: .regularExpression)
        return cleaned.split { !($0.isLetter || $0.isNumber) }.map(String.init).filter { !$0.isEmpty }
    }

    /// Fraction of `text` tokens not found in `sourceText` (0 = fully from the notes).
    public static func novelty(of text: String, sources sourceText: String) -> Double {
        let t = tokens(text)
        guard !t.isEmpty else { return 0 }
        let pool = Set(tokens(sourceText))
        return Double(t.filter { !pool.contains($0) }.count) / Double(t.count)
    }

    /// Faithful first version: approved blocks in reading order; headings start sections. No rewording.
    public static func faithfulLayer(importId: String, segments: [(segmentId: String, blocks: [ExtractedBlock])],
                                     appendTo existing: LectureLayer? = nil) -> LectureLayer {
        var sections = existing?.sections ?? []
        var current = LessonSection(id: "sec-\(UUID().uuidString.prefix(8))", title: nil, blocks: [])
        func flush() { if !current.blocks.isEmpty || current.title != nil { sections.append(current) } }
        for (segmentId, blocks) in segments {
            for b in blocks {
                let ref = SourceRef(importId: importId, segmentId: segmentId, blockId: b.id)
                let lecture = LectureBlock(id: "lb-\(UUID().uuidString.prefix(10))", type: b.type, lang: b.lang,
                                           text: b.text, latex: b.latex, sources: [ref])
                if b.type == .heading {
                    flush()
                    current = LessonSection(id: "sec-\(UUID().uuidString.prefix(8))", title: b.text, blocks: [])
                    current.blocks.append(lecture)
                } else {
                    current.blocks.append(lecture)
                }
            }
        }
        flush()
        return LectureLayer(sections: sections)
    }
}

/// What the validator changed in a CORTANA-composed version (shown to the user, logged).
public struct CompositionReport: Codable, Hashable, Sendable {
    /// Source blocks CORTANA left out; re-added at the end so nothing is lost.
    public var restoredSources: Int = 0
    /// Lecture blocks with no source (invented) moved to the enrichment layer.
    public var movedToEnrichment: Int = 0
    /// Lecture blocks that strayed too far from the notes; replaced by the original wording.
    public var revertedToOriginal: Int = 0
    /// Enrichment blocks dropped to respect the size limit.
    public var trimmedEnrichment: Int = 0
    /// Enrichment blocks dropped because their anchor doesn't exist.
    public var droppedUnanchored: Int = 0
    public init() {}
    public var isClean: Bool { self == CompositionReport() }
}

/// A block of the current lesson, given to CORTANA to organize (keeps its own sources).
public struct ComposeUnit: Sendable, Hashable {
    public var id: String
    public var type: BlockType
    public var lang: BlockLanguage
    public var text: String
    public var latex: String?
    public var sources: [SourceRef]
    public init(id: String, type: BlockType, lang: BlockLanguage, text: String, latex: String?, sources: [SourceRef]) {
        self.id = id; self.type = type; self.lang = lang; self.text = text; self.latex = latex; self.sources = sources
    }
    /// Units from the lecture layer, in reading order.
    public static func from(_ layer: LectureLayer) -> [ComposeUnit] {
        layer.blocks.enumerated().map { i, b in
            ComposeUnit(id: "u\(i + 1)", type: b.type, lang: b.lang, text: b.text, latex: b.latex, sources: b.sources)
        }
    }
}

/// CORTANA's proposed structure (decoded from the model, not yet trusted).
public struct ComposedBlock: Sendable, Hashable {
    public var type: BlockType, lang: BlockLanguage, text: String, latex: String?, from: [String]
    /// CORTANA only placed these units (no text given): the block keeps their exact text, type and language (D72).
    public var verbatim: Bool
    public init(type: BlockType, lang: BlockLanguage, text: String, latex: String?, from: [String], verbatim: Bool = false) {
        self.type = type; self.lang = lang; self.text = text; self.latex = latex; self.from = from; self.verbatim = verbatim
    }
}
public struct ComposedSection: Sendable, Hashable {
    public var title: String?, blocks: [ComposedBlock]
    public init(title: String?, blocks: [ComposedBlock]) { self.title = title; self.blocks = blocks }
}
public struct ComposedEnrichment: Sendable, Hashable {
    public var anchorUnit: String, kind: EnrichmentKind, text: String, latex: String?
    public init(anchorUnit: String, kind: EnrichmentKind, text: String, latex: String?) {
        self.anchorUnit = anchorUnit; self.kind = kind; self.text = text; self.latex = latex
    }
}

/// Turns a proposed composition into lesson layers while enforcing the content rules.
public enum CompositionValidator {
    public static func build(units: [ComposeUnit], sections proposed: [ComposedSection],
                             enrichment proposedEnrichment: [ComposedEnrichment],
                             styles: [SectionStyle?] = [], visuals: [ProposedVisual] = [],
                             checkpoints: [ProposedCheckpoint] = []) -> (LectureLayer, EnrichmentLayer, CompositionReport) {
        var report = CompositionReport()
        let byId = Dictionary(uniqueKeysWithValues: units.map { ($0.id, $0) })
        let order = Dictionary(uniqueKeysWithValues: units.enumerated().map { ($1.id, $0) })
        var used = Set<String>()
        var sections: [LessonSection] = []
        var unitToBlock: [String: String] = [:]
        var pendingEnrichment: [EnrichmentBlock] = []
        var design = DesignLayer()

        for (si, s) in proposed.enumerated() {
            var blocks: [LectureBlock] = []
            for proposedBlock in s.blocks {
                let from = proposedBlock.from.filter { byId[$0] != nil && !used.contains($0) }
                guard !from.isEmpty else {
                    // Not traceable to the notes → it is an addition, so it goes to the enrichment layer.
                    if let anchor = blocks.last?.id ?? sections.last?.blocks.last?.id {
                        pendingEnrichment.append(EnrichmentBlock(id: "en-\(UUID().uuidString.prefix(8))", anchorBlockId: anchor,
                                                                 kind: .clarification, text: proposedBlock.text, latex: proposedBlock.latex))
                    }
                    report.movedToEnrichment += 1
                    continue
                }
                let originals = from.compactMap { byId[$0] }
                if proposedBlock.verbatim {
                    // Only placed, not rewritten: each unit keeps its exact text, type and language (D72).
                    for o in originals {
                        let block = LectureBlock(id: "lb-\(UUID().uuidString.prefix(10))", type: o.type, lang: o.lang,
                                                 text: o.text, latex: o.latex, sources: o.sources)
                        used.insert(o.id); unitToBlock[o.id] = block.id
                        blocks.append(block)
                    }
                    continue
                }
                var block = LectureBlock(id: "lb-\(UUID().uuidString.prefix(10))", type: proposedBlock.type, lang: proposedBlock.lang,
                                         text: proposedBlock.text, latex: proposedBlock.latex,
                                         sources: originals.flatMap(\.sources))
                let sourceText = originals.map { $0.text + " " + ($0.latex ?? "") }.joined(separator: " ")
                if ContentRules.novelty(of: block.text + " " + (block.latex ?? ""), sources: sourceText) > ContentRules.maxNovelty {
                    block.text = originals.map(\.text).joined(separator: " ")
                    let latexes = originals.compactMap(\.latex)
                    block.latex = latexes.isEmpty ? nil : latexes.joined(separator: " ")
                    report.revertedToOriginal += 1
                }
                from.forEach { used.insert($0); unitToBlock[$0] = block.id }
                blocks.append(block)
            }
            let title = s.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            if !blocks.isEmpty || title?.isEmpty == false {
                let sectionId = "sec-\(si)-\(UUID().uuidString.prefix(6))"
                sections.append(LessonSection(id: sectionId, title: title?.isEmpty == true ? nil : title, blocks: blocks))
                if si < styles.count, var style = styles[si] {
                    style.goal = style.goal.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160)) }.flatMap { $0.isEmpty ? nil : $0 }
                    design.sections[sectionId] = style
                }
            }
        }

        // Nothing from the notes may be lost: put each missing unit back right after its predecessor.
        for unit in units where !used.contains(unit.id) {
            let block = LectureBlock(id: "lb-\(UUID().uuidString.prefix(10))", type: unit.type, lang: unit.lang,
                                     text: unit.text, latex: unit.latex, sources: unit.sources)
            let predecessor = units[..<order[unit.id]!].last { unitToBlock[$0.id] != nil }
            if let pred = predecessor, let target = unitToBlock[pred.id],
               let si = sections.firstIndex(where: { $0.blocks.contains { $0.id == target } }),
               let bi = sections[si].blocks.firstIndex(where: { $0.id == target }) {
                sections[si].blocks.insert(block, at: bi + 1)
            } else if sections.isEmpty {
                sections.append(LessonSection(id: "sec-0", title: nil, blocks: [block]))
            } else {
                sections[0].blocks.insert(block, at: 0)
            }
            unitToBlock[unit.id] = block.id
            used.insert(unit.id)
            report.restoredSources += 1
        }

        let lecture = LectureLayer(sections: sections)
        var enrichment = EnrichmentLayer(blocks: pendingEnrichment)
        for e in proposedEnrichment {
            guard let anchor = unitToBlock[e.anchorUnit], !e.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                report.droppedUnanchored += 1; continue
            }
            enrichment.blocks.append(EnrichmentBlock(id: "en-\(UUID().uuidString.prefix(8))", anchorBlockId: anchor,
                                                     kind: e.kind, text: e.text, latex: e.latex))
        }
        let cap = max(40, Int(Double(lecture.wordCount) * ContentRules.enrichmentRatio))
        while enrichment.wordCount > cap, !enrichment.blocks.isEmpty {
            enrichment.blocks.removeLast()
            report.trimmedEnrichment += 1
        }
        // Visuals and checkpoints: anchored to a real block, well-formed, bounded. Ids are ours, never the model's.
        for (i, p) in visuals.enumerated() where design.visuals.count < DesignValidator.maxVisuals {
            guard let anchor = unitToBlock[p.anchorUnit], var v = DesignValidator.clean(p.visual) else { report.droppedUnanchored += 1; continue }
            v.id = "vi-\(i)-\(UUID().uuidString.prefix(6))"; v.anchorBlockId = anchor
            design.visuals.append(v)
        }
        for (i, p) in checkpoints.enumerated() where design.checkpoints.count < DesignValidator.maxCheckpoints {
            guard let anchor = unitToBlock[p.anchorUnit], var c = DesignValidator.clean(p.checkpoint) else { report.droppedUnanchored += 1; continue }
            c.id = "cp-\(i)-\(UUID().uuidString.prefix(6))"; c.anchorBlockId = anchor
            design.checkpoints.append(c)
        }
        design.markFresh(lecture)            // so the student's later edits can be detected and refreshed (D66)
        if !design.isEmpty { enrichment.design = design }
        return (lecture, enrichment, report)
    }
}
