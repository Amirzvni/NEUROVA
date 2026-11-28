import CoreGraphics
import Foundation

/// Finds where the ink is on a (possibly huge, mostly empty) canvas and cuts it into readable tiles.
///
/// Freeform exports the whole board as a single PDF page (e.g. 5234×9722 pt). Sending that as one image
/// would shrink handwriting below legibility, so we:
/// 1. render a small overview, 2. mark grid cells containing ink, 3. group cells into content clusters,
/// 4. split large clusters along the emptiest rows/columns so cuts fall between lines, not through them.
public struct ContentDetector: Sendable {
    /// Overview pixels per grid cell.
    public var cellPixels = 6
    /// A pixel counts as ink if any channel is darker than this (catches pastel colored ink too).
    public var inkThreshold: UInt8 = 225
    /// Minimum ink pixels for a cell to count (filters specks/scan noise).
    public var minInkPerCell = 2
    /// Clusters smaller than this many cells are ignored as noise.
    public var minClusterCells = 2
    /// Padding (in cells) added around each cluster.
    public var paddingCells = 1

    public init() {}

    /// - Parameters:
    ///   - overview: a rendering of the whole page.
    ///   - maxTile: largest tile size allowed, in the same units as the returned rects (page points).
    ///   - pageSize: page size in points (display orientation).
    /// - Returns: tiles in page points (top-left origin), in reading order (top→bottom, right→left).
    public func tiles(overview: CGImage, pageSize: CGSize, maxTile: CGFloat) -> [CGRect] {
        let (px, w, h) = Raster.pixels(of: overview)
        let ink = inkMask(px, w, h)
        let cols = (w + cellPixels - 1) / cellPixels, rows = (h + cellPixels - 1) / cellPixels
        var occupied = [Bool](repeating: false, count: cols * rows)
        var cellInk = [Int](repeating: 0, count: cols * rows)
        for y in 0..<h { for x in 0..<w where ink[y * w + x] { cellInk[(y / cellPixels) * cols + x / cellPixels] += 1 } }
        for i in 0..<occupied.count { occupied[i] = cellInk[i] >= minInkPerCell }

        // Dilate by one cell so strokes split across cells stay connected.
        var dilated = occupied
        for r in 0..<rows { for c in 0..<cols where occupied[r * cols + c] {
            for dr in -1...1 { for dc in -1...1 {
                let rr = r + dr, cc = c + dc
                if rr >= 0, rr < rows, cc >= 0, cc < cols { dilated[rr * cols + cc] = true }
            } }
        } }

        // Connected components → cell bounding boxes.
        var seen = [Bool](repeating: false, count: cols * rows)
        var boxes: [(minC: Int, minR: Int, maxC: Int, maxR: Int)] = []
        for start in 0..<(cols * rows) where dilated[start] && !seen[start] {
            var stack = [start]; seen[start] = true
            var b = (minC: Int.max, minR: Int.max, maxC: Int.min, maxR: Int.min), count = 0
            while let i = stack.popLast() {
                let r = i / cols, c = i % cols
                count += 1
                b = (min(b.minC, c), min(b.minR, r), max(b.maxC, c), max(b.maxR, r))
                for dr in -1...1 { for dc in -1...1 {
                    let rr = r + dr, cc = c + dc
                    guard rr >= 0, rr < rows, cc >= 0, cc < cols else { continue }
                    let j = rr * cols + cc
                    if dilated[j], !seen[j] { seen[j] = true; stack.append(j) }
                } }
            }
            if count >= minClusterCells + 8 { boxes.append(b) }   // +8: dilation adds a ring around single cells
        }

        // Cell boxes → page rects (padded, clamped), merged where they overlap.
        let sx = pageSize.width / CGFloat(w), sy = pageSize.height / CGFloat(h)
        let cellW = CGFloat(cellPixels) * sx, cellH = CGFloat(cellPixels) * sy
        let pageRect = CGRect(origin: .zero, size: pageSize)
        var rects = boxes.map { b in
            CGRect(x: CGFloat(b.minC - paddingCells) * cellW, y: CGFloat(b.minR - paddingCells) * cellH,
                   width: CGFloat(b.maxC - b.minC + 1 + 2 * paddingCells) * cellW,
                   height: CGFloat(b.maxR - b.minR + 1 + 2 * paddingCells) * cellH).intersection(pageRect)
        }
        rects = Self.mergeOverlapping(rects)

        // Split big clusters along low-ink lines.
        var tiles: [CGRect] = []
        for r in rects {
            tiles += split(r, ink: ink, w: w, h: h, sx: sx, sy: sy, maxTile: maxTile)
        }
        return Self.readingOrder(tiles, rowTolerance: maxTile * 0.25)
    }

