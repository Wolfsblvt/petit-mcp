import Foundation

/// Public items grouped by the ingredient groups a recipe card names.
///
/// A recipe card shows at most six example ingredients for a slot and states how many items really fit. The crop,
/// forage and creature tables mark each member's group, so the whole list can be rebuilt on the phone. Nothing about
/// the player's bag is sent anywhere. A slot is complete only when the rebuilt list agrees with the card's own total.
struct IngredientTables: Sendable {
    struct Member: Sendable {
        let id: String
        let name: String
        /// Plants record the grade they cook at. Creatures record it as their star rarity.
        let grade: Int?
        let price: Double?
    }

    /// A graded slot accepts only items cooked at that grade. The tables carry the same numeric grade.
    static let grades = ["rare": 2, "stellar": 3]

    private(set) var members: [String: [Member]] = [:]
    private(set) var creatureGroup: [String: String] = [:]

    struct LocalText: Decodable, Sendable {
        let names: [String: String]
        init(names: [String: String]) { self.names = names }
        var eng: String? { names["eng"] }
        func localized(_ language: String) -> String? { names.gameName(language) }
        init(from decoder: Decoder) throws {
            let value = try CatalogueValue(from: decoder)
            names = value.object?.compactMapValues(\.string) ?? value.string.map { ["eng": $0] } ?? [:]
        }
    }
    struct ClassRef: Decodable, Sendable { let key: String?; let name: LocalText? }

    /// One crop, forage or creature row. Every field is optional so one odd row never hides the table.
    struct Row: Decodable, Sendable {
        let id: String?
        let name: LocalText?
        let countsAs: [ClassRef]?
        let classKey: String?
        let creatureClass: LocalText?
        let cookingGrade: Int?
        let rarity: Int?
        let price: Double?
        let extra: [Fact]

        struct Fact: Decodable, Sendable { let label, value: LocalText? }
        enum CodingKeys: String, CodingKey { case id, name, countsAs, classKey, cookingGrade, rarity, creatureClass, sellPrice, extra }
        private struct Value: Decodable, Sendable { let value: Int? }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            id = try? fields.decode(String.self, forKey: .id)
            name = try? fields.decode(LocalText.self, forKey: .name)
            countsAs = try? fields.decode([ClassRef].self, forKey: .countsAs)
            classKey = try? fields.decode(String.self, forKey: .classKey)
            creatureClass = try? fields.decode(LocalText.self, forKey: .creatureClass)
            cookingGrade = try? fields.decode(Int.self, forKey: .cookingGrade)
            let sellPrice = try? fields.decode(CatalogueValue.self, forKey: .sellPrice)
            price = sellPrice?.listedPrice ?? sellPrice?["game"]?.listedPrice
            rarity = (try? fields.decode(Int.self, forKey: .rarity)) ?? (try? fields.decode(Value.self, forKey: .rarity))?.value
            extra = (try? fields.decode([Fact].self, forKey: .extra)) ?? []
        }
    }

    enum Table: String, CaseIterable {
        case crop, forage, critter
    }

    static func rows(using reader: CatalogueReader, table: Table, language: String = "eng") async throws -> [Row] {
        try await reader.read([Row].self, path: table.rawValue, route: table.rawValue + "-list", params: [], language: language, publicGuide: true)
    }

    /// Read the public tables, or return nil when one cannot be read so the examples stay the whole answer.
    static func read(using reader: CatalogueReader, creatures: Bool, language: String = "eng") async throws -> IngredientTables? {
        var tables = IngredientTables()
        for table in Table.allCases where creatures || table != .critter {
            let rows: [Row]
            do {
                rows = try await Self.rows(using: reader, table: table, language: language)
            } catch {
                try Task.checkCancellation()
                return nil
            }
            tables.add(rows, from: table, language: language)
        }
        return tables
    }

    /// Build the index from decoded public rows. Used by `read` and by tests with synthetic rows.
    mutating func add(_ rows: [Row], from table: Table, language: String) {
        for row in rows {
            guard let id = row.id, !id.isEmpty else { continue }
            let keys: [String]
            if table == .critter {
                keys = row.classKey.map { [$0] } ?? []
                if let key = keys.first { creatureGroup[id] = key }
            } else {
                keys = (row.countsAs ?? []).compactMap(\.key)
            }
            let member = Member(id: id, name: row.name?.localized(language) ?? id, grade: table == .critter ? row.rarity : row.cookingGrade, price: row.price)
            for key in keys { members[key, default: []].append(member) }
        }
    }

    /// A mixed group such as Fish is the union of the creature groups its examples belong to.
    func keys(classKey: String?, exampleIDs: [String]) -> Set<String> {
        var keys = classKey.map { Set([$0]) } ?? []
        for id in exampleIDs { if let key = creatureGroup[id] { keys.insert(key) } }
        return keys
    }
}
