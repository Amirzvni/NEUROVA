import Foundation
import NeurovaDomain

/// Concrete on-disk format of an original.
public enum FileFormat: String, Codable, Sendable {
    case pdf, png, jpeg, heic, txt

    public var kind: DocumentKind {
        switch self {
        case .pdf: .pdf
        case .png, .jpeg, .heic: .image
        case .txt: .text
        }
    }
    public var fileExtension: String { self == .jpeg ? "jpg" : rawValue }
}

public enum ImportError: Error, Equatable, Sendable {
    case unsupportedFormat
    case tooLarge(limitMB: Int)
    case tooManyPages(limit: Int)
    case unreadable(String)
    case emptyText
    case storageFailed(String)
}

public enum ImportLimits {
    public static let maxPDFBytes: Int64 = 300 * 1024 * 1024
    public static let maxImageBytes: Int64 = 60 * 1024 * 1024
    public static let maxTextBytes: Int64 = 2 * 1024 * 1024
    public static let maxPDFPages = 200

    static func check(_ format: FileFormat, size: Int64) throws {
        let limit: Int64 = switch format.kind {
        case .pdf: maxPDFBytes
        case .image: maxImageBytes
        case .text: maxTextBytes
        }
        if size > limit { throw ImportError.tooLarge(limitMB: Int(limit / 1024 / 1024)) }
    }
}

/// Identifies files by their content (magic bytes), never by extension alone.
public enum FileSniffer {
    public static func detect(header: Data, fileExtension: String) -> FileFormat? {
        let b = [UInt8](header.prefix(16))
        if b.starts(with: Array("%PDF-".utf8)) { return .pdf }
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return .png }
        if b.starts(with: [0xFF, 0xD8, 0xFF]) { return .jpeg }
        if b.count >= 12, Array(b[4..<8]) == Array("ftyp".utf8) {
            let brand = String(decoding: b[8..<12], as: UTF8.self)
            if ["heic", "heix", "mif1", "msf1", "hevc", "heim", "heis"].contains(brand) { return .heic }
        }
        if ["txt", "md", "text"].contains(fileExtension.lowercased()),
           String(data: header, encoding: .utf8) != nil || header.isEmpty {
            return .txt
        }
        return nil
    }

    public static func detect(url: URL) throws -> FileFormat {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let header = try handle.read(upToCount: 64) ?? Data()
        guard let format = detect(header: header, fileExtension: url.pathExtension) else {
            throw ImportError.unsupportedFormat
        }
        return format
    }
}
