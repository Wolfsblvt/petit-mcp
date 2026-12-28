import CryptoKit
import Foundation

/// Versioned single-file framing. The verified index supplies the sorted, unique picture keys,
/// so records need only a big-endian byte count followed by their original bytes.
enum JournalBackupFile {
    static let signature = Data("petit-journal\n".utf8)
    static let version: UInt64 = 2
    // The index contains words and picture keys. Original bytes have no aggregate limit.
    static let maximumIndexBytes = 16 * 1024 * 1024
    // Legacy JSON embeds base64 originals, including up to 20 MiB on a multi-picture page.
    static let maximumLegacyBytes = 64 * 1024 * 1024
    private static let chunkSize = 256 * 1024

    static func writeHeader(index: Data, to file: FileHandle) throws {
        guard index.count <= maximumIndexBytes else { throw MemoryBook.ArchiveProblem.tooLarge }
        try file.write(contentsOf: signature)
        try writeNumber(version, to: file)
        try writeNumber(UInt64(index.count), to: file)
        try file.write(contentsOf: Data(SHA256.hash(data: index)))
        try file.write(contentsOf: index)
    }

    private static func writeNumber(_ value: UInt64, to file: FileHandle) throws {
        var bytes = value.bigEndian
        try file.write(contentsOf: withUnsafeBytes(of: &bytes) { Data($0) })
    }

    static func writeRecord(_ bytes: Data, to file: FileHandle) throws {
        try writeNumber(UInt64(bytes.count), to: file)
        try file.write(contentsOf: bytes)
    }

    /// A file on its way to another place stays unreadable while the device is locked.
    static func createExport(at url: URL) throws {
        var options: Data.WritingOptions = [.withoutOverwriting]
        #if os(iOS)
        options.insert(.completeFileProtection)
        #endif
        try Data().write(to: url, options: options)
    }

    /// A verified original keeps the journal's own protection, so a widget can still show it on a locked device.
    static func createOriginal(at url: URL, contents: Data = Data()) throws {
        var options: Data.WritingOptions = [.withoutOverwriting]
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        try contents.write(to: url, options: options)
    }

    struct Reader {
        let file: FileHandle
        private let end: UInt64

        init(afterSignature file: FileHandle) throws {
            self.file = file
            let start = try file.offset()
            end = try file.seekToEnd()
            try file.seek(toOffset: start)
        }

        func readNumber() throws -> UInt64 {
            try readExactly(8).reduce(0) { ($0 << 8) | UInt64($1) }
        }

        func readIndex() throws -> Data {
            let size = try recordSize()
            guard size <= JournalBackupFile.maximumIndexBytes else { throw MemoryBook.ArchiveProblem.tooLarge }
            let digest = try readExactly(32)
            let bytes = try readExactly(size)
            guard Data(SHA256.hash(data: bytes)) == digest else { throw MemoryBook.ArchiveProblem.damagedArchive }
            return bytes
        }

        func readPicture(_ key: String, to destination: URL) throws {
            guard try !isAtEnd() else { throw MemoryBook.ArchiveProblem.missingPicture }
            var remaining = try recordSize()
            try JournalBackupFile.createOriginal(at: destination)
            let output = try FileHandle(forWritingTo: destination)
            defer { try? output.close() }
            var digest = SHA256()
            while remaining > 0 {
                try Task.checkCancellation()
                let count = min(remaining, JournalBackupFile.chunkSize)
                let bytes = try readExactly(count)
                try output.write(contentsOf: bytes)
                digest.update(data: bytes)
                remaining -= count
            }
            guard digest.finalize().map({ String(format: "%02x", $0) }).joined() == key
            else { throw MemoryBook.ArchiveProblem.damagedArchive }
            try output.close()
        }

        func isAtEnd() throws -> Bool { try file.offset() == end }

        private func recordSize() throws -> Int {
            let size = try readNumber()
            guard size > 0, let count = Int(exactly: size) else { throw MemoryBook.ArchiveProblem.damagedArchive }
            return count
        }

        private func readExactly(_ count: Int) throws -> Data {
            let offset = try file.offset()
            guard offset <= end, UInt64(count) <= end - offset else { throw MemoryBook.ArchiveProblem.damagedArchive }
            var result = Data()
            while result.count < count {
                try Task.checkCancellation()
                let request = min(count - result.count, JournalBackupFile.chunkSize)
                guard let bytes = try file.read(upToCount: request), !bytes.isEmpty
                else { throw MemoryBook.ArchiveProblem.damagedArchive }
                if bytes.count == count { return bytes }
                result.append(bytes)
            }
            return result
        }
    }
}

struct FileReadLimitExceeded: Error {}

extension FileHandle {
    /// Reject a large document before allocating its contents, and bound reads if it changes size.
    func readWholeFile(upTo limit: Int) throws -> Data {
        let length = try seekToEnd()
        guard length <= UInt64(limit) else { throw FileReadLimitExceeded() }
        try seek(toOffset: 0)
        var result = Data()
        while let chunk = try read(upToCount: min(256 * 1024, limit + 1 - result.count)), !chunk.isEmpty {
            try Task.checkCancellation()
            result.append(chunk)
            guard result.count <= limit else { throw FileReadLimitExceeded() }
        }
        return result
    }
}

/// Owns verified originals outside the journal until the player accepts the preview.
final class JournalBackupStaging: Sendable {
    let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}
