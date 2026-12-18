import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The Share extension and Shortcuts can leave pictures here without choosing a journal or account.
public struct SharedScreenshots: Sendable {
    private let directory: URL

    public static var device: Self? {
        #if targetEnvironment(simulator)
        if let value = ProcessInfo.processInfo.environment["JOURNAL_TEST_SHARE_INBOX"], let journey = UUID(uuidString: value) {
            return Self(directory: FileManager.default.temporaryDirectory.appendingPathComponent("PlanetJournalUITests", isDirectory: true)
                .appendingPathComponent(journey.uuidString, isDirectory: true).appendingPathComponent("shared-screenshots", isDirectory: true))
        }
        #endif
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.wolfsblvt.petitplanet.journal")
            .map { Self(directory: $0.appendingPathComponent("Screenshots", isDirectory: true)) }
    }

    init(directory: URL) { self.directory = directory }

    /// Publish the readable pictures together. Item-provider URLs expire when the callback returns.
    public struct Batch: Identifiable, Sendable {
        public let id: UUID
        public let pictures: [URL]
        public let received: Date
    }

    func begin() throws -> URL {
        var folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let staging = folder.appendingPathComponent("." + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        return staging
    }

    /// Preserve a selected image delivered as bytes by a Shortcut. The batch becomes visible only after the original is complete.
    public func enqueue(_ data: Data, suggestedName: String) throws {
        guard let image = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetStatus(image) == .statusComplete, CGImageSourceGetCount(image) > 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let staging = try begin()
        do {
            let target = staging.appendingPathComponent(Self.filename(index: 0, suggested: Self.albumDate(suggestedName)))
            try data.write(to: target, options: .atomic)
            #if os(iOS)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: target.path)
            #endif
            try finish(staging)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    /// Ask for the provider's registered image formats before requesting the generic image representation.
    @MainActor
    func copy(_ provider: NSItemProvider, to staging: URL, index: Int) async -> Bool {
        let image = UTType.image.identifier
        let formats = provider.registeredTypeIdentifiers.filter {
            $0 != image && UTType($0)?.conforms(to: .image) == true
        }
        let filename = provider.suggestedName
        for format in formats + [image] {
            let copied = await withCheckedContinuation { (reply: CheckedContinuation<Bool, Never>) in
                provider.loadFileRepresentation(forTypeIdentifier: format) { source, _ in
                    guard let source else {
                        reply.resume(returning: false)
                        return
                    }
                    do {
                        // The provider can remove this URL as soon as its callback returns.
                        try self.copy(source, to: staging, index: index, suggestedName: filename)
                        reply.resume(returning: true)
                    } catch { reply.resume(returning: false) }
                }
            }
            if copied { return true }
        }
        return false
    }

    func copy(_ source: URL, to staging: URL, index: Int, suggestedName: String? = nil) throws {
        guard let image = CGImageSourceCreateWithURL(source as CFURL, nil),
              CGImageSourceGetStatus(image) == .statusComplete, CGImageSourceGetCount(image) > 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let suggested = Self.albumDate(suggestedName ?? "") ?? Self.albumDate(source.lastPathComponent)
        let filename = Self.filename(index: index, suggested: suggested)
        let target = staging.appendingPathComponent(filename)
        let temporary = staging.appendingPathComponent("." + filename)
        let files = FileManager.default
        defer { if files.fileExists(atPath: temporary.path) { try? files.removeItem(at: temporary) } }
        try files.copyItem(at: source, to: temporary)
        #if os(iOS)
        try files.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: temporary.path)
        #endif
        try files.moveItem(at: temporary, to: target)
    }

    private static func filename(index: Int, suggested: Date?) -> String {
        let stamp = suggested.map { ".\(Int64(($0.timeIntervalSince1970 * 1000).rounded()))" } ?? ""
        return String(index) + stamp
    }

    /// PC album names look like Unix milliseconds. Offer this as a hint only, never automatic count evidence.
    public static func albumDate(_ filename: String) -> Date? {
        let stem = (filename as NSString).deletingPathExtension
        guard stem.count == 13, stem.allSatisfy(\.isNumber), let millis = Int64(stem) else { return nil }
        let date = Date(timeIntervalSince1970: Double(millis) / 1000)
        return date <= Date.now ? date : nil
    }

    func finish(_ staging: URL) throws {
        let target = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.moveItem(at: staging, to: target)
    }

    public func pending() throws -> [Batch] {
        let files = FileManager.default
        guard files.fileExists(atPath: directory.path) else { return [] }
        let folders = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.creationDateKey],
                                                   options: .skipsHiddenFiles)
        return try folders.compactMap { folder -> Batch? in
            guard let id = UUID(uuidString: folder.lastPathComponent) else { return nil }
            let pictures = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
                .filter { Int($0.deletingPathExtension().lastPathComponent) != nil }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            guard !pictures.isEmpty else { return nil }
            let received = try folder.resourceValues(forKeys: [.creationDateKey]).creationDate ?? .distantPast
            return Batch(id: id, pictures: pictures, received: received)
        }.sorted { $0.received < $1.received }
    }

    public func remove(_ batch: Batch) throws {
        try FileManager.default.removeItem(at: directory.appendingPathComponent(batch.id.uuidString))
    }
}
