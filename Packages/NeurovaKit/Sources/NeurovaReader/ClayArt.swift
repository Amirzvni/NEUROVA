import Foundation
import NeurovaDomain

/// NEUROVA's original "clay" illustrations, drawn in code as SVG (no external or copied assets).
/// Every shape is drawn twice: a darker "lip" shifted down, then the body with a lit radial gradient, which gives
/// the soft 3D look used across the app. Gradients live once per page in `ClayArt.defs`.
public enum ClayArt {
    enum Tone: String, CaseIterable {
        case blue, teal, coral, sun, violet, mint, ink, paper, steel
        var base: String {
            switch self {
            case .blue: "#2F7BFF"; case .teal: "#19C3B1"; case .coral: "#FF6B6B"; case .sun: "#FFC23D"
            case .violet: "#8B5CF6"; case .mint: "#4ADE80"; case .ink: "#24304D"; case .paper: "#F4F7FF"; case .steel: "#9AA8C7"
            }
        }
        var light: String {
            switch self {
            case .blue: "#9CC4FF"; case .teal: "#8EF0E4"; case .coral: "#FFB4B4"; case .sun: "#FFE7A3"
            case .violet: "#C9B5FF"; case .mint: "#B7F7CC"; case .ink: "#5A6A90"; case .paper: "#FFFFFF"; case .steel: "#DCE3F2"
            }
        }
        var lip: String {
            switch self {
            case .blue: "#1D56C9"; case .teal: "#0E8F82"; case .coral: "#D94848"; case .sun: "#D99A0F"
            case .violet: "#6A3FD1"; case .mint: "#1FA351"; case .ink: "#111A30"; case .paper: "#C9D3EA"; case .steel: "#6B7A9C"
            }
        }
    }

    /// Shared gradients and the soft ground shadow. Insert once per page (hidden).
    public static var defs: String {
        var g = "<svg width=\"0\" height=\"0\" style=\"position:absolute\" aria-hidden=\"true\"><defs>"
        for t in Tone.allCases {
            g += "<radialGradient id=\"clay-\(t.rawValue)\" cx=\"32%\" cy=\"26%\" r=\"80%\"><stop offset=\"0\" stop-color=\"\(t.light)\"/>"
            g += "<stop offset=\".55\" stop-color=\"\(t.base)\"/><stop offset=\"1\" stop-color=\"\(t.lip)\"/></radialGradient>"
        }
        g += "<radialGradient id=\"clay-shadow\"><stop offset=\"0\" stop-color=\"#14213D\" stop-opacity=\".28\"/><stop offset=\"1\" stop-color=\"#14213D\" stop-opacity=\"0\"/></radialGradient>"
        g += "</defs></svg>"
        return g
    }

    /// An SVG illustration for the given key.
    public static func svg(_ art: ArtKey, size: Int = 96) -> String { wrap(parts(art), size: size) }
    public static func trophy(size: Int = 96) -> String { wrap(trophyParts, size: size) }
    public static func star(size: Int = 40) -> String { wrap(clay(starPath(cx: 60, cy: 58, r: 40, inner: 18), .sun), size: size, ground: false) }

    static func wrap(_ inner: String, size: Int, ground: Bool = true) -> String {
        "<svg class=\"clay\" viewBox=\"0 0 120 120\" width=\"\(size)\" height=\"\(size)\" aria-hidden=\"true\">"
            + (ground ? "<ellipse cx=\"60\" cy=\"108\" rx=\"40\" ry=\"7\" fill=\"url(#clay-shadow)\"/>" : "")
            + inner + "</svg>"
    }

    // MARK: Primitives