    func inkMask(_ px: [UInt8], _ w: Int, _ h: Int) -> [Bool] {
        var mask = [Bool](repeating: false, count: w * h)
        for i in 0..<(w * h) {
            let o = i * 4
            mask[i] = min(px[o], px[o + 1], px[o + 2]) < inkThreshold && px[o + 3] > 0
        }
        return mask
    }

    static func mergeOverlapping(_ input: [CGRect]) -> [CGRect] {
        var rects = input.filter { !$0.isEmpty }
        var changed = true
        while changed {
            changed = false
            outer: for i in rects.indices { for j in rects.indices where j > i && rects[i].intersects(rects[j]) {
                rects[i] = rects[i].union(rects[j]); rects.remove(at: j); changed = true; break outer
            } }
        }
        return rects
    }

    /// Splits a rect into ≤ maxTile pieces, choosing cut positions with the least ink nearby.
    func split(_ rect: CGRect, ink: [Bool], w: Int, h: Int, sx: CGFloat, sy: CGFloat, maxTile: CGFloat) -> [CGRect] {
        let nx = Int((rect.width / maxTile).rounded(.up)), ny = Int((rect.height / maxTile).rounded(.up))
        guard nx > 1 || ny > 1 else { return [rect] }
        // Ink profiles in overview pixels.
        let x0 = max(0, Int(rect.minX / sx)), x1 = min(w, Int(rect.maxX / sx)), y0 = max(0, Int(rect.minY / sy)), y1 = min(h, Int(rect.maxY / sy))
        var rowInk = [Int](repeating: 0, count: max(0, y1 - y0)), colInk = [Int](repeating: 0, count: max(0, x1 - x0))
        for y in y0..<y1 { for x in x0..<x1 where ink[y * w + x] { rowInk[y - y0] += 1; colInk[x - x0] += 1 } }

        /// Greedy: from each cut, look for the emptiest line between 60% and 100% of `maxTile` ahead,
        /// so no piece can exceed `maxTile` while cuts still prefer the gaps between written lines.
        func cuts(_ n: Int, profile: [Int], origin: CGFloat, scale: CGFloat, length: CGFloat) -> [CGFloat] {
            guard n > 1, !profile.isEmpty else { return [origin, origin + length] }
            let maxSteps = max(1, Int(maxTile / scale) - 1)
            let minSteps = max(1, Int(CGFloat(maxSteps) * 0.6))
            var result = [origin]
            var pos = 0
            while profile.count - pos > maxSteps {
                let lo = pos + minSteps, hi = min(profile.count - 1, pos + maxSteps)
                let best = (lo...hi).min { profile[$0] < profile[$1] } ?? hi
                result.append(origin + CGFloat(best) * scale)
                pos = best
            }
            result.append(origin + length)
            return result
        }
        let xs = cuts(nx, profile: colInk, origin: rect.minX, scale: sx, length: rect.width)
        let ys = cuts(ny, profile: rowInk, origin: rect.minY, scale: sy, length: rect.height)
        let overlap = min(maxTile * 0.07, 80)   // lines cut at one edge appear whole in the neighbour
        var out: [CGRect] = []
        for j in 0..<(ys.count - 1) { for i in 0..<(xs.count - 1) {
            let r = CGRect(x: xs[i], y: ys[j], width: xs[i + 1] - xs[i], height: ys[j + 1] - ys[j])
                .insetBy(dx: -overlap, dy: -overlap).intersection(rect)
            out.append(r)
        } }
        // Drop pieces with no ink at all.
        return out.filter { r in
            let ax = max(0, Int(r.minX / sx)), bx = min(w, Int(r.maxX / sx)), ay = max(0, Int(r.minY / sy)), by = min(h, Int(r.maxY / sy))
            for y in ay..<by { for x in ax..<bx where ink[y * w + x] { return true } }
            return false
        }
    }

    /// Top-to-bottom bands; within a band right-to-left (Persian notes are written right-to-left).
    static func readingOrder(_ tiles: [CGRect], rowTolerance: CGFloat) -> [CGRect] {
        let sorted = tiles.sorted { $0.minY < $1.minY }
        var bands: [[CGRect]] = []
        for t in sorted {
            if let last = bands.last?.first, abs(t.minY - last.minY) <= rowTolerance { bands[bands.count - 1].append(t) }
            else { bands.append([t]) }
        }
        return bands.flatMap { $0.sorted { $0.maxX > $1.maxX } }
    }
}
