import CoreGraphics
import Foundation
import ImageIO
import NeurovaDomain
import Testing
import UniformTypeIdentifiers
@testable import NeurovaImport

private func tempDir() -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("import-tests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

/// "Handwriting" stand-in: rows of dark strokes inside a rect (top-left origin coordinates).
private struct InkBlock { var rect: CGRect; var lineGap: CGFloat = 40 }

/// Writes a one-page PDF of the given size with ink blocks drawn as lines of strokes.
private func makePDF(size: CGSize, blocks: [InkBlock], to url: URL) {
    var box = CGRect(origin: .zero, size: size)
    let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
    ctx.beginPDFPage(nil)
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(box)
    ctx.setFillColor(CGColor(red: 0.1, green: 0.1, blue: 0.4, alpha: 1))
    for b in blocks {
        var y = b.rect.minY
        while y + 14 <= b.rect.maxY {
            // flip to PDF coordinates (bottom-left origin)
            ctx.fill(CGRect(x: b.rect.minX, y: size.height - y - 14, width: b.rect.width, height: 14))
            y += b.lineGap
        }
    }
    ctx.endPDFPage(); ctx.closePDF()
}

private func makeImage(width: Int, height: Int, to url: URL, type: UTType = .png, mark: Bool = false) {
    let ctx = Raster.context(width: width, height: height)!
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0.5, alpha: 1))
    for i in 0..<10 { ctx.fill(CGRect(x: 100, y: 200 + i * 300, width: width - 200, height: 30)) }
    if mark {   // a genuinely different page: vertical columns of ink instead of lines
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0.5, alpha: 1))
        for i in 0..<6 { ctx.fill(CGRect(x: 40 + i * width / 6, y: 0, width: width / 14, height: height * (i + 2) / 8)) }
    }
    let data = try! Raster.encode(ctx.makeImage()!, as: type)
    try! data.write(to: url)
}

@Suite struct SnifferTests {
    @Test func detectsByContentNotExtension() {
        #expect(FileSniffer.detect(header: Data("%PDF-1.7\n".utf8), fileExtension: "png") == .pdf)
        #expect(FileSniffer.detect(header: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0]), fileExtension: "pdf") == .png)
        #expect(FileSniffer.detect(header: Data([0xFF, 0xD8, 0xFF, 0xE0]), fileExtension: "") == .jpeg)
        var heic = Data([0, 0, 0, 24]); heic.append(Data("ftypheic".utf8)); heic.append(Data([0, 0, 0, 0]))
        #expect(FileSniffer.detect(header: heic, fileExtension: "HEIC") == .heic)
        #expect(FileSniffer.detect(header: Data("سلام GDP".utf8), fileExtension: "txt") == .txt)
        #expect(FileSniffer.detect(header: Data([0x4D, 0x5A, 0x90, 0x00]), fileExtension: "pdf") == nil)   // an .exe renamed .pdf
        #expect(FileSniffer.detect(header: Data("plain".utf8), fileExtension: "sh") == nil)
    }
}

@Suite struct OriginalStoreTests {
    @Test func storesReadOnlyContentAddressedAndDetectsDuplicates() throws {
        let dir = tempDir()
        let source = dir.appendingPathComponent("notes.png")
        makeImage(width: 400, height: 300, to: source)
        let before = try Data(contentsOf: source)
        let store = OriginalStore(root: dir.appendingPathComponent("originals"))

        let first = try store.store(fileAt: source)
        #expect(!first.alreadyExisted)
        #expect(first.format == .png)
        #expect(try OriginalStore.sha256(of: first.url) == first.sha256)
        #expect(try Data(contentsOf: first.url) == before)
        #expect(try Data(contentsOf: source) == before)                       // the user's file is untouched
        let perms = try FileManager.default.attributesOfItem(atPath: first.url.path)[.posixPermissions] as? Int
        #expect(perms == 0o400)
        #expect(first.url.path.contains("/\(first.sha256.prefix(2))/\(first.sha256).png"))

        let copy = dir.appendingPathComponent("renamed copy.png")
        try FileManager.default.copyItem(at: source, to: copy)
        let second = try store.store(fileAt: copy)
        #expect(second.alreadyExisted)
        #expect(second.sha256 == first.sha256)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: store.root.path).filter { $0.hasPrefix(".incoming") }
        #expect(leftovers.isEmpty)
    }

    @Test func rejectsUnsupportedAndEmpty() throws {
        let dir = tempDir()
        let store = OriginalStore(root: dir)
        let bad = dir.appendingPathComponent("x.pdf")
        try Data([0x4D, 0x5A, 0x90, 0x00, 1, 2, 3]).write(to: bad)
        #expect(throws: ImportError.unsupportedFormat) { try store.store(fileAt: bad) }
        #expect(throws: ImportError.emptyText) { try store.store(text: "  \n ") }
    }
}

@Suite struct IngestTests {
    let dir = tempDir()
    var service: IngestService {
        IngestService(originals: OriginalStore(root: dir.appendingPathComponent("originals")),
                      rendersRoot: dir.appendingPathComponent("renders"))
    }

