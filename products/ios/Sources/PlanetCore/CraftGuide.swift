import Foundation

/// Compare each furniture design with the same bag. No stack is spent or written back.
public enum CraftGuide {
    public struct Question: Sendable {
        public var language = "eng"
        public var item: String?
        public var place: String?
        public var crafts = 1
        public var limit = 5
        public var offset = 0
        public var said: [(name: String, quantity: Int?)] = []
        public init() {}
    }

    /// One material a design needs, compared with the bag for this check.
    public struct MaterialRow: Sendable, Identifiable {
        public let id, name: String
        public let need: Int
        /// Nil while the count is open.
        public let have, missing: Int?
        /// An amount the player gave that may belong to this material, and the crafts it would cover.
        public let ifConfirmed, ifConfirmedCrafts: Int?
        /// Where the count comes from: this check, or a dated saved count.
        public let evidence: String
        /// Where the catalogue says to find it, when the bag falls short. Empty when it lists nothing.
        public let whereToFind: [String]?

        var line: String {
            var line = "\(name) [\(id)] · need \(need)"
            if let have, let missing {
                line += " · have \(have) · missing \(missing)"
            } else {
                line += " · count and shortfall open"
                if let ifConfirmed, let ifConfirmedCrafts {
                    line += " · if confirmed, \(ifConfirmed) would cover \(ifConfirmedCrafts) crafts of this stack"
                }
            }
            if !evidence.isEmpty { line += " · " + evidence }
            if let whereToFind { line += " · where: " + (whereToFind.isEmpty ? "unknown" : whereToFind.joined(separator: ", ")) }
            return line
        }
    }

    /// One furniture design with every material it needs from the same bag.
    public struct DesignRow: Sendable, Identifiable {
        public let id, name, place: String
        public let outputPerCraft: Int?
        /// How the catalogue says the Inspo Card is unlocked.
        public let unlocks: [String]
        public let materials: [MaterialRow]
        /// False when the recipe card lists a material this check cannot read.
        public let complete: Bool
        /// Crafts the counted stacks cover. Nil while a count is open.
        public let maximum: Int?
        public let covered: Bool

        var lines: [String] {
            var lines = ["\(name) [\(id)] · \(place)" + (outputPerCraft.map { " · \($0) per craft" } ?? ""),
                         "Inspo Card · " + (unlocks.isEmpty ? "unlock unknown" : unlocks.joined(separator: " · "))]
            guard complete else { return lines + ["Incomplete recipe · check the card in game."] }
            lines += materials.map(\.line)
            lines.append(maximum.map { "Maximum from these counts: \($0) crafts" } ?? "Maximum crafts open")
            return lines
        }
    }

    /// One crafting answer as rows. The crafting screen draws them and Sprout says `text`.
    public struct Answer: Sendable {
        /// What was compared: crafts per design and the counts given for this check.
        public let notes: [String]
        /// Material names that matched nothing or several stacks.
        public let confirm: [String]
        /// Set when a saved copy of a table answered instead of the source.
        public let notice: String?
        /// Asked instead of an answer when several pieces share the name.
        public let question: String?
        public let covered, toCheck: [DesignRow]
        public let coveredCount, toCheckCount: Int
        public let nextOffset: Int?

        public var text: String {
            if let question { return question }
            var lines = notes + confirm
            if let notice { lines.append(notice) }
            lines.append("Covered · \(coveredCount)")
            lines += covered.flatMap(\.lines)
            lines.append("To check · \(toCheckCount)")
            lines += toCheck.flatMap(\.lines)
            if coveredCount == 0 && toCheckCount == 0 { lines.append("No matching designs. Try a name or count a material first.") }
            if let nextOffset { lines.append("next_offset: \(nextOffset)") }
            return lines.joined(separator: "\n")
        }
    }

    private struct Design {
        let card: CatalogueValue
        let name, id, place: String
        let match: Int
        let needs: [String: Int]

        /// Repeated lines draw from one stack. A partial card can't establish a fit.
        static func requirements(_ card: CatalogueValue, crafts: Int) -> [String: Int] {
            var amounts: [String: Int] = [:]
            for line in card["materials"]?.array ?? [] {
                guard let id = line["item"]?["id"]?.string, RecipeGuide.isGatheringItemID(id),
                      let amount = line["qty"]?.whole, amount > 0 else { return [:] }
                let sum = amounts[id, default: 0].addingReportingOverflow(amount)
                guard !sum.overflow, sum.partialValue <= Int.max / crafts else { return [:] }
                amounts[id] = sum.partialValue
            }
            return amounts
        }

