import CryptoKit
import Foundation

public struct StoredOriginal: Sendable, Equatable {
    public let sha256: String
    public let url: URL
    public let byteSize: Int64
    public let format: FileFormat
    /// True if identical bytes were already stored (exact duplicate).
    public let alreadyExisted: Bool
}

/// Content-addressed, write-once storage for imported originals.
/// Files are copied (the user's file is only ever read), hashed while copying, fsynced,
/// atomically renamed into `originals/<ab>/<sha256>.<ext>`, and made read-only.
public struct OriginalStore: Sendable {
    public let root: URL
    public init(root: URL) { self.root = root }

    public func url(sha256: String, format: FileFormat) -> URL {
        root.appendingPathComponent(String(sha256.prefix(2)), isDirectory: true)
            .appendingPathComponent("\(sha256).\(format.fileExtension)")
    }

    public func store(fileAt source: URL) throws -> StoredOriginal {
        let format = try FileSniffer.detect(url: source)
        let size = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        try ImportLimits.check(format, size: size)
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        return try write(format: format) { sink in
            while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty { try sink(chunk) }
        }
    }

    public func store(text: String) throws -> StoredOriginal {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ImportError.emptyText }
        let data = Data(text.utf8)
        try ImportLimits.check(.txt, size: Int64(data.count))
        return try write(format: .txt) { sink in try sink(data) }
    }

    private func write(format: FileFormat, produce: ((Data) throws -> Void) throws -> Void) throws -> StoredOriginal {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let temp = root.appendingPathComponent(".incoming-\(UUID().uuidString)")
            guard fm.createFile(atPath: temp.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw ImportError.storageFailed("cannot create temp file")
            }
            defer { try? fm.removeItem(at: temp) }
            let out = try FileHandle(forWritingTo: temp)
            var hasher = SHA256()
            var size: Int64 = 0
            do {
                try produce { chunk in
                    hasher.update(data: chunk)
                    try out.write(contentsOf: chunk)
                    size += Int64(chunk.count)
                }
                try out.synchronize()
                try out.close()
            } catch {
                try? out.close()
                throw error
            }
            let sha = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            let dest = url(sha256: sha, format: format)
            if fm.fileExists(atPath: dest.path) {
                let existing = (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
                guard existing == size else { throw ImportError.storageFailed("hash collision or damaged original") }
                return StoredOriginal(sha256: sha, url: dest, byteSize: size, format: format, alreadyExisted: true)
            }
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            try fm.moveItem(at: temp, to: dest)
            try fm.setAttributes([.posixPermissions: 0o400], ofItemAtPath: dest.path)
            return StoredOriginal(sha256: sha, url: dest, byteSize: size, format: format, alreadyExisted: false)
        } catch let e as ImportError {
            throw e
        } catch {
            throw ImportError.storageFailed(String(describing: error))
        }
    }

    /// Re-hashes a stored original (integrity check).
    public static func sha256(of url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try h.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
