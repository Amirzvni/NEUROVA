import Foundation

// LAYER 2b — CORTANA's design of a lesson: levels, visuals, callouts and checkpoints.
// It lives inside the enrichment layer (AI-authored, visibly separate) and never changes the student's words.
// Everything here is plain data: the reader draws it with NEUROVA's own original art and code.

/// Original clay-style illustrations bundled with NEUROVA (drawn in code; no external assets).
public enum ArtKey: String, Codable, Sendable, CaseIterable {
    case coins, chartUp, chartDown, balance, factory, cart, bank, globe, bulb, book, target, clock
    case gear, calculator, sigma, graph, triangle, atom, flask, people, house, briefcase, handshake, scroll
    case lightning, puzzle, compass, magnet, leaf, rocket
}

/// Accent colours from the NEUROVA palette.
public enum Accent: String, Codable, Sendable, CaseIterable {
    case blue, teal, coral, sun, violet, mint
}

/// How one section ("level") looks.
public struct SectionStyle: Codable, Hashable, Sendable {
    public var art: ArtKey
    public var accent: Accent
    /// One short line: what this level is about (CORTANA's words, shown as hers).
    public var goal: String?
    public init(art: ArtKey, accent: Accent, goal: String?) { self.art = art; self.accent = accent; self.goal = goal }
}

public enum VisualKind: String, Codable, Sendable, CaseIterable {
    /// Steps or cause → effect chains.
    case flow
    /// A loop that returns to its start (e.g. the circular flow of income).
    case cycle
    /// Two or three things side by side.
    case compare
    /// Ordered events or stages.
    case timeline
    /// A concept and its parts or kinds.
    case hierarchy
    /// A formula with each symbol explained.
    case formulaParts
    /// A simple line/bar chart from points (shapes of curves, small data).
    case chart
    /// Callouts.
    case keyIdea, examTip, mistake
}

public struct VisualItem: Codable, Hashable, Sendable {
    public var label: String
    public var detail: String?
    /// For `formulaParts`: the symbol (LaTeX).
    public var latex: String?
    /// For `compare`: one value per column.
    public var values: [String]?
    public init(label: String, detail: String? = nil, latex: String? = nil, values: [String]? = nil) {
        self.label = label; self.detail = detail; self.latex = latex; self.values = values
    }
}

public struct ChartSeries: Codable, Hashable, Sendable {
    public var name: String
    public var points: [[Double]]
    public init(name: String, points: [[Double]]) { self.name = name; self.points = points }
}

public struct ChartSpec: Codable, Hashable, Sendable {
    public enum Style: String, Codable, Sendable { case line, bar }
    public var style: Style
    public var xLabel: String?
    public var yLabel: String?
    public var series: [ChartSeries]
    public init(style: Style, xLabel: String?, yLabel: String?, series: [ChartSeries]) {
        self.style = style; self.xLabel = xLabel; self.yLabel = yLabel; self.series = series
    }
}

public struct Visual: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    /// Shown right after this lecture block.
    public var anchorBlockId: String
    public var kind: VisualKind
    public var title: String?
    /// Callout text (keyIdea / examTip / mistake).
    public var text: String?
    /// Whole formula for `formulaParts` (LaTeX).
    public var latex: String?
    /// Column headers for `compare`.
    public var columns: [String]?
    public var items: [VisualItem]
    public var chart: ChartSpec?
    public init(id: String, anchorBlockId: String, kind: VisualKind, title: String? = nil, text: String? = nil,
                latex: String? = nil, columns: [String]? = nil, items: [VisualItem] = [], chart: ChartSpec? = nil) {
        self.id = id; self.anchorBlockId = anchorBlockId; self.kind = kind; self.title = title; self.text = text
        self.latex = latex; self.columns = columns; self.items = items; self.chart = chart
    }
}

/// A one-question check inside the lesson.
public struct Checkpoint: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var anchorBlockId: String
    public var question: String
    public var options: [String]
    public var answer: Int
    public var explanation: String
    public init(id: String, anchorBlockId: String, question: String, options: [String], answer: Int, explanation: String) {
        self.id = id; self.anchorBlockId = anchorBlockId; self.question = question; self.options = options
        self.answer = answer; self.explanation = explanation
    }
}

public struct DesignLayer: Codable, Hashable, Sendable {
    /// Section id → style.
    public var sections: [String: SectionStyle]
    public var visuals: [Visual]
    public var checkpoints: [Checkpoint]
    /// The lesson's learning path (teaching pass).
    public var roadmap: [RoadmapStep]?
    /// Block id → fingerprint of the content CORTANA based her work on (to refresh it after the student edits).
    public var basis: [String: String]?
    /// 2 = has the teaching pass (D65). Older designs get it in the background.
    public var generation: Int?
    public init(sections: [String: SectionStyle] = [:], visuals: [Visual] = [], checkpoints: [Checkpoint] = []) {
        self.sections = sections; self.visuals = visuals; self.checkpoints = checkpoints
    }
    public var isEmpty: Bool { sections.isEmpty && visuals.isEmpty && checkpoints.isEmpty }
}