        static func match(_ question: Question, card: CatalogueValue, piece: FurniturePiece?, name: String) -> Int {
            guard let item = question.item else { return 1 }
            let key = RecipeGuide.catalogueNameKey(item)
            let names = [name, piece?.name, piece?.english, card["name"]?.localized(question.language), card["name"]?.label,
                         card["slug"]?.string, card["id"]?.string, card["output"]?["id"]?.string]
                .compactMap { $0 }.map(RecipeGuide.catalogueNameKey)
            if names.contains(key) { return 3 }
            let terms = [key] + (question.language == "eng" ? GiftFinder.singularForms(key) : [])
            if terms.contains(where: { term in names.contains { $0.contains(term) } }) { return 2 }
            let kinds = [piece?.kind ?? ""] + card.facts(["Type"], language: question.language)
            return kinds.contains { kind in
                let normalized = RecipeGuide.catalogueNameKey(kind)
                return terms.contains { normalized.contains($0) }
            } ? 1 : 0
        }
    }

    private struct Stack {
        let name: String
        var quantity: Int?
        var evidence = ""
        var conditional: Int?
        var relevant = false
        /// What the player called it. Two kinds of wood still answer to one mention.
        var mention: String?
    }

    private static func stock(_ rows: [String: CatalogueValue], question: Question, plan: PlayGoals?,
                              notes: inout [String]) -> [String: Stack] {
        let keys = rows.keys.sorted()
        var stacks: [String: Stack] = [:]
        var aliases: [String: Set<String>] = [:]
        for id in keys {
            let name = rows[id]?["name"]?.localized(question.language) ?? id
            let english = rows[id]?["name"]?.label ?? name
            aliases[id] = Set([id, name, english].map(RecipeGuide.catalogueNameKey))
            var stack = Stack(name: name)
            if let plan, let count = plan.count(for: .init(id: id, name: name), marketID: nil) {
                let warning = plan.countWarning(count, ingredientID: id, ingredientName: english)
                stack.evidence = "\(count.quantity) saved · \(count.observedAt.ISO8601Format())"
                if let warning { stack.evidence += " · " + warning }
                else { stack.quantity = count.quantity }
                stack.relevant = count.quantity > 0 || warning != nil
            }
            stacks[id] = stack
        }
        var spoken: [String: Set<Int?>] = [:]
        var possible: [String: [(name: String, quantity: Int?)]] = [:]
        for reading in question.said {
            let key = RecipeGuide.catalogueNameKey(reading.name)
            var matches = keys.filter { aliases[$0]?.contains(key) == true }
            if matches.isEmpty {
                let forms = GiftFinder.singularForms(key)
                matches = keys.filter { aliases[$0]?.isDisjoint(with: forms) == false }
            }
            if matches.count == 1, let id = matches.first {
                spoken[id, default: []].insert(reading.quantity)
                continue
            }
            if matches.isEmpty {
                matches = keys.filter { aliases[$0]?.contains(where: { $0.contains(key) }) == true }
            }
            let choices = matches.compactMap { id in stacks[id].map { "\($0.name) [\(id)]" } }
            let amount = reading.quantity.map(String.init) ?? "some"
            notes.append("Confirm \(reading.name) (\(amount)) · " +
                         (choices.isEmpty ? "No matching material." : choices.joined(separator: ", ")))
            for id in matches { possible[id, default: []].append(reading) }
        }
        for id in keys {
            guard var stack = stacks[id] else { continue }
            if let amounts = spoken[id] {
                stack.quantity = amounts.count == 1 ? (amounts.first ?? nil) : nil
                stack.evidence = amounts.count == 1 ? "your report for this check" : "conflicting counts · please confirm"
                stack.relevant = true
                if stack.quantity != 0 { stack.mention = id }
            } else if let candidates = possible[id] {
                stack.quantity = nil
                stack.evidence = "confirm the material"
                stack.relevant = true
                if candidates.count == 1 { stack.conditional = candidates[0].quantity }
                if stack.conditional != 0 { stack.mention = stack.conditional == nil ? "" : candidates[0].name }
            }
            stacks[id] = stack
        }
        return stacks
    }

