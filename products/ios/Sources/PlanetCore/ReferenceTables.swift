import Foundation

/// Discover public reference tables and filter their rows on the device.
public struct ReferenceTable: Decodable, Sendable {
    public struct Listing: Decodable, Identifiable, Sendable {
        public let key: String
        private let title, intro: [String: String]?
        public var id: String { key }
        public var name: String { title?["eng"] ?? key }
        public var detail: String { intro?["eng"] ?? "" }
        public func name(language: String) -> String { title?.gameName(language) ?? key }
        public func detail(language: String) -> String { intro?.gameName(language) ?? "" }
        public var source: URL { ReferenceTable.source(key) }

        /// Either language finds a table.
        fileprivate var searchText: String {
            let words = Array((title ?? [:]).values) + Array((intro ?? [:]).values)
            return key + " " + words.joined(separator: " ")
        }
    }

    public struct Field: Identifiable, Sendable {
        public let id, label, value: String
        public var items: [ItemReference] = []
        var translated: String? = nil
        var translatedLabel: String? = nil
        public var displayLabel: String { translatedLabel ?? label }

        /// The published value in the table's language, without catalogue IDs.
        public func displayValue(copy: AdviceLanguage) -> String {
            guard items.isEmpty else {
                return items.map { $0.playerReport(language: $0.language, copy: copy) }.joined(separator: ", ")
            }
            return translated ?? value
        }
    }

    public struct ItemReference: Decodable, Sendable {
        private let name: [String: String]?
        public let ref: String?
        public let qty: Double?

        private enum CodingKeys: CodingKey { case name, ref, itemId, qty }
        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            name = try values.decodeIfPresent([String: String].self, forKey: .name)
            ref = try values.decodeIfPresent(String.self, forKey: .ref) ?? values.decodeIfPresent(String.self, forKey: .itemId)
            qty = try values.decodeIfPresent(Double.self, forKey: .qty)
        }
        fileprivate var language = "eng"
        public var title: String { name?.gameName(language) ?? ref ?? "Unnamed item" }
        var english: String? { name?["eng"] }
        public var report: String {
            let quantity = qty.map { "\($0.formatted(.number.grouping(.never))) × " } ?? ""
            let identity = ref.map { " [\($0)]" } ?? ""
            return quantity + title + identity
        }

        /// Display public names and quantities without showing the catalogue locator.
        public func playerReport(language: String, copy: AdviceLanguage) -> String {
            let quantity = qty.map { $0.formatted(.number.locale(PlayerLanguage.locale)) + " × " } ?? ""
            return quantity + playerName(language: language, copy: copy)
        }

