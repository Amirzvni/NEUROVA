import CoreGraphics
import Foundation
import NeurovaDomain
import PDFKit
import UniformTypeIdentifiers

public struct IngestedSegment: Sendable, Equatable {
    public let index: Int
    /// Where this segment sits on its page (normalized, top-left origin).
    public let rect: NormalizedRect
    public let renderPath: URL
    public let pixelWidth: Int
    public let pixelHeight: Int
}

public struct IngestedPage: Sendable, Equatable {
    public let index: Int
    public let widthPoints: Double
    public let heightPoints: Double
    public let perceptualHash: UInt64?
    /// Real text found in the file (PDF text layer or pasted text). Never OCR output.
    public let textLayer: String?
    public let overviewPath: URL?
    public let segments: [IngestedSegment]
}

public struct IngestResult: Sendable, Equatable {
    public let original: StoredOriginal
    public let originalFilename: String
    public let pages: [IngestedPage]
    public var segmentCount: Int { pages.reduce(0) { $0 + $1.segments.count } }
}

/// Local, deterministic, AI-free processing of an imported file. Safe to re-run (idempotent):
/// originals are content-addressed and renders have deterministic names.
public struct IngestService: Sendable {
    public let originals: OriginalStore
    public let rendersRoot: URL
    /// Pixels per point for tiles of large canvases (Freeform boards).
    public var tileScale: CGFloat = 1.5
    /// Pages whose long edge is at most this many points are sent whole.
    public var wholePageLimit: CGFloat = 1400
    public var overviewPixels = 1024

    public init(originals: OriginalStore, rendersRoot: URL) {
        self.originals = originals; self.rendersRoot = rendersRoot
    }

    public func ingest(fileAt url: URL) throws -> IngestResult {
        let stored = try originals.store(fileAt: url)
        return try process(stored, filename: url.lastPathComponent)
    }

    public func ingest(text: String, title: String) throws -> IngestResult {
        let stored = try originals.store(text: text)
        return try process(stored, filename: title)
    }

    /// Re-derives pages/renders from an already stored original (used on resume).
    public func process(_ stored: StoredOriginal, filename: String) throws -> IngestResult {
        let dir = rendersRoot.appendingPathComponent(stored.sha256, isDirectory: true)
        switch stored.format.kind {
        case .pdf: return IngestResult(original: stored, originalFilename: filename, pages: try pdfPages(stored.url, dir: dir))
        case .image: return IngestResult(original: stored, originalFilename: filename, pages: [try imagePage(stored.url, dir: dir)])
        case .text:
            let text = try String(contentsOf: stored.url, encoding: .utf8)
            return IngestResult(original: stored, originalFilename: filename, pages: [
                IngestedPage(index: 0, widthPoints: 0, heightPoints: 0, perceptualHash: nil, textLayer: text,
                             overviewPath: nil, segments: []),
            ])
        }
    }

    // MARK: PDF

