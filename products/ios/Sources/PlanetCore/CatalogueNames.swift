import Foundation

/// The result of matching displayed names with the public catalogue index on this device.
public struct NameMatching: Sendable {
    /// The index fields that help a player tell similar entries apart.
    public struct Entry: Sendable, Equatable {
        public let id, name: String
        public let alt, kind, slug, catalogueNumber: String?

        /// One line with the exact ID a later save or search needs.
        public var line: String {
            ([name, kind, "catalogue ID \(id)"] + [slug.map { "slug \($0)" }, catalogueNumber.map { "no. \($0)" }])
                .compactMap { $0 }.joined(separator: " · ")
        }
    }

    public struct Open: Sendable, Equatable {
        public enum Reason: String, Sendable { case ambiguous, noExactMatch = "no exact match" }
        public let name: String
        public let reason: Reason
        public let candidates: [Entry]
    }

    /// Each transcribed label that has exactly one exact entry, keyed by the label as the player gave it.
    public let matched: [String: Entry]
    public let unresolved: [Open]
}

/// A public index row. Only the identity and name are required, so a new optional field cannot break matching.
struct IndexName: Decodable, Sendable {
    let id: String
    let name, alt, kind, slug, catalogueNumber, icon: String?
    var isEnglishFallback = false
    var displayName: String? {
        guard let title = name?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
        return title
    }
    private enum CodingKeys: String, CodingKey { case id, name, alt, kind, slug, catalogNo, icon }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(String.self, forKey: .id)
        name = try? fields.decodeIfPresent(String.self, forKey: .name)
        icon = try? fields.decodeIfPresent(String.self, forKey: .icon)
        alt = try? fields.decodeIfPresent(String.self, forKey: .alt)
        kind = try? fields.decodeIfPresent(String.self, forKey: .kind)
        slug = try? fields.decodeIfPresent(String.self, forKey: .slug)
        if let text = try? fields.decodeIfPresent(String.self, forKey: .catalogNo) {
            catalogueNumber = text
        } else {
            catalogueNumber = (try? fields.decodeIfPresent(Int.self, forKey: .catalogNo)).map(String.init)
        }
    }
}

/// "Bridge" is part of "Teak Garden Bridge", and "Strawberrys" extends "Strawberry". Both are already name keys.
private func isClose(_ said: String, to name: String) -> Bool {
    let words = said.split(whereSeparator: \.isWhitespace)
    return (said.count > 2 && words.allSatisfy { name.contains($0) }) || (name.count > 3 && said.hasPrefix(name))
}

/// A public catalogue payload kept as published, so a detail answer carries every field the entry lists.
private enum PublishedValue: Codable, Sendable {
    case null
    case flag(Bool)
    case integer(Int)
    case number(Double)
    case text(String)
    case list([PublishedValue])
    case fields([String: PublishedValue])