        public func playerName(language: String, copy: AdviceLanguage) -> String {
            name?.gameName(language) ?? copy.core("Unnamed item")
        }
    }

    public struct Match: Identifiable, Sendable {
        public let id, section, sectionTitle: String
        public let fields: [Field]
        var translatedSection: String? = nil
        public var report: String { fields.map { "\($0.label): \($0.value)" }.joined(separator: " · ") }

        public var displaySection: String { translatedSection ?? sectionTitle }

        /// Addresses and source dates are for assistants. The published columns already say when an event runs.
        public var displayFields: [Field] { fields.filter { !ReferenceTable.sourceKeys.contains($0.id) } }

        public var displayName: String? {
            fields.first { $0.id == "name" }.map { $0.translated ?? $0.value }
        }

        /// The row number is a source locator. Stars, dimensions and required quantities are game facts.
        public func vignetteReport(language: String, copy: AdviceLanguage, named: Bool = true) -> String {
            var visible: Set<String> = ["stars", "size", "items", "other", "rules", "attracts", "reward", "neighbor"]
            if named { visible.insert("name") }
            return fields.filter { visible.contains($0.id) }.map { field in
                let label = field.translatedLabel ?? Self.vignetteLabel(field.id, copy: copy)
                let value: String
                if !field.items.isEmpty {
                    value = copy.names(field.items.map { $0.playerReport(language: language, copy: copy) })
                } else if let translated = field.translated {
                    value = translated
                } else if field.id == "size" || field.id == "stars" {
                    value = field.value
                } else {
                    value = copy.core("“%@”", field.value)
                }
                return label + " · " + value
            }.joined(separator: "\n")
        }

        private static func vignetteLabel(_ field: String, copy: AdviceLanguage) -> String {
            switch field {
            case "name": copy.core("Vignette")
            case "stars": copy.core("Stars")
            case "size": copy.core("Setup area")
            case "items": copy.core("Specific items needed")
            case "other": copy.core("Any item of a kind")
            case "rules": copy.core("Placement rules")
            case "attracts": copy.core("Attracts")
            case "reward": copy.core("Reward")
            default: copy.core("Idea from")
            }
        }

        /// Build a draft from a named Vignette row while retaining source and unresolved categories.
        /// A draft the player sees carries its note in their language, without catalogue numbers.
        public func vignetteGoal(readAt: Date, language: String = "eng", copy: AdviceLanguage = .tool) -> PlayGoal? {
            guard let name = fields.first(where: { $0.id == "name" })?.value else { return nil }
            let published = fields.first(where: { $0.id == "items" })?.items ?? []
            var items: [SavedSetup.Item] = []
            var quantities: [String: Int] = [:]
            for reference in published {
                guard let id = reference.ref, RecipeGuide.isGatheringItemID(id),
                      let quantity = reference.qty.flatMap({ Int(exactly: $0) }), quantity > 0 else { return nil }
                let sum = quantities[id, default: 0].addingReportingOverflow(quantity)
                guard !sum.overflow else { return nil }
                quantities[id] = sum.partialValue
            }
            var seen = Set<String>()
            for reference in published {
                guard let id = reference.ref, seen.insert(id).inserted, let quantity = quantities[id] else { continue }
                items.append(.init(reference: reference, quantity: quantity))
            }
            if let flexible = fields.first(where: { $0.id == "other" })?.value {
                for part in flexible.split(separator: ";") {
                    let text = part.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard text.range(of: #"^[^,;/\n]+\s[xX×]\s*[0-9]+$"#, options: .regularExpression) != nil,
                          let count = ScreenshotCount.candidate(text), count.quantity > 0,
                          let label = ScreenshotText.name(text) else { return nil }
                    items.append(.init(requirement: .init(name: label, quantity: count.quantity), selected: nil, requiresChoice: true))
                }
            }
            guard !items.isEmpty else { return nil }
            let setup = SavedSetup(capturedAt: nil, items: items, referenceURL: ReferenceTable.source("vignettes"), referenceReadAt: readAt, referenceName: name)
            guard setup.valid else { return nil }
            var goal = PlayGoal(title: name)
            goal.setup = setup
            if copy.usesLocalizedProse {
                goal.setNote([vignetteReport(language: language, copy: copy, named: false), Self.vignetteGuidance(copy: copy)]
                    .joined(separator: "\n"))
            } else {
                let notes = fields.filter { $0.id != "name" }.map { "\($0.label): \($0.value)" }
                goal.setNote((notes + [Self.vignetteNote]).joined(separator: "\n"))
            }
            return goal
        }

        static func vignetteGuidance(copy: AdviceLanguage) -> String {
            copy.core("Check the current Vignette checklist and confirm flexible items before building.")
        }

        /// The closing sentence in every shipped language. A saved note keeps the language it was written in.
        static let vignetteClosings: Set<String> = Set(Bundle.module.localizations.compactMap { identifier in
            Bundle.module.path(forResource: identifier, ofType: "lproj").flatMap(Bundle.init(path:))?
                .localizedString(forKey: vignetteClosing, value: nil, table: nil)
        })

        private static let vignetteClosing = "Check the current Vignette checklist and confirm flexible items before building."

        static let vignetteNote = "Published reference. Check the actual setup checklist and confirm flexible or unresolved requirements before building."
    }

    public struct VignetteLead: Identifiable, Sendable {
        public let match: Match
        public let name: String
        public let creatures: [CreatureGuide.Creature]
        public var id: String { match.id }
    }

    /// Compare each checklist independently. An unchecked stack contributes no available units.
    public struct VignetteCandidate: Identifiable, Sendable {
        public let match: Match
        public let available, missing, unknown, required: Int
        public let unresolved: Int
        public let flexible: Bool
        public let evidence: [String]
        public let playerEvidence: [String]
        public var id: String { match.id }
        public var name: String { match.fields.first { $0.id == "name" }?.value ?? match.id }
        fileprivate var stars: Int { match.fields.first { $0.id == "stars" }.flatMap { Int($0.value) } ?? 0 }
        public func matchesInterest(_ value: String, field key: String) -> Bool {
            let query = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return match.fields.first { $0.id == key }?.items.contains {
                $0.ref == query || $0.title.caseInsensitiveCompare(query) == .orderedSame || $0.english?.caseInsensitiveCompare(query) == .orderedSame
            } == true
        }
        public var summary: String {
            "\(available) of \(required) exact units counted · \(missing) known short · \(unknown) unchecked" +
                (flexible ? " · Flexible items to confirm" : "") +
                (unresolved > 0 ? " · Requirements unclear" : "")
        }

        public func summary(copy: AdviceLanguage) -> String {
            copy.core("%@ of %@ specific items covered · %@ still needed · %@ to check",
                      copy.number(available), copy.number(required), copy.number(missing), copy.number(unknown)) +
                (flexible ? copy.core(" · Flexible items to confirm") : "") +
                (unresolved > 0 ? copy.core(" · Requirements unclear") : "")
        }
        fileprivate var hasCounts: Bool { required > unknown }
        fileprivate var share: Double { Double(available) / Double(max(1, required)) }
    }

    public func vignetteCandidates(in plan: PlayGoals, query: String = "", copy: AdviceLanguage? = nil) -> [VignetteCandidate] {
        let now = Date.now
        return matches(query: query).compactMap { match -> VignetteCandidate? in
            guard match.section != "decorating-skill", match.fields.contains(where: { $0.id == "name" }) else { return nil }
            let field = match.fields.first { $0.id == "items" }
            let flexible = match.fields.contains { $0.id == "other" }
            guard field != nil || flexible else { return nil }
            var targets: [String: (item: ItemReference, quantity: Int)] = [:]
            var unresolved = field.map { $0.items.isEmpty ? 1 : 0 } ?? 0
            for item in field?.items ?? [] {
                guard let id = item.ref, RecipeGuide.isGatheringItemID(id),
                      let quantity = item.qty.flatMap({ Int(exactly: $0) }), quantity > 0 else {
                    unresolved += 1
                    continue
                }
                let sum = (targets[id]?.quantity ?? 0).addingReportingOverflow(quantity)
                guard !sum.overflow else { return nil }
                targets[id] = (item, sum.partialValue)
            }
            var available = 0, missing = 0, unknown = 0, required = 0
            var evidence: [String] = []
            var playerEvidence: [String] = []
            for (id, target) in targets.sorted(by: { $0.key < $1.key }) {
                let total = required.addingReportingOverflow(target.quantity)
                guard !total.overflow else { return nil }
                required = total.partialValue
                let markets = plan.cropBag.filter { $0.catalogueItemID == id }
                let market = markets.count == 1 ? markets.first?.itemID : nil
                let name = target.item.title
                let count = plan.count(for: RecipeIngredient(id: id, name: name), marketID: market)
                let label = "\(name) [\(id)] · \(target.quantity) required"
                let shown = copy.map {
                    $0.core("%@ · %@ required", target.item.playerName(language: language, copy: $0), $0.number(target.quantity))
                }
                guard let count else {
                    unknown += target.quantity
                    evidence.append(label + " · No exact count saved")
                    if let shown, let copy { playerEvidence.append(shown + " · " + copy.core("No exact count saved")) }
                    continue
                }
                let dated = "\(count.quantity) counted · \(count.sourceLabel) · \(count.observedAt.ISO8601Format())"
                if let warning = plan.countWarning(count, ingredientID: id, ingredientName: name, at: now) {
                    unknown += target.quantity
                    evidence.append(label + " · " + dated + " · " + warning)
                } else {
                    let covered = min(target.quantity, max(0, count.quantity))
                    available += covered
                    missing += target.quantity - covered
                    evidence.append(label + " · " + dated)
                }
                if let shown, let copy {
                    let dated = copy.core("%@ counted · %@ · %@", copy.number(count.quantity), count.sourceLabel(copy: copy), copy.stamp(count.observedAt))
                    let warning = plan.countWarning(count, ingredientID: id, ingredientName: name, at: now, copy: copy)
                    playerEvidence.append(([shown, dated] + (warning.map { [$0] } ?? [])).joined(separator: " · "))
                }
            }
            return VignetteCandidate(match: match, available: available, missing: missing, unknown: unknown,
                                     required: required, unresolved: unresolved, flexible: flexible,
                                     evidence: evidence, playerEvidence: playerEvidence)
        }.sorted { a, b in
            if a.hasCounts != b.hasCounts { return a.hasCounts }
            if (a.unresolved == 0) != (b.unresolved == 0) { return a.unresolved == 0 }
            if a.share != b.share { return a.share > b.share }
            if a.unresolved != b.unresolved { return a.unresolved < b.unresolved }
            if a.unknown != b.unknown { return a.unknown < b.unknown }
            if a.missing != b.missing { return a.missing < b.missing }
            if a.flexible != b.flexible { return !a.flexible }
            if a.stars != b.stars { return a.stars > b.stars }
            if a.name != b.name { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
            return a.id < b.id
        }
    }

    private struct Section: Decodable, Sendable {
        struct Column: Decodable, Sendable {
            let key: String
            let label: [String: String]?
        }
        let id: String
        let title: [String: String]?
        let columns: [Column]
        let rows: [[String: Cell]]
    }

    private enum Cell: Decodable, Sendable {
        case text(String), words([String: String]), number(Double), items([ItemReference]), empty, unrecognized

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if value.decodeNil() { self = .empty }
            else if let string = try? value.decode(String.self) { self = .text(string) }
            else if let flag = try? value.decode(Bool.self) { self = .text(flag ? "Yes" : "No") }
            else if let number = try? value.decode(Double.self) {
                self = .number(number)
            } else if let words = try? value.decode([String: String].self), words["eng"] != nil {
                self = .words(words)
            } else if let items = try? value.decode([ItemReference].self) { self = .items(items) }
            else { self = .unrecognized }
        }

        var report: String? {
            switch self {
            case .text(let text): return text.isEmpty ? nil : text
            case .words(let words): return words["eng"].flatMap { $0.isEmpty ? nil : $0 }
            case .number(let number): return number.formatted(.number.grouping(.never))
            case .items(let items): return items.isEmpty ? nil : items.map(\.report).joined(separator: ", ")
            case .empty: return nil
            case .unrecognized: return "Unrecognized source value"
            }
        }

        var itemReferences: [ItemReference] {
            if case .items(let items) = self { return items }
            return []
        }

        var integer: Int? {
            if case .number(let number) = self { return Int(exactly: number) }
            return nil
        }
    }

    private let title, intro: [String: String]?
    private enum CodingKeys: CodingKey { case title, intro, sections }
    fileprivate var language = "eng"
    fileprivate var canonicalItems = false
    var savedAt: Date?
    private let sections: [Section]
    public var name: String { title?["eng"] ?? "Reference table" }
    public var detail: String { intro?["eng"] ?? "" }
    public var displayDetail: String { intro?.gameName(language) ?? "" }
    public var sectionIDs: [String] { sections.map(\.id) }

    public func displaySection(_ id: String) -> String {
        sections.first { $0.id == id }?.title?.gameName(language) ?? id.replacingOccurrences(of: "-", with: " ").capitalized
    }

    /// Row values outside the published columns.
    fileprivate static let sourceKeys = ["start", "end", "href", "id", "untilClaimed"]

    public func matches(query: String = "", section: String? = nil) -> [Match] {
        sections.filter { section == nil || $0.id == section }.flatMap { group in
            group.rows.enumerated().compactMap { index, row in
                var fields = group.columns.filter { $0.key != "quip" }.compactMap { column -> Field? in
                    guard let cell = row[column.key], let value = cell.report else { return nil }
                    let items = cell.itemReferences.map { item in
                        var localized = item
                        localized.language = canonicalItems ? "eng" : language
                        return localized
                    }
                    let display = items.isEmpty ? value : items.map(\.report).joined(separator: ", ")
                    var field = Field(id: column.key, label: column.label?["eng"] ?? column.key, value: display, items: items)
                    if case .words(let words) = cell { field.translated = words[language] }
                    field.translatedLabel = column.label?[language]
                    return field
                }
                for key in Self.sourceKeys where !fields.contains(where: { $0.id == key }) {
                    if let value = row[key]?.report { fields.append(Field(id: key, label: key.capitalized, value: value)) }
                }
                guard !fields.isEmpty, fields.contains(where: { field in
                    Self.contains(query, in: "\(field.id) \(field.label) \(field.value)")
                        || field.items.contains { Self.contains(query, in: $0.english ?? "") }
                        || (field.translated.map { Self.contains(query, in: $0) } ?? false)
                }) else { return nil }
                return Match(id: "\(group.id)-\(index)", section: group.id, sectionTitle: group.title?["eng"] ?? group.id,
                             fields: fields, translatedSection: group.title?[language])
            }
        }
    }

    /// Resolve published Vignette names and attractions locally. Nil IDs select all published attractions.
    func vignetteAttractions(for ids: Set<String>?, localizedNames: Bool = false)
        -> [(match: Match, name: String, creatures: [ItemReference])] {
        matches().compactMap { match in
            guard let name = match.fields.first(where: { $0.id == "name" }),
                  let attractions = match.fields.first(where: { $0.id == "attracts" })?.items else { return nil }
            let matching = attractions.filter { item in
                guard let ref = item.ref else { return false }
                return ids?.contains(ref) ?? true
            }
            let title = localizedNames ? name.translated ?? name.value : name.value
            return matching.isEmpty ? nil : (match, title, matching)
        }
    }

    /// Join published attractions to already matched catalogue IDs, never the player's names or notes.
    public func vignetteLeads(for targets: [CreatureGuide.Creature]) -> [VignetteLead] {
        let leads = vignetteAttractions(for: Set(targets.map(\.id))).map { entry in
            let ids = Set(entry.creatures.compactMap(\.ref))
            return VignetteLead(match: entry.match, name: entry.name, creatures: targets.filter { ids.contains($0.id) })
        }
        return leads.sorted {
            if $0.creatures.count != $1.creatures.count { return $0.creatures.count > $1.creatures.count }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    public static func filter(_ listings: [Listing], query: String) -> [Listing] {
        listings.filter { contains(query, in: $0.searchText) }
    }

    private static func contains(_ query: String, in value: String) -> Bool {
        query.split(whereSeparator: \.isWhitespace).allSatisfy { value.localizedStandardContains(String($0)) }
    }

    public static func source(_ key: String) -> URL {
        URL(string: "https://miracleparade.com/data")!.appendingPathComponent(key)
    }

    public static func validKey(_ key: String) -> Bool {
        key.range(of: #"^[a-z0-9][a-z0-9-]{0,119}$"#, options: .regularExpression) != nil
    }

    /// Saved goals identify a Vignette by its original title. Only an unambiguous title can be renamed for display.
    public var vignetteDisplayNames: [String: String] {
        let names = matches().filter { $0.section != "decorating-skill" }.compactMap { row -> (String, String)? in
            guard let field = row.fields.first(where: { $0.id == "name" }) else { return nil }
            return (field.value, field.translated ?? field.value)
        }
        return Dictionary(grouping: names, by: { $0.0 }).compactMapValues { entries in
            let translations = Set(entries.map { $0.1 })
            return translations.count == 1 ? translations.first : nil
        }
    }

    /// Requirements for the next listed Bond step, joined by exact public Neighbor ID.
    func nextBondMemos(neighborID: String, after level: Int) -> [String] {
        guard level < Int.max else { return [] }
        var seen = Set<String>()
        return sections.filter { $0.id == "bond-memos" }.flatMap(\.rows).compactMap { row in
            guard row["level"]?.integer == level + 1,
                  row["neighbor"]?.itemReferences.contains(where: { $0.ref == neighborID }) == true,
                  let memo = row["memo"]?.report, !memo.isEmpty, seen.insert(memo).inserted else { return nil }
            return memo
        }
    }

    /// An exact public shop offer. Availability on a particular planet remains unknown.
    enum FurnitureShop: Equatable, Sendable {
        case giftarium, glenn

        var dataset: String { self == .giftarium ? "neighbor-services" : "shops" }
        var section: String { self == .giftarium ? "giftarium" : "glenn-offers" }
    }

    struct FurnitureOffer: Sendable {
        let unitPrice: Int
        let limit: Int?
        let level: Int?
    }

    func furnitureOffers(at shop: FurnitureShop, ids: Set<String>) -> [String: FurnitureOffer] {
        var offers: [String: FurnitureOffer] = [:]
        var duplicates = Set<String>()
        for section in sections where section.id == shop.section {
            for row in section.rows {
                guard let items = row["item"]?.itemReferences, items.count == 1,
                      let id = items.first?.ref, ids.contains(id) else { continue }
                if offers[id] != nil { duplicates.insert(id) }
                let unitPrice: Int
                switch shop {
                case .giftarium:
                    guard let price = row["price"]?.itemReferences, price.count == 1,
                          let entry = price.first, entry.title == "Omni-Voucher",
                          let value = entry.qty.flatMap({ Int(exactly: $0) }), value > 0 else { continue }
                    unitPrice = value
                case .glenn:
                    guard row["currency"]?.report == "Dough",
                          let value = row["price"]?.integer, value > 0 else { continue }
                    unitPrice = value
                }
                offers[id] = .init(unitPrice: unitPrice, limit: row["limit"]?.integer, level: row["level"]?.integer)
            }
        }
        return offers.filter { !duplicates.contains($0.key) }
    }
}

extension CatalogueReader {
    public func referenceTables(language: String = "eng") async throws -> [ReferenceTable.Listing] {
        let listings = try await read([ReferenceTable.Listing].self, path: "datasets", route: "datasets", params: [], language: language)
        guard listings.allSatisfy({ ReferenceTable.validKey($0.key) }) else { throw Failure.unavailable }
        return listings
    }

    public func referenceTable(_ key: String, language: String = "eng", canonicalItems: Bool = false) async throws -> ReferenceTable {
        guard ReferenceTable.validKey(key) else { throw Failure.invalidSlug }
        let result = try await wholeTable(ReferenceTable.self, path: "datasets/" + key, route: "datasets",
                                          language: language)
        var table = result.table
        table.savedAt = result.savedAt
        table.language = language
        table.canonicalItems = canonicalItems
        return table
    }
}
