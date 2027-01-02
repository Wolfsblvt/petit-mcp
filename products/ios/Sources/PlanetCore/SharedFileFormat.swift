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
        case foreign, damaged(SharedFileFormat?), newer(SharedFileFormat), tooLarge

        public var errorDescription: String? {
            switch self {
            case .foreign:
                "Choose a card, journal backup, play plan or readings file made for Dear Little Planet."
            case .damaged(let kind):
                "This \(kind?.title.lowercased() ?? "file") couldn’t be read, so try another copy."
            case .newer(let kind):
                "Update Dear Little Planet to open this newer \(kind.title.lowercased())."
            case .tooLarge:
                "This file is too large to open. For a whole journal, use a streamed journal backup."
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

    /// Read JSON under the appropriate limit while the provider still grants access.
    public static func readJSON(at url: URL, hintedBy filenameExtension: String) throws -> (kind: Self, data: Data?) {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let size = try file.seekToEnd()
        let cardLimit = TravelingPostcard.maximumFileBytes
        let documentLimit = JournalBackupFile.maximumLegacyBytes
        guard size <= UInt64(documentLimit) else { throw Problem.tooLarge }
        do {
            if size > UInt64(cardLimit) {
                try file.seek(toOffset: 0)
                // Large JSON needs a bounded format check before allocating or decoding the document.
                let kind = try format(largeJSONFormat(file, size: size))
                guard kind != .postcard, kind != .recipe, kind != .invitation else { throw Problem.tooLarge }
                // The selected journal checks the original file later, using its own bounded reader.
                if kind == .journal { return (.journal, nil) }
                return (kind, try file.readWholeFile(upTo: documentLimit))
            }
            let data = try file.readWholeFile(upTo: cardLimit)
            let kind = try json(data, hintedBy: filenameExtension)
            return (kind, kind == .journal ? nil : data)
        } catch is FileReadLimitExceeded {
            throw Problem.tooLarge
        }
    }

    /// Extract only the top-level format from UTF-8 exports. Leave full JSON validation to the decoder.
    private static func largeJSONFormat(_ file: FileHandle, size: UInt64) throws -> String {
        enum Token: Equatable { case key, format, ignored }
        var remaining = Int(size)
        var depth = 0
        var previous: UInt8 = 0
        var isFormatKey = false
        var token: Token?
        var quoted: [UInt8] = []
        var escaped = false
        var found: String?
        while remaining > 0 {
            try Task.checkCancellation()
            guard let chunk = try file.read(upToCount: min(64 * 1024, remaining)), !chunk.isEmpty
            else { throw Problem.damaged(nil) }
            remaining -= chunk.count
            for byte in chunk {
                if let current = token {
                    if current != .ignored, quoted.count < 256 { quoted.append(byte) }
                    if byte == 34 && !escaped {
                        switch current {
                        case .key:
                            isFormatKey = (try? JSONDecoder().decode(String.self, from: Data(quoted))) == "format"
                        case .format:
                            guard found == nil, quoted.count < 256 else { throw Problem.damaged(nil) }
                            found = try JSONDecoder().decode(String.self, from: Data(quoted))
                            isFormatKey = false
                        case .ignored:
                            break
                        }
                        token = nil
                        previous = byte
                    }
                    escaped = byte == 92 && !escaped
                    continue
                }
                switch byte {
                case 9, 10, 13, 32: continue
                case 34:
                    if depth == 1 && (previous == 123 || previous == 44) {
                        token = .key
                    } else if depth == 1 && previous == 58 && isFormatKey {
                        token = .format
                    } else {
                        token = .ignored
                    }
                    quoted.removeAll(keepingCapacity: true)
                    if token != .ignored { quoted.append(byte) }
                case 123, 91: depth += 1
                case 125, 93: depth -= 1
                default: break
                }
                previous = byte
            }
        }
        guard let found else { throw Problem.foreign }
        return found
    }

    /// A recognized header selects a preview. Its existing decoder still validates the payload.
    public static func json(_ data: Data, hintedBy filenameExtension: String) throws -> Self {
        struct Header: Decodable { let format: String? }
        let hint = allCases.first { $0.filenameExtension == filenameExtension.lowercased() }
        guard let header = try? JSONDecoder().decode(Header.self, from: data) else { throw Problem.damaged(hint) }
        guard let identifier = header.format else { throw Problem.foreign }
        return try format(identifier)
    }

    private static func format(_ format: String) throws -> Self {
        let families: [(Self, String, Int)] = [
            (.recipe, "planet-journal-traveling-recipe-", 1),
            (.postcard, "planet-journal-traveling-postcard-", 1),
            (.invitation, "planet-journal-traveling-invitation-", 1),
            (.journal, "petit-journal-v", 1),
            (.plan, "petit-play-plan-v", PlayPlanFile.latestVersion),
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