    @Test func freeformCanvasIsTiledAroundInkOnly() throws {
        let size = CGSize(width: 4000, height: 6000)
        let small = InkBlock(rect: CGRect(x: 300, y: 400, width: 1200, height: 500))
        let tall = InkBlock(rect: CGRect(x: 2500, y: 3000, width: 1300, height: 2800))
        let url = dir.appendingPathComponent("board.pdf")
        makePDF(size: size, blocks: [small, tall], to: url)

        let result = try service.ingest(fileAt: url)
        let page = try #require(result.pages.first)
        #expect(result.pages.count == 1)
        #expect(page.perceptualHash != nil)
        #expect(page.textLayer == nil)
        #expect(FileManager.default.fileExists(atPath: page.overviewPath!.path))

        let maxTile = CGFloat(Raster.aiMaxPixels) / 1.5
        let tiles = page.segments.map { s in
            CGRect(x: s.rect.x * size.width, y: s.rect.y * size.height, width: s.rect.w * size.width, height: s.rect.h * size.height)
        }
        #expect(tiles.count >= 2 + 2)                    // the tall block needs splitting
        #expect(tiles.count <= 12)                       // but the empty canvas is skipped
        for t in tiles {
            #expect(t.width <= maxTile + 161 && t.height <= maxTile + 161, "tile too large: \(t)")
            // Nothing in the big empty band between the blocks.
            #expect(!(t.minY > 1100 && t.maxY < 2900), "tile in blank area: \(t)")
        }
        // Every line of ink is inside some tile.
        for block in [small, tall] {
            var y = block.rect.minY + 7
            while y < block.rect.maxY {
                for x in stride(from: block.rect.minX + 10, to: block.rect.maxX, by: 200) {
                    #expect(tiles.contains { $0.contains(CGPoint(x: x, y: y)) }, "ink at \(x),\(y) not covered")
                }
                y += block.lineGap
            }
        }
        for s in page.segments {
            #expect(max(s.pixelWidth, s.pixelHeight) <= Raster.aiMaxPixels)
            #expect(FileManager.default.fileExists(atPath: s.renderPath.path))
            #expect(s.rect.isValid)
        }
    }

    @Test func normalPageIsOneSegment() throws {
        let url = dir.appendingPathComponent("a4.pdf")
        makePDF(size: CGSize(width: 595, height: 842), blocks: [InkBlock(rect: CGRect(x: 60, y: 80, width: 470, height: 600))], to: url)
        let page = try #require(try service.ingest(fileAt: url).pages.first)
        #expect(page.segments.count == 1)
        #expect(page.segments[0].rect == NormalizedRect(x: 0, y: 0, w: 1, h: 1))
        #expect(max(page.segments[0].pixelWidth, page.segments[0].pixelHeight) == Raster.aiMaxPixels)
    }

    @Test func photoIsDownscaledForAI() throws {
        let url = dir.appendingPathComponent("photo.jpg")
        makeImage(width: 3024, height: 4032, to: url, type: .jpeg)
        let result = try service.ingest(fileAt: url)
        let seg = try #require(result.pages.first?.segments.first)
        #expect(result.original.format == .jpeg)
        #expect(seg.pixelHeight == Raster.aiMaxPixels)
        #expect(seg.pixelWidth == 1176)
    }

    @Test func reIngestIsIdempotent() throws {
        let url = dir.appendingPathComponent("photo.png")
        makeImage(width: 800, height: 600, to: url)
        let a = try service.ingest(fileAt: url)
        let b = try service.ingest(fileAt: url)
        #expect(b.original.alreadyExisted)
        #expect(a.pages == b.pages)
    }

    @Test func pastedTextBecomesTextLayer() throws {
        let text = "تعریف تورم: افزایش سطح عمومی قیمت‌ها\nGDP = C + I + G + (X − M)"
        let result = try service.ingest(text: text, title: "Pasted")
        #expect(result.original.format == .txt)
        #expect(result.pages.first?.textLayer == text)
        #expect(result.segmentCount == 0)
    }
}

@Suite struct PerceptualHashTests {
    @Test func identicalCloseAndDifferent() throws {
        let dir = tempDir()
        let a = dir.appendingPathComponent("a.png"), b = dir.appendingPathComponent("b.png")
        makeImage(width: 600, height: 800, to: a)
        makeImage(width: 600, height: 800, to: b, mark: true)
        let ia = try Raster.loadImage(at: a, maxPixels: 600), ib = try Raster.loadImage(at: b, maxPixels: 600)
        let ha = PerceptualHash.dHash(ia)
        #expect(PerceptualHash.distance(ha, PerceptualHash.dHash(ia)) == 0)
        let small = try Raster.loadImage(at: a, maxPixels: 300)            // same page, other resolution
        #expect(PerceptualHash.distance(ha, PerceptualHash.dHash(small)) <= PerceptualHash.nearDuplicateThreshold)
        #expect(PerceptualHash.distance(ha, PerceptualHash.dHash(ib)) > PerceptualHash.nearDuplicateThreshold)
    }
}