    private struct Comparison {
        let design: Design
        var materials: [MaterialRow] = []
        var output: Int?
        var unlocks: [String] = []
        var gaps = 0, unchecked = 0, open = 0
        /// "Some stone" may be enough. An amount that falls short, or a material nobody mentioned, isn't.
        var lacking = 0
        /// "Wood and stone" is a wish to use both.
        var mentions: Set<String> = []
        var shortage: Decimal = 0
        var conditional = false
        var maximum = Int.max
        var covered: Bool { gaps == 0 && !design.needs.isEmpty }

        init(_ design: Design, bag: [String: Stack], rows: [String: CatalogueValue], question: Question) {
            self.design = design
            let card = design.card
            output = card["outputQty"]?.whole.flatMap { $0 > 0 ? $0 : nil }
            unlocks = card.facts(["Obtained from", "Found in box", "How to get"], language: question.language)
            guard !design.needs.isEmpty else { return }
            for id in design.needs.keys.sorted() {
                guard let amount = design.needs[id], let stack = bag[id] else { continue }
                if let mention = stack.mention { mentions.insert(mention) }
                let required = amount * question.crafts
                var shortfall: Int?
                var possible: Int?
                if let quantity = stack.quantity {
                    let missing = max(0, required - quantity)
                    maximum = min(maximum, quantity / amount)
                    shortfall = missing
                    if missing > 0 {
                        gaps += 1
                        lacking += 1
                        shortage += Decimal(missing)
                    }
                } else {
                    gaps += 1
                    open += 1
                    if stack.evidence.isEmpty { unchecked += 1 }
                    if stack.conditional.map({ $0 < required }) ?? (stack.mention == nil) { lacking += 1 }
                    if let amountGiven = stack.conditional {
                        conditional = true
                        possible = amountGiven
                    }
                }
                var found: [String]?
                if (stack.quantity ?? 0) < required, let row = rows[id] {
                    var clues = row.facts(["Obtained from", "How to get", "Found as", "Dropped when chopping",
                                           "Dropped by", "Picked from", "Grown from", "Grows on", "Distribution",
                                           "Habitat", "Islets", "Found in"], language: question.language)
                    clues += (row["locations"]?.array ?? []).compactMap {
                        $0["name"]?.localized(question.language) ?? $0["id"]?.label
                    }
                    found = clues
                }
                materials.append(MaterialRow(id: id, name: stack.name, need: required, have: stack.quantity, missing: shortfall,
                                             ifConfirmed: possible, ifConfirmedCrafts: possible.map { $0 / amount },
                                             evidence: stack.evidence, whereToFind: found))
            }
        }

        var row: DesignRow {
            DesignRow(id: design.id, name: design.name, place: design.place, outputPerCraft: output, unlocks: unlocks,
                      materials: materials, complete: !design.needs.isEmpty, maximum: open == 0 ? maximum : nil, covered: covered)
        }

        static func first(_ a: Self, _ b: Self) -> Bool {
            if a.design.needs.isEmpty != b.design.needs.isEmpty { return !a.design.needs.isEmpty }
            if a.covered != b.covered { return a.covered }
            if a.lacking != b.lacking { return a.lacking < b.lacking }
            if a.unchecked != b.unchecked { return a.unchecked < b.unchecked }
            if !a.covered && a.mentions.count != b.mentions.count { return a.mentions.count > b.mentions.count }
            if a.open != b.open { return a.open < b.open }
            if a.design.place != b.design.place && (a.design.place == "either" || b.design.place == "either") {
                return b.design.place == "either"
            }
            if a.covered && a.mentions.count != b.mentions.count { return a.mentions.count > b.mentions.count }
            if a.covered && a.maximum != b.maximum { return a.maximum > b.maximum }
            if a.conditional != b.conditional { return a.conditional }
            if a.shortage != b.shortage { return a.shortage < b.shortage }
            return (a.design.name, a.design.id) < (b.design.name, b.design.id)
        }
    }

    public static func report(_ question: Question, using reader: CatalogueReader, plan: PlayGoals?) async throws -> String {
        try await answer(question, using: reader, plan: plan).text
    }