// MARK: - What CORTANA proposes (anchored to compose units), and its validation

public struct ProposedVisual: Sendable, Hashable {
    public var anchorUnit: String
    public var visual: Visual
    public init(anchorUnit: String, visual: Visual) { self.anchorUnit = anchorUnit; self.visual = visual }
}

public struct ProposedCheckpoint: Sendable, Hashable {
    public var anchorUnit: String
    public var checkpoint: Checkpoint
    public init(anchorUnit: String, checkpoint: Checkpoint) { self.anchorUnit = anchorUnit; self.checkpoint = checkpoint }
}

/// Keeps CORTANA's design proposals well-formed and bounded; drops anything that can't be drawn or answered.
public enum DesignValidator {
    public static let maxVisuals = 14
    public static let maxCheckpoints = 8

    public static func clean(_ v: Visual) -> Visual? {
        var v = v
        func trim(_ s: String?, _ n: Int) -> String? {
            s.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(n)) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        v.title = trim(v.title, 80)
        v.text = trim(v.text, 400)
        v.latex = trim(v.latex, 600)
        v.columns = v.columns.map { $0.compactMap { trim($0, 40) } }
        v.items = v.items.prefix(8).compactMap { item in
            guard let label = trim(item.label, 80) else { return nil }
            return VisualItem(label: label, detail: trim(item.detail, 160), latex: trim(item.latex, 200),
                              values: item.values.map { $0.prefix(3).map { String($0.prefix(80)) } })
        }
        switch v.kind {
        case .keyIdea, .examTip, .mistake:
            guard v.text != nil else { return nil }
        case .flow, .timeline:
            guard v.items.count >= 2 else { return nil }
        case .cycle:
            guard (3...6).contains(v.items.count) else { return nil }
        case .hierarchy:
            guard v.items.count >= 3 else { return nil }          // root + at least two children
        case .compare:
            guard let cols = v.columns, (2...3).contains(cols.count), !v.items.isEmpty else { return nil }
            v.items = v.items.map { var i = $0; i.values = Array((i.values ?? []).prefix(cols.count)); return i }
        case .formulaParts:
            guard v.latex != nil, v.items.count >= 2 else { return nil }
        case .chart:
            guard var chart = v.chart else { return nil }
            chart.xLabel = trim(chart.xLabel, 40); chart.yLabel = trim(chart.yLabel, 40)
            chart.series = chart.series.prefix(4).compactMap { s in
                let pts = s.points.prefix(24).filter { $0.count == 2 && $0.allSatisfy(\.isFinite) }
                guard pts.count >= 2 else { return nil }
                return ChartSeries(name: String(s.name.prefix(40)), points: Array(pts))
            }
            guard !chart.series.isEmpty else { return nil }
            v.chart = chart
        }
        return v
    }

    public static func clean(_ c: Checkpoint) -> Checkpoint? {
        let q = c.question.trimmingCharacters(in: .whitespacesAndNewlines)
        let options = c.options.prefix(4).map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160)) }
        guard !q.isEmpty, options.count >= 2, !options.contains(where: \.isEmpty), Set(options).count == options.count,
              options.indices.contains(c.answer) else { return nil }
        var c = c
        c.question = String(q.prefix(300)); c.options = Array(options)
        c.explanation = String(c.explanation.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        return c
    }
}

// MARK: - Roadmap and freshness (D65, D66)

/// One stop on the lesson's learning path.
public struct RoadmapStep: Codable, Hashable, Sendable {
    public var title: String
    public var detail: String?
    /// The section this stop leads to (nil for a final "what's next" stop).
    public var sectionId: String?
    public init(title: String, detail: String? = nil, sectionId: String? = nil) {
        self.title = title; self.detail = detail; self.sectionId = sectionId
    }
}

extension DesignLayer {
    /// Fingerprint of a block's content, to know when CORTANA's work about it is out of date.
    public static func fingerprint(_ b: LectureBlock) -> String {
        var hasher = StableHasher()
        hasher.add(b.text); hasher.add(b.latex ?? "")
        return hasher.hex
    }

    /// Blocks that changed (or appeared) since CORTANA last worked on them. Designs without a basis report none.
    public func staleBlockIds(in lecture: LectureLayer) -> [String] {
        guard let basis, !basis.isEmpty else { return [] }
        return lecture.blocks.filter { basis[$0.id] != Self.fingerprint($0) }.map(\.id)
    }

    public mutating func markFresh(_ lecture: LectureLayer, blocks: Set<String>? = nil) {
        var b = basis ?? [:]
        for block in lecture.blocks where blocks?.contains(block.id) ?? true { b[block.id] = Self.fingerprint(block) }
        basis = b
    }
}

/// FNV-1a 64-bit: stable across launches (Swift's Hasher is seeded per process).
struct StableHasher {
    private var h: UInt64 = 0xcbf29ce484222325
    mutating func add(_ s: String) {
        for byte in s.utf8 { h ^= UInt64(byte); h = h &* 0x100000001b3 }
        h ^= 0xff; h = h &* 0x100000001b3            // separator, so ("ab","") ≠ ("a","b")
    }
    var hex: String { String(h, radix: 16) }
}