    func pdfPages(_ url: URL, dir: URL) throws -> [IngestedPage] {
        guard let doc = PDFDocument(url: url) else { throw ImportError.unreadable("PDF") }
        if doc.isLocked { throw ImportError.unreadable("PDF is password protected") }
        guard doc.pageCount > 0 else { throw ImportError.unreadable("PDF has no pages") }
        guard doc.pageCount <= ImportLimits.maxPDFPages else { throw ImportError.tooManyPages(limit: ImportLimits.maxPDFPages) }

        var pages: [IngestedPage] = []
        for i in 0..<doc.pageCount {
            try autoreleasepool {
                guard let page = doc.page(at: i) else { throw ImportError.unreadable("page \(i + 1)") }
                let size = Raster.displaySize(of: page)
                let longEdge = max(size.width, size.height)
                let full = CGRect(origin: .zero, size: size)

                let overview = try Raster.render(page: page, region: full, scale: CGFloat(overviewPixels) / longEdge)
                let overviewURL = dir.appendingPathComponent("p\(i)-overview.png")
                try Raster.write(try Raster.encode(overview, as: .png), to: overviewURL)

                let tiles: [CGRect]
                if longEdge <= wholePageLimit {
                    tiles = [full]
                } else {
                    let maxTile = CGFloat(Raster.aiMaxPixels) / tileScale
                    tiles = ContentDetector().tiles(overview: overview, pageSize: size, maxTile: maxTile)
                }

                var segments: [IngestedSegment] = []
                for (j, rect) in tiles.enumerated() {
                    let scale = min(CGFloat(Raster.aiMaxPixels) / max(rect.width, rect.height), longEdge <= wholePageLimit ? 4 : tileScale)
                    let img = try Raster.render(page: page, region: rect, scale: scale)
                    let segURL = dir.appendingPathComponent("p\(i)-s\(j).png")
                    try Raster.write(try Raster.encode(img, as: .png), to: segURL)
                    segments.append(IngestedSegment(
                        index: j,
                        rect: NormalizedRect(x: rect.minX / size.width, y: rect.minY / size.height,
                                             w: rect.width / size.width, h: rect.height / size.height),
                        renderPath: segURL, pixelWidth: img.width, pixelHeight: img.height))
                }
                let text = (page.string ?? "")
                    .replacingOccurrences(of: "\u{FFFC}", with: "")   // object placeholders (stickers/images)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                pages.append(IngestedPage(index: i, widthPoints: size.width, heightPoints: size.height,
                                          perceptualHash: PerceptualHash.dHash(overview),
                                          textLayer: text.isEmpty ? nil : text,
                                          overviewPath: overviewURL, segments: segments))
            }
        }
        return pages
    }

    // MARK: Image

    func imagePage(_ url: URL, dir: URL) throws -> IngestedPage {
        let ai = try Raster.loadImage(at: url, maxPixels: Raster.aiMaxPixels)
        let overview = try Raster.loadImage(at: url, maxPixels: overviewPixels)
        let segURL = dir.appendingPathComponent("p0-s0.jpg")
        try Raster.write(try Raster.encode(ai, as: .jpeg, quality: 0.9), to: segURL)
        let overviewURL = dir.appendingPathComponent("p0-overview.jpg")
        try Raster.write(try Raster.encode(overview, as: .jpeg, quality: 0.85), to: overviewURL)
        return IngestedPage(index: 0, widthPoints: Double(ai.width), heightPoints: Double(ai.height),
                            perceptualHash: PerceptualHash.dHash(overview), textLayer: nil, overviewPath: overviewURL,
                            segments: [IngestedSegment(index: 0, rect: .full, renderPath: segURL,
                                                       pixelWidth: ai.width, pixelHeight: ai.height)])
    }
}

// MARK: - Helpers for the pipeline and cleanup

extension IngestService {
    /// The page overview with one segment outlined in red, as JPEG bytes (in memory only, nothing written).
    public static func outlinedOverview(at url: URL, highlight rect: NormalizedRect) throws -> Data {
        let img = try Raster.loadImage(at: url, maxPixels: 1024)
        let w = img.width, h = img.height
        guard let ctx = Raster.context(width: w, height: h) else { throw ImportError.unreadable("overview") }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        let r = CGRect(x: rect.x * Double(w), y: (1 - rect.y - rect.h) * Double(h), width: rect.w * Double(w), height: rect.h * Double(h))
        ctx.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 0.08)); ctx.fill(r)
        ctx.setStrokeColor(CGColor(red: 0.9, green: 0, blue: 0, alpha: 1)); ctx.setLineWidth(max(3, Double(w) / 250)); ctx.stroke(r)
        guard let out = ctx.makeImage() else { throw ImportError.unreadable("overview") }
        return try Raster.encode(out, as: .jpeg, quality: 0.8)
    }

    /// Re-renders one segment exactly (same rect) from the stored original — used after tile images were cleaned up.
    public static func renderSegment(original: URL, format: FileFormat, pageIndex: Int, rect: NormalizedRect, to url: URL) throws {
        switch format.kind {
        case .pdf:
            guard let doc = PDFDocument(url: original), let page = doc.page(at: pageIndex) else { throw ImportError.unreadable("PDF") }
            let size = Raster.displaySize(of: page)
            let region = CGRect(x: rect.x * size.width, y: rect.y * size.height, width: rect.w * size.width, height: rect.h * size.height)
            let scale = CGFloat(Raster.aiMaxPixels) / max(region.width, region.height)
            let img = try Raster.render(page: page, region: region, scale: scale)
            try Raster.write(try Raster.encode(img, as: .png), to: url)
        case .image:
            let img = try Raster.loadImage(at: original, maxPixels: Raster.aiMaxPixels)
            try Raster.write(try Raster.encode(img, as: .jpeg, quality: 0.9), to: url)
        case .text:
            break
        }
    }

    /// Deletes the AI tile images of a document (keeps the original and the small overview).
    /// Returns the number of files removed.
    @discardableResult
    public static func removeSegmentRenders(in dir: URL) -> Int {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return 0 }
        var removed = 0
        for f in files where f.lastPathComponent.range(of: #"^p\d+-s\d+\.(png|jpg)$"#, options: .regularExpression) != nil {
            if (try? fm.removeItem(at: f)) != nil { removed += 1 }
        }
        return removed
    }
}
