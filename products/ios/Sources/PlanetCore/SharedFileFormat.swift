import Foundation

/// Routes the existing wire formats independently of the sender's filename.
public enum SharedFileFormat: String, CaseIterable, Sendable {
    case recipe, postcard, invitation, journal, plan, readings

    public var filenameExtension: String {
        switch self {
        case .recipe: "petitrecipe"
        case .postcard: "petitpostcard"
        case .invitation: "petitinvitation"
        case .journal: "petitjournal"
        case .plan: "petitplan"
        case .readings: "petitreadings"
        }
    }

    public var title: String {
        switch self {
        case .recipe: "Traveling recipe"
        case .postcard: "Traveling postcard"
        case .invitation: "Traveling invitation"
        case .journal: "Journal backup"
        case .plan: "Play plan"
        case .readings: "Saved readings"
        }
    }

    public enum Problem: Error, LocalizedError {
        case foreign, damaged(SharedFileFormat?), newer(SharedFileFormat)

        public var errorDescription: String? {
            switch self {
            case .foreign:
                "Choose a card, journal backup, play plan or readings file made for Dear Little Planet."
            case .damaged(let kind):
                "This \(kind?.title.lowercased() ?? "file") couldn’t be read, so try another copy."
            case .newer(let kind):
                "Update Dear Little Planet to open this newer \(kind.title.lowercased())."
            }
        }
    }

    /// Read a regular document while its provider grants coordinated access.
    public static func readFile<Value>(at url: URL, _ read: (URL) throws -> Value) throws -> Value {
        var coordinationError: NSError?
        var result: Result<Value, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinationError) { coordinated in
            result = Result {
                try Task.checkCancellation()
                let values = try coordinated.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else { throw Problem.damaged(nil) }
                return try read(coordinated)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw Problem.damaged(nil) }
        return try result.get()
    }

    /// Check only the binary header. The journal preview verifies the streamed payload later.
    public static func isStreamedJournal(at url: URL) throws -> Bool {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard try file.read(upToCount: JournalBackupFile.signature.count) == JournalBackupFile.signature else { return false }
        let version = try JournalBackupFile.Reader(afterSignature: file).readNumber()
        if version > JournalBackupFile.version { throw Problem.newer(.journal) }
        guard version == JournalBackupFile.version else { throw Problem.damaged(.journal) }
        return true
    }

    /// A recognized header selects a preview. Its existing decoder still validates the payload.
    public static func json(_ data: Data, hintedBy filenameExtension: String) throws -> Self {
        struct Header: Decodable { let format: String? }
        let hint = allCases.first { $0.filenameExtension == filenameExtension.lowercased() }
        guard let header = try? JSONDecoder().decode(Header.self, from: data) else { throw Problem.damaged(hint) }
        guard let format = header.format else { throw Problem.foreign }
        let families: [(Self, String, Int)] = [
            (.recipe, "planet-journal-traveling-recipe-", 1),
            (.postcard, "planet-journal-traveling-postcard-", 1),
            (.invitation, "planet-journal-traveling-invitation-", 1),
            (.journal, "petit-journal-v", 1),
            (.plan, "petit-play-plan-v", 9),
            (.readings, "petit-readings-v", 4)
        ]
        for (kind, prefix, latest) in families where format.hasPrefix(prefix) {
            let suffix = format.dropFirst(prefix.count)
            guard let version = Int(suffix), version > 0, String(version) == suffix else { throw Problem.damaged(kind) }
            guard version <= latest else { throw Problem.newer(kind) }
            return kind
        }
        throw Problem.foreign
    }
}