    init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        if single.decodeNil() { self = .null }
        else if let value = try? single.decode(Bool.self) { self = .flag(value) }
        else if let value = try? single.decode(Int.self) { self = .integer(value) }
        else if let value = try? single.decode(Double.self) { self = .number(value) }
        else if let value = try? single.decode(String.self) { self = .text(value) }
        else if let value = try? single.decode([PublishedValue].self) { self = .list(value) }
        else { self = .fields(try single.decode([String: PublishedValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var single = encoder.singleValueContainer()
        switch self {
        case .null: try single.encodeNil()
        case .flag(let value): try single.encode(value)
        case .integer(let value): try single.encode(value)
        case .number(let value): try single.encode(value)
        case .text(let value): try single.encode(value)
        case .list(let value): try single.encode(value)
        case .fields(let value): try single.encode(value)
        }
    }
}

extension CatalogueReader {
    /// Each index has one display name per entry. Join by ID so an English spelling and its
    /// translation identify the same stack, while a collision across languages stays open.
    func nameIndex(language: String, publicGuide: Bool = false) async throws -> [(row: IndexName, english: IndexName?)] {
        if publicGuide { return try await publicNameReading(language: language).rows }
        let rows = try await read([IndexName].self, path: "search-index", route: "search-index",
                                  params: [.init(name: "lang", value: language)], language: language)
        guard !rows.isEmpty else { throw Failure.unavailable }
        if language == "eng" { return rows.map { ($0, nil) } }
        let english = try await read([IndexName].self, path: "search-index", route: "search-index",
                                     params: [.init(name: "lang", value: "eng")])
        guard !english.isEmpty else { throw Failure.unavailable }
        return joinedIndex(rows, english: english)
    }

    /// Require both selected indexes, and carry the oldest saved reading if either came from cache.
    func publicNameReading(language: String) async throws -> (rows: [(row: IndexName, english: IndexName?)], readAt: Date) {
        let local = try await wholeTable([IndexName].self, path: "search-index", route: "search-index", language: language)
        guard !local.table.isEmpty else { throw Failure.unavailable }
        if language == "eng" { return (local.table.map { ($0, nil) }, local.savedAt ?? .now) }
        let english = try await wholeTable([IndexName].self, path: "search-index", route: "search-index")
        guard !english.table.isEmpty else { throw Failure.unavailable }
        let readAt = [local.savedAt, english.savedAt].compactMap { $0 }.min() ?? .now
        return (joinedIndex(local.table, english: english.table), readAt)
    }

    private func joinedIndex(_ rows: [IndexName], english: [IndexName]) -> [(row: IndexName, english: IndexName?)] {
        var byID = Dictionary(english.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let joined = rows.map { ($0, byID.removeValue(forKey: $0.id)) }
        return joined + byID.values.sorted { $0.id < $1.id }.map { row in
            var fallback = row
            fallback.isEnglishFallback = true
            return (fallback, nil)
        }
    }

    /// Keep a public display index beside the journal, independent of URLCache eviction.
    /// No player data or search terms enter this file.
    public func savedNames(_ language: GameLanguage) -> GameNames? {
        if let index = displayIndexes[language] { return index }
        guard let file = nameDirectory?.appendingPathComponent(language.rawValue + ".json"),
              let data = try? Data(contentsOf: file), let index = try? JSONDecoder().decode(GameNames.self, from: data),
              index.language == language, !index.isEmpty else { return nil }
        displayIndexes[language] = index
        return index
    }

    private func remember(_ index: GameNames) {
        guard !index.isEmpty else { return }
        displayIndexes[index.language] = index
        guard var directory = nameDirectory else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
            let file = directory.appendingPathComponent(index.code + ".json")
            try JSONEncoder().encode(index).write(to: file, options: .atomic)
        } catch {
            // The current visit can still use the in-memory index.
        }
    }

    /// Reuse the active display index for saved reports. An untouched English install needs
    /// no request. A deliberate switch back to English can relabel entries saved in another language.
    public func displayNames(_ language: GameLanguage = .selected) async -> GameNames {
        if let saved = savedNames(language) { return saved }
        guard language != .eng || GameLanguage.isChosen else { return GameNames() }
        return (try? await gameNames(language)) ?? GameNames(language: language)
    }

    /// Read whole public indexes, never the player's bag or search terms. An offline language
    /// switch can still use the independently cached English index.
    public func gameNames(_ language: GameLanguage) async throws -> GameNames {
        #if targetEnvironment(simulator)
        let environment = ProcessInfo.processInfo.environment
        if let fixture = environment["JOURNAL_TEST_GAME_NAMES"], environment["JOURNAL_TEST_PLAY_PLAN"] != nil {
            if let table = try? JSONDecoder().decode([String: [IndexName]].self, from: Data(fixture.utf8)),
               let rows = table[language.rawValue], let english = table["eng"] {
                let byID = Dictionary(english.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                let index = GameNames(language: language, rows: rows.map { ($0, byID[$0.id]) })
                remember(index)
                return index
            }
            guard let saved = savedNames(language) else { throw Failure.unavailable }
            return saved
        }
        #endif
        do {
            let rows = try await nameIndex(language: language.rawValue, publicGuide: true)
            try Task.checkCancellation()
            let index = GameNames(language: language, rows: rows)
            remember(index)
            return index
        } catch {
            try Task.checkCancellation()
            if let saved = savedNames(language) { return saved }
            guard language != .eng else { throw error }
            if let english = savedNames(.eng) { return english.forLanguage(language) }
            let rows = try await nameIndex(language: "eng", publicGuide: true)
            return GameNames(language: .eng, rows: rows).forLanguage(language)
        }
    }

    /// Sprout's general search can return partial titles, but exact matches come first.
    public func searchNames(_ query: String, language: String, limit: Int) async throws -> [NameMatching.Entry] {
        let key = RecipeGuide.catalogueNameKey(query)
        guard !key.isEmpty, (1...Self.searchLimit).contains(limit) else { throw Failure.invalidQuery }
        let rows = try await nameIndex(language: language)
        var exact: [NameMatching.Entry] = []
        var partial: [NameMatching.Entry] = []
        var seen = Set<String>()
        for (row, english) in rows {
            guard let name = row.displayName ?? english?.displayName else { continue }
            let keys = [name, row.alt, english?.name, english?.alt].compactMap { $0 }.map(RecipeGuide.catalogueNameKey)
            guard keys.contains(where: { $0.contains(key) }), seen.insert(row.id).inserted else { continue }
            let entry = NameMatching.Entry(id: row.id, name: name, alt: row.alt, kind: row.kind ?? english?.kind,
                                           slug: row.slug ?? english?.slug, catalogueNumber: row.catalogueNumber)
            if keys.contains(key) { exact.append(entry) } else { partial.append(entry) }
        }
        // Never let a page limit hide an exact collision.
        return exact.count > limit ? exact : Array((exact + partial).prefix(limit))
    }

    /// Match names the player read off a screen. The names stay on the device: only the whole public index is requested.
    /// Matching ignores letter case and typographic apostrophes. A name with no single exact entry stays unresolved.
    /// With `close`, a name without any exact entry lists up to that many names it is part of, or that it extends.
    public func matchNames(_ names: [String], kind: String? = nil, inventoryOnly: Bool = false,
                           language: String = "eng", close: Int = 0) async throws -> NameMatching {
        guard !names.isEmpty else { throw Failure.invalidQuery }
        let rows = try await nameIndex(language: language)
        return try matchNames(names, in: rows, kind: kind, inventoryOnly: inventoryOnly, close: close)
    }

    /// Gift searches can use dated copies of the same whole indexes as a live lookup.
    func giftNames(_ names: [String], language: String, close: Int) async throws -> (matches: NameMatching, savedAt: Date?) {
        let english = try await wholeTable([IndexName].self, path: "search-index", route: "search-index")
        guard !english.table.isEmpty else { throw Failure.unavailable }
        var rows = english.table.map { (row: $0, english: Optional<IndexName>.none) }
        var dates = [english.savedAt]
        if language != "eng" {
            do {
                let index = try await wholeTable([IndexName].self, path: "search-index", route: "search-index", language: language)
                guard !index.table.isEmpty else { throw Failure.unavailable }
                rows = joinedIndex(index.table, english: english.table)
                dates.append(index.savedAt)
            } catch {
                try Task.checkCancellation()
                // A saved English index can still identify an English name while offline.
                guard english.savedAt != nil else { throw error }
            }
        }
        return (try matchNames(names, in: rows, kind: nil, inventoryOnly: true, close: close), dates.compactMap { $0 }.min())
    }

    func matchNames(_ names: [String], in rows: [(row: IndexName, english: IndexName?)],
                            kind: String?, inventoryOnly: Bool, close: Int) throws -> NameMatching {
        var labels: [String] = []
        for name in names where !labels.contains(name) { labels.append(name) }
        let wanted = Set(labels.map(RecipeGuide.catalogueNameKey))
        let labelKeys = labels.map { ($0, RecipeGuide.catalogueNameKey($0)) }
        var options: [String: [NameMatching.Entry]] = [:]
        var near: [String: [NameMatching.Entry]] = [:]
        for (row, english) in rows {
            if let kind, (row.kind ?? english?.kind) != kind { continue }
            if inventoryOnly && !RecipeGuide.isPublicItemID(row.id) { continue }
            guard let name = [row.name, english?.name].compactMap({ $0 }).first(where: {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }) else {
                throw Failure.unavailable
            }
            let keys = Set([name, row.alt, english?.name, english?.alt].compactMap { $0 }.map(RecipeGuide.catalogueNameKey)).intersection(wanted)
            let entry = NameMatching.Entry(id: row.id, name: name, alt: row.alt, kind: row.kind ?? english?.kind, slug: row.slug ?? english?.slug,
                                           catalogueNumber: row.catalogueNumber ?? english?.catalogueNumber)
            for key in keys where options[key]?.contains(where: { $0.id == row.id }) != true {
                options[key, default: []].append(entry)
            }
            if close > 0 {
                let nameKeys = [name, english?.name].compactMap { $0 }.map(RecipeGuide.catalogueNameKey)
                for (label, said) in labelKeys where nameKeys.contains(where: { isClose(said, to: $0) }) { near[label, default: []].append(entry) }
            }
        }
        var matched: [String: NameMatching.Entry] = [:]
        var unresolved: [NameMatching.Open] = []
        for label in labels {
            let found = options[RecipeGuide.catalogueNameKey(label)] ?? []
            if found.count == 1, let only = found.first {
                matched[label] = only
            } else {
                let nearest = (near[label] ?? []).sorted { ($0.name.count, $0.name) < ($1.name.count, $1.name) }.prefix(close)
                unresolved.append(.init(name: label, reason: found.isEmpty ? .noExactMatch : .ambiguous,
                                        candidates: found.isEmpty ? Array(nearest) : found))
            }
        }
        return NameMatching(matched: matched, unresolved: unresolved)
    }

    /// One public entry as the catalogue publishes it. The kind and slug must come from a catalogue search.
    public func entryDetail(kind: String, slug: String) async throws -> String? {
        try await entryDetail(kind: kind, slug: slug, showPlayer: false)?.text
    }

    public func entryDetail(kind: String, slug: String, showPlayer: Bool) async throws
        -> (text: String, display: String?)? {
        let segment = #"^[a-z0-9][a-z0-9-]{0,119}\z"#
        guard kind.range(of: segment, options: .regularExpression) != nil,
              slug.range(of: segment, options: .regularExpression) != nil else { throw Failure.invalidSlug }
        var entry: PublishedValue
        do {
            entry = try await read(PublishedValue.self, path: "\(kind)/\(slug)", route: "entry", params: [])
        } catch Failure.missing {
            return nil
        }
        // Furniture buyPrice has no currency and can disagree with the shop table.
        if kind == "furniture", case .fields(var fields) = entry {
            fields.removeValue(forKey: "buyPrice")
            entry = .fields(fields)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let text = String(decoding: try encoder.encode(entry), as: UTF8.self)
        let display = showPlayer ? PlayerPassage.render { copy in
            var lines = [copy.core("Catalogue entry · Miracle Parade")]
            if case .fields(let fields) = entry {
                let language = GameLanguage.selected.rawValue
                if let title = fields["name"]?.publishedText(language: language) ?? fields["title"]?.publishedText(language: language) {
                    lines.append(title)
                }
                if let details = fields["description"]?.publishedText(language: language) {
                    lines.append(copy.core("Published description:") + "\n" + details)
                }
                if let price = fields["sellPrice"]?.displayPrice {
                    let unit = GameMoney.name("Dough", language: language)
                    lines.append(copy.core("Reference sell price: %@ %@", price, unit))
                }
            }
            lines += [copy.core("Full catalogue record (original fields):") + "\n" + text,
                      copy.core("Listed sell prices are reference prices. Check the current offer in game.")]
            return lines.joined(separator: "\n\n")
        } : nil
        return (text, display)
    }
}

private extension PublishedValue {
    func publishedText(language: String) -> String? {
        switch self {
        case .text(let value): value
        case .fields(let values): (values[language] ?? values["eng"])?.publishedText(language: language)
        default: nil
        }
    }

    var displayPrice: String? {
        switch self {
        case .integer(let value) where value >= 0: String(value)
        case .number(let value) where value.isFinite && value >= 0: String(value)
        case .fields(let values): values["value"]?.displayPrice
        default: nil
        }
    }
}