    /// The same comparison as rows, for the crafting screen. Bag counts are compared on this device and never sent.
    public static func answer(_ question: Question, using reader: CatalogueReader, plan: PlayGoals?) async throws -> Answer {
        guard CatalogueReader.languageCodes.contains(question.language),
              (1...1000000000).contains(question.crafts), (1...12).contains(question.limit), question.offset >= 0,
              question.said.allSatisfy({ ($0.quantity ?? 0) >= 0 }) else { throw CatalogueReader.Failure.invalidQuery }
        // Never use the recipe search, detail, or entity endpoints for a private bag question.
        let language = question.language
        async let cards = reader.wholeTable([CatalogueValue].self, path: "recipe", route: "recipe-list", language: language)
        async let furniture = reader.wholeTable([CatalogueValue].self, path: "furniture", route: "furniture", language: language)
        async let forage = reader.wholeTable([CatalogueValue].self, path: "forage", route: "forage-table", language: language)
        async let critters = reader.wholeTable([CatalogueValue].self, path: "critter", route: "critter-table", language: language)
        let (recipeTable, pieceTable, plantTable, creatureTable) = try await (cards, furniture, forage, critters)
        let recipes = recipeTable.table, pieces = pieceTable.table, plants = plantTable.table, creatures = creatureTable.table
        guard !recipes.isEmpty, !pieces.isEmpty, !plants.isEmpty, !creatures.isEmpty else {
            throw CatalogueReader.Failure.unavailable
        }
        let notice = CatalogueReader.savedNotice("Designs and materials",
                                                 dates: [recipeTable.savedAt, pieceTable.savedAt, plantTable.savedAt, creatureTable.savedAt],
                                                 check: "Check your Inspo Cards in game.")
        var index: [String: CatalogueValue] = [:]
        for row in pieces + plants + creatures {
            if let id = row["id"]?.string { index[id] = row }
        }
        var materials: [String: CatalogueValue] = [:]
        var designs: [Design] = []
        for card in recipes {
            guard card["output"]?["kind"]?.string == "furniture", let id = card["output"]?["id"]?.string,
                  RecipeGuide.isFurnitureID(id), card["id"]?.string != nil else { continue }
            let needs = Design.requirements(card, crafts: question.crafts)
            for key in needs.keys where materials[key] == nil { materials[key] = index[key] ?? .fields([:]) }
            for line in card["materials"]?.array ?? [] {
                guard let item = line["item"], let key = item["id"]?.string, needs[key] != nil,
                      materials[key]?["name"] == nil else { continue }
                materials[key] = item
            }
            let piece = index[id].flatMap { FurniturePiece($0, prices: [:], language: language) }
            let place = piece?.place ?? "either"
            if let wanted = question.place, place != wanted && place != "either" { continue }
            let name = index[id]?["name"]?.localized(language) ?? card["name"]?.localized(language) ?? id
            let match = Design.match(question, card: card, piece: piece, name: name)
            if match > 0 { designs.append(.init(card: card, name: name, id: id, place: place, match: match, needs: needs)) }
        }
        var notes = ["Miracle Parade · \(question.crafts) craft(s) per design · each uses the same bag separately.",
                     "Check your Inspo Cards in game. Room and garden are suggestions. Nothing was saved or spent."]
        if !question.said.isEmpty {
            let reported = question.said.map { "\($0.name) · " + ($0.quantity.map(String.init) ?? "some") }
            notes.append("For this check · " + reported.joined(separator: ", "))
        }
        let exact = designs.filter { $0.match == 3 }
        if Set(exact.map(\.id)).count > 1 {
            return Answer(notes: [], confirm: [], notice: nil,
                          question: "Which piece do you mean? " + exact.map { "\($0.name) [\($0.id)]" }.joined(separator: ", "),
                          covered: [], toCheck: [], coveredCount: 0, toCheckCount: 0, nextOffset: nil)
        }
        var confirm: [String] = []
        let bag = stock(materials, question: question, plan: plan, notes: &confirm)
        let best = designs.map(\.match).max()
        let results = designs.filter { design in
            design.match == best && (question.item != nil || design.needs.keys.contains { bag[$0]?.relevant == true })
        }.map { Comparison($0, bag: bag, rows: materials, question: question) }.sorted(by: Comparison.first)
        let covered = results.filter(\.covered)
        let check = results.filter { !$0.covered }
        let count = max(covered.count, check.count)
        return Answer(notes: notes, confirm: confirm, notice: notice, question: nil,
                      covered: covered.dropFirst(question.offset).prefix(question.limit).map(\.row),
                      toCheck: check.dropFirst(question.offset).prefix(question.limit).map(\.row),
                      coveredCount: covered.count, toCheckCount: check.count,
                      nextOffset: question.offset < count - question.limit ? question.offset + question.limit : nil)
    }
}
