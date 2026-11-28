import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Image helpers built on CoreGraphics/ImageIO (no AppKit, safe off the main thread).
public enum Raster {
    /// Max long edge sent to Claude (it downsizes anything larger, so more pixels only cost bytes).
    public static let aiMaxPixels = 1568

    static let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

    static func context(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// Loads an image file with EXIF orientation applied, scaled so its long edge is at most `maxPixels`.
    public static func loadImage(at url: URL, maxPixels: Int) throws -> CGImage {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw ImportError.unreadable("image") }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
            throw ImportError.unreadable("image decode")
        }
        return img
    }

    public static func encode(_ image: CGImage, as type: UTType, quality: Double = 0.88) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            throw ImportError.storageFailed("encoder")
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ImportError.storageFailed("encode") }
        return data as Data
    }

    /// Writes atomically (temp + rename); overwrites an existing render with the same deterministic name.
    public static func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try data.write(to: url, options: .atomic)
    }

    /// Size of a PDF page in points, in display orientation (rotation applied).
    public static func displaySize(of page: PDFPage) -> CGSize {
        let b = page.bounds(for: .mediaBox)
        return page.rotation % 180 == 0 ? b.size : CGSize(width: b.height, height: b.width)
    }

    /// Renders `region` (display points, top-left origin) of a PDF page at `scale` pixels per point, on white.
    public static func render(page: PDFPage, region: CGRect, scale: CGFloat) throws -> CGImage {
        let w = max(1, Int((region.width * scale).rounded())), h = max(1, Int((region.height * scale).rounded()))
        guard w * h <= 40_000_000, let ctx = context(width: w, height: h) else { throw ImportError.unreadable("page too large to render") }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        let pageH = displaySize(of: page).height
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -region.minX, y: -(pageH - region.maxY))
        page.draw(with: .mediaBox, to: ctx)
        guard let img = ctx.makeImage() else { throw ImportError.unreadable("render") }
        return img
    }

    /// RGBA bytes of an image (for analysis).
    static func pixels(of image: CGImage) -> (bytes: [UInt8], width: Int, height: Int) {
        let w = image.width, h = image.height
        var bytes = [UInt8](repeating: 255, count: w * h * 4)
        bytes.withUnsafeMutableBytes { buf in
            if let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                   space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
        }
        return (bytes, w, h)
    }
}

/// 64-bit difference hash for near-duplicate page detection.
public enum PerceptualHash {
    public static func dHash(_ image: CGImage) -> UInt64 {
        guard let ctx = CGContext(data: nil, width: 9, height: 8, bitsPerComponent: 8, bytesPerRow: 9,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return 0 }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: 9, height: 8))
        guard let data = ctx.data else { return 0 }
        let p = data.bindMemory(to: UInt8.self, capacity: 72)
        var hash: UInt64 = 0
        for row in 0..<8 {
            for col in 0..<8 {
                hash <<= 1
                if p[row * 9 + col] < p[row * 9 + col + 1] { hash |= 1 }
            }
        }
        return hash
    }

    public static func distance(_ a: UInt64, _ b: UInt64) -> Int { (a ^ b).nonzeroBitCount }

    /// Pages this close are treated as "probably the same page".
    public static let nearDuplicateThreshold = 6
}