    /// A clay shape: lip (shifted down) + lit body. `shape` is an SVG element with `FILL` as the fill placeholder.
    static func clay(_ shape: String, _ tone: Tone, depth: Double = 4.5) -> String {
        "<g transform=\"translate(0 \(depth))\">" + shape.replacingOccurrences(of: "FILL", with: tone.lip) + "</g>"
            + shape.replacingOccurrences(of: "FILL", with: "url(#clay-\(tone.rawValue))")
    }
    static func flat(_ shape: String, _ color: String) -> String { shape.replacingOccurrences(of: "FILL", with: color) }
    static func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double, r: Double = 6) -> String {
        "<rect x=\"\(x)\" y=\"\(y)\" width=\"\(w)\" height=\"\(h)\" rx=\"\(r)\" fill=\"FILL\"/>"
    }
    static func circle(_ cx: Double, _ cy: Double, _ r: Double) -> String { "<circle cx=\"\(cx)\" cy=\"\(cy)\" r=\"\(r)\" fill=\"FILL\"/>" }
    static func ellipse(_ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double, rotate: Double = 0) -> String {
        "<ellipse cx=\"\(cx)\" cy=\"\(cy)\" rx=\"\(rx)\" ry=\"\(ry)\" transform=\"rotate(\(rotate) \(cx) \(cy))\" fill=\"FILL\"/>"
    }
    static func path(_ d: String) -> String { "<path d=\"\(d)\" fill=\"FILL\"/>" }
    static func stroke(_ d: String, _ color: String, width: Double = 6) -> String {
        "<path d=\"\(d)\" fill=\"none\" stroke=\"\(color)\" stroke-width=\"\(width)\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/>"
    }
    static func shine(_ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double) -> String {
        "<ellipse cx=\"\(cx)\" cy=\"\(cy)\" rx=\"\(rx)\" ry=\"\(ry)\" fill=\"#fff\" opacity=\".45\" transform=\"rotate(-25 \(cx) \(cy))\"/>"
    }
    static func starPath(cx: Double, cy: Double, r: Double, inner: Double, points: Int = 5) -> String {
        var d = ""
        for i in 0..<(points * 2) {
            let a = Double.pi / Double(points) * Double(i) - .pi / 2
            let rr = i.isMultiple(of: 2) ? r : inner
            d += (i == 0 ? "M" : "L") + String(format: "%.1f %.1f ", cx + rr * cos(a), cy + rr * sin(a))
        }
        return path(d + "Z")
    }
    static func gearPath(cx: Double, cy: Double, r: Double, teeth: Int) -> String {
        var d = ""
        let steps = teeth * 4
        for i in 0..<steps {
            let a = 2 * Double.pi * Double(i) / Double(steps)
            let rr = (i % 4 < 2) ? r : r * 0.78
            d += (i == 0 ? "M" : "L") + String(format: "%.1f %.1f ", cx + rr * cos(a), cy + rr * sin(a))
        }
        return path(d + "Z")
    }

    // MARK: Catalog

    static func parts(_ art: ArtKey) -> String {
        let ink = Tone.ink.base, white = "#FFFFFF"
        switch art {
        case .coins:
            return clay(ellipse(60, 84, 30, 10), .sun) + clay(rect(30, 66, 60, 18, r: 9), .sun)
                + clay(ellipse(60, 64, 30, 10), .sun) + clay(rect(30, 46, 60, 18, r: 9), .sun)
                + clay(ellipse(60, 44, 30, 10), .sun) + flat(ellipse(60, 44, 18, 5), "#FFE7A3")
                + clay(circle(86, 34, 16), .mint) + stroke("M86 26v16M81 30h8a3 3 0 0 1 0 6h-6a3 3 0 0 0 0 6h8", white, width: 2.6)
        case .chartUp:
            return clay(rect(16, 88, 88, 10, r: 5), .steel) + clay(rect(24, 62, 16, 26), .teal) + clay(rect(48, 48, 16, 40), .blue)
                + clay(rect(72, 30, 16, 58), .violet) + stroke("M22 52L48 36L62 44L94 16", Tone.coral.lip, width: 7)
                + stroke("M22 50L48 34L62 42L94 14", Tone.coral.base, width: 6) + stroke("M80 14H95V29", Tone.coral.base, width: 6)
        case .chartDown:
            return clay(rect(16, 88, 88, 10, r: 5), .steel) + clay(rect(24, 30, 16, 58), .violet) + clay(rect(48, 48, 16, 40), .blue)
                + clay(rect(72, 64, 16, 24), .teal) + stroke("M22 22L48 40L62 32L94 58", Tone.coral.lip, width: 7)
                + stroke("M22 20L48 38L62 30L94 56", Tone.coral.base, width: 6) + stroke("M80 57H95V42", Tone.coral.base, width: 6)
        case .balance:
            return clay(rect(56, 26, 8, 64, r: 4), .steel) + clay(rect(36, 86, 48, 10, r: 5), .ink)
                + clay(rect(18, 26, 84, 7, r: 3.5), .steel) + stroke("M26 32L16 62M26 32L36 62M94 32L84 56M94 32L104 56", Tone.steel.lip, width: 2)
                + clay(path("M10 62h32a16 9 0 0 1-32 0z"), .sun) + clay(path("M78 56h32a16 9 0 0 1-32 0z"), .violet)
                + clay(circle(60, 24, 7), .coral)
        case .factory:
            return clay(path("M14 96V50l20 12V50l20 12V50l20 12V34h18v62z"), .blue) + clay(rect(76, 22, 14, 30, r: 3), .steel)
                + clay(circle(86, 14, 7), .paper) + clay(circle(98, 8, 5), .paper)
                + flat(rect(24, 72, 12, 12, r: 2), Tone.sun.light) + flat(rect(44, 72, 12, 12, r: 2), Tone.sun.light)
                + flat(rect(64, 72, 12, 12, r: 2), Tone.sun.light) + clay(rect(80, 74, 10, 22, r: 2), .ink)
        case .cart:
            return stroke("M10 22h14l12 50h52", Tone.steel.lip, width: 7) + clay(path("M30 32h72l-10 34H38z"), .coral)
                + flat(rect(46, 40, 6, 18, r: 3), Tone.coral.light) + flat(rect(62, 40, 6, 18, r: 3), Tone.coral.light)
                + flat(rect(78, 40, 6, 18, r: 3), Tone.coral.light) + clay(circle(44, 86, 9), .ink) + clay(circle(82, 86, 9), .ink)
        case .bank:
            return clay(path("M12 44L60 14l48 30z"), .violet) + clay(rect(16, 44, 88, 8, r: 3), .violet)
                + clay(rect(24, 54, 10, 32, r: 3), .paper) + clay(rect(44, 54, 10, 32, r: 3), .paper)
                + clay(rect(66, 54, 10, 32, r: 3), .paper) + clay(rect(86, 54, 10, 32, r: 3), .paper)
                + clay(rect(12, 86, 96, 12, r: 4), .violet) + clay(circle(60, 33, 6), .sun)
        case .globe:
            return clay(ellipse(60, 56, 46, 14, rotate: -18), .sun, depth: 0)
                + clay(circle(60, 56, 34), .teal)
                + flat(path("M40 38c8-6 16-4 18 4s-6 10-2 16-10 10-16 4-8-18 0-24z"), Tone.mint.base)
                + flat(path("M70 64c6-4 14-2 14 6s-8 12-14 8-4-10 0-14z"), Tone.mint.base) + shine(48, 38, 10, 5)
                + stroke("M22 74c20 10 56 4 78-14", Tone.sun.base, width: 5)
        case .bulb:
            return stroke("M60 6v8M24 22l6 6M96 22l-6 6M10 56h8M102 56h8", Tone.sun.lip, width: 5)
                + clay(path("M60 18a30 30 0 0 1 18 54v8H42v-8a30 30 0 0 1 18-54z"), .sun)
                + clay(rect(42, 80, 36, 8, r: 4), .steel) + clay(rect(45, 90, 30, 8, r: 4), .steel)
                + stroke("M52 60l8-10 8 10", Tone.sun.lip, width: 3.5) + shine(50, 36, 9, 5)
        case .book:
            return clay(path("M8 34c18-8 36-8 52 4v58c-16-12-34-12-52-4z"), .blue)
                + clay(path("M112 34c-18-8-36-8-52 4v58c16-12 34-12 52-4z"), .teal)
                + flat(path("M14 38c14-6 30-6 42 2v48c-12-8-28-8-42-3z"), Tone.paper.base)
                + flat(path("M106 38c-14-6-30-6-42 2v48c12-8 28-8 42-3z"), Tone.paper.light)
                + stroke("M22 50c8-2 18-2 26 2M22 62c8-2 18-2 26 2M72 52c8-4 18-4 26-2M72 64c8-4 18-4 26-2", Tone.steel.base, width: 3)
        case .target:
            return clay(circle(56, 62, 40), .coral) + clay(circle(56, 62, 28), .paper, depth: 2) + clay(circle(56, 62, 16), .coral, depth: 2)
                + clay(circle(56, 62, 6), .paper, depth: 1) + stroke("M58 60L100 18", Tone.ink.base, width: 5)
                + clay(path("M96 10l14 2-2 14-8-6z"), .sun)
        case .clock:
            return clay(circle(60, 58, 42), .violet) + clay(circle(60, 58, 32), .paper, depth: 2)
                + stroke("M60 58V36M60 58l14 10", ink, width: 5) + clay(circle(60, 58, 5), .coral, depth: 1)
                + clay(rect(52, 6, 16, 10, r: 4), .violet)
        case .gear:
            return clay(gearPath(cx: 52, cy: 58, r: 36, teeth: 10), .steel) + clay(circle(52, 58, 13), .paper, depth: 2)
                + clay(gearPath(cx: 94, cy: 30, r: 18, teeth: 8), .sun) + clay(circle(94, 30, 6), .paper, depth: 1)
        case .calculator:
            var s = clay(rect(26, 10, 68, 92, r: 12), .ink) + clay(rect(34, 18, 52, 20, r: 5), .mint, depth: 2)
                + stroke("M70 24v10M64 28h12", Tone.mint.lip, width: 0.1)
            for row in 0..<3 { for col in 0..<3 {
                let tone: Tone = col == 2 ? .coral : .paper
                s += clay(rect(34 + Double(col) * 18, 46 + Double(row) * 18, 14, 13, r: 4), tone, depth: 2)
            } }
            return s
        case .sigma:
            return clay(rect(16, 14, 88, 88, r: 22), .violet) + stroke("M84 34H40l22 24-22 24h44", Tone.violet.lip, width: 11)
                + stroke("M84 32H40l22 24-22 24h44", white, width: 9) + shine(36, 26, 12, 5)
        case .graph:
            return clay(rect(10, 10, 100, 96, r: 14), .paper) + stroke("M24 92V22M24 92h76", ink, width: 4)
                + stroke("M28 84C48 82 52 30 96 24", Tone.blue.base, width: 6) + stroke("M28 30C50 34 60 80 96 86", Tone.coral.base, width: 6)
                + clay(circle(62, 55, 6), .sun, depth: 1.5)
        case .triangle:
            return clay(path("M18 96L60 16l42 80z"), .teal) + flat(path("M32 88L60 34l28 54z"), Tone.teal.light)
                + stroke("M18 96h84", Tone.teal.lip, width: 3) + clay(circle(60, 16, 6), .coral, depth: 1.5)
                + clay(circle(18, 96, 6), .sun, depth: 1.5) + clay(circle(102, 96, 6), .violet, depth: 1.5)
        case .atom:
            return stroke("M60 60m-46 0a46 16 0 1 0 92 0a46 16 0 1 0-92 0", Tone.blue.base, width: 5)
                + "<g transform=\"rotate(60 60 60)\">" + stroke("M60 60m-46 0a46 16 0 1 0 92 0a46 16 0 1 0-92 0", Tone.teal.base, width: 5) + "</g>"
                + "<g transform=\"rotate(-60 60 60)\">" + stroke("M60 60m-46 0a46 16 0 1 0 92 0a46 16 0 1 0-92 0", Tone.violet.base, width: 5) + "</g>"
                + clay(circle(60, 60, 14), .coral) + clay(circle(104, 58, 6), .sun, depth: 1.5) + clay(circle(36, 22, 6), .sun, depth: 1.5)
        case .flask:
            return clay(path("M48 10h24v8h-4v22l28 46a10 10 0 0 1-9 14H31a10 10 0 0 1-9-14l28-46V18h-4z"), .paper)
                + clay(path("M36 66h48l12 20a10 10 0 0 1-9 14H31a10 10 0 0 1-9-14z"), .mint, depth: 2)
                + clay(circle(50, 82, 5), .paper, depth: 1) + clay(circle(66, 74, 4), .paper, depth: 1) + clay(circle(86, 30, 7), .mint)
        case .people:
            return clay(circle(42, 36, 15), .sun) + clay(path("M16 98a26 30 0 0 1 52 0z"), .blue)
                + clay(circle(80, 42, 13), .coral) + clay(path("M58 98a22 26 0 0 1 44 0z"), .teal)
        case .house:
            return clay(path("M12 58L60 18l48 40z"), .coral) + clay(rect(22, 56, 76, 42, r: 4), .paper)
                + clay(rect(52, 70, 16, 28, r: 3), .blue) + clay(rect(30, 66, 14, 12, r: 2), .teal, depth: 2)
                + clay(rect(76, 66, 14, 12, r: 2), .teal, depth: 2) + clay(rect(80, 24, 10, 20, r: 2), .ink)
        case .briefcase:
            return stroke("M46 32v-10h28v10", Tone.ink.base, width: 7) + clay(rect(14, 32, 92, 62, r: 12), .coral)
                + flat(rect(14, 56, 92, 6, r: 0), Tone.coral.lip) + clay(rect(52, 50, 16, 16, r: 4), .sun)
        case .handshake:
            return clay(path("M8 52l26-12 30 14-14 18c-6 6-14 4-18-2z"), .sun)
                + clay(path("M112 52L86 40 52 56l18 20c6 6 14 6 20 0z"), .coral)
                + clay(rect(46, 56, 30, 14, r: 7), .sun, depth: 2) + shine(28, 50, 8, 4)
        case .scroll:
            return clay(rect(24, 20, 72, 80, r: 6), .paper) + clay(rect(16, 12, 88, 14, r: 7), .sun)
                + clay(rect(16, 94, 88, 14, r: 7), .sun)
                + stroke("M36 40h48M36 52h48M36 64h40M36 76h30", Tone.steel.base, width: 4)
        case .lightning:
            return clay(path("M70 6L26 66h28l-10 48 52-68H66z"), .sun) + shine(56, 30, 8, 4)
        case .puzzle:
            return clay(path("M20 30h22a10 10 0 1 1 20 0h22v22a10 10 0 1 0 0 20v26H62a10 10 0 1 0-20 0H20V72a10 10 0 1 1 0-20z"), .violet)
                + shine(34, 42, 10, 5)
        case .compass:
            return clay(circle(60, 60, 44), .ink) + clay(circle(60, 60, 34), .paper, depth: 2)
                + clay(path("M60 26l10 34H50z"), .coral, depth: 2) + clay(path("M60 94L50 60h20z"), .steel, depth: 2)
                + clay(circle(60, 60, 5), .sun, depth: 1)
        case .magnet:
            return clay(path("M22 20h24v44a14 14 0 0 0 28 0V20h24v44a38 38 0 0 1-76 0z"), .coral)
                + clay(rect(22, 20, 24, 16, r: 3), .paper, depth: 2) + clay(rect(74, 20, 24, 16, r: 3), .paper, depth: 2)
                + stroke("M14 10l6 6M106 10l-6 6M60 6v8", Tone.sun.base, width: 4)
        case .leaf:
            return clay(path("M20 100C14 52 50 14 104 14c0 54-36 92-84 86z"), .mint)
                + stroke("M24 96C46 72 66 50 92 26", Tone.mint.lip, width: 4) + shine(66, 38, 12, 5)
        case .rocket:
            return clay(path("M40 82c-10 4-18 14-18 26 12 0 22-8 26-18z"), .sun)
                + clay(path("M58 92L28 62C40 34 64 14 104 16c2 40-18 64-46 76z"), .paper)
                + clay(circle(74, 46, 11), .blue, depth: 2) + clay(path("M36 54L18 52l14-18 18 4z"), .coral)
                + clay(path("M66 84l2 18 18-14-4-18z"), .coral)
        }
    }

    static var trophyParts: String {
        clay(path("M34 14h52v26a26 26 0 0 1-52 0z"), .sun) + stroke("M34 22H18c0 18 8 24 18 26M86 22h16c0 18-8 24-18 26", Tone.sun.lip, width: 6)
            + clay(rect(54, 64, 12, 16, r: 3), .sun) + clay(rect(36, 80, 48, 16, r: 6), .violet)
            + clay(starPath(cx: 60, cy: 36, r: 12, inner: 5), .paper, depth: 1.5) + shine(46, 24, 8, 4)
    }
}
