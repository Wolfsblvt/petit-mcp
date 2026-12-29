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
        fileprivate var forDough = false
        public var keepInBag: [String: Int] = [:]
        public init() {}
    }

    public struct SalePage: Sendable {
        public struct Choice: Sendable {
            public let name: String
            public let summary: String
            public let details: [String]
        }

        public struct Group: Sendable {
            public let title: String
            public let count: Int
            public let choices: [Choice]
        }

        public let notes: [String]
        public let groups: [Group]
        public let nextOffset: Int?

        public var text: String { text(copy: .tool) }

        func text(copy: AdviceLanguage) -> String {
            // Put the sale comparisons first so an on-device excerpt can answer before listing materials.
            let summaries = groups.flatMap { group in
                ["\(group.title) · \(group.count)"] + group.choices.map { "\($0.name) · \($0.summary)" }
            }
            let details = groups.flatMap { $0.choices }.flatMap { [$0.name] + $0.details }
            let more = nextOffset.map { offset in
                copy.isTool ? "next_offset: \(offset)" : copy.core("Ask Sprout for more designs.")
            }
            return (notes + summaries + [more].compactMap { $0 } + details).joined(separator: "\n")
        }
    }

    private struct Sale {
        let furniture, materials: Double
        var gain: Double { furniture - materials }
        var ratio: Double { furniture / max(materials, 1) }

        init?(card: CatalogueValue, piece: CatalogueValue?, needs: [String: Int], items: [String: CatalogueValue]) {
            func price(_ item: CatalogueValue?) -> Double? {
                let listed = item?["sellPrice"]
                return listed?.listedPrice ?? listed?["game"]?.listedPrice
            }
            guard !needs.isEmpty, let output = card["outputQty"]?.whole, output > 0,
                  let unit = price(piece) else { return nil }
            var raw = 0.0
            for id in needs.keys.sorted() {
                guard let count = needs[id], let value = price(items[id]) else { return nil }
                raw += value * Double(count)
            }
            let total = unit * Double(output)
            guard raw.isFinite, total.isFinite else { return nil }
            furniture = total
            materials = raw
        }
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

        var line: String { line(copy: .tool) }

        func line(copy: AdviceLanguage) -> String {
            let label = copy == .player ? GameNames().playerName(id, fallback: name) : "\(name) [\(id)]"
            var line = copy.core("%@ · need %@", label, need)
            if let have, let missing {
                line += copy.core(" · have %@ · missing %@", have, missing)
            } else {
                line += copy.core(" · count and shortfall open")
                if let ifConfirmed, let ifConfirmedCrafts {
                    line += copy.coreCount(" · if confirmed, %2$@ would cover %1$lld crafts of this stack", ifConfirmedCrafts, ifConfirmed)
                }
            }
            if !evidence.isEmpty { line += " · " + evidence }
            if let whereToFind { line += copy.core(" · where: %@", whereToFind.isEmpty ? copy.core("unknown") : copy.names(whereToFind)) }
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

        public func displayPlace(copy: AdviceLanguage) -> String {
            copy.usesLocalizedProse ? copy.core(place) : (place == "either" ? "Room or garden" : place.capitalized)
        }

        var lines: [String] { lines(copy: .tool) }

        func lines(copy: AdviceLanguage) -> [String] {
            let label = copy == .player ? GameNames().playerName(id, fallback: name) : "\(name) [\(id)]"
            var lines = ["\(label) · \(copy.core(place))" + (outputPerCraft.map { copy.core(" · %@ per craft", $0) } ?? ""),
                         copy.core("Inspo Card · %@", unlocks.isEmpty ? copy.core("unlock unknown") : unlocks.joined(separator: " · "))]
            guard complete else { return lines + [copy.core("Incomplete recipe · check the card in game.")] }
            lines += materials.map { $0.line(copy: copy) }
            lines.append(maximum.map { copy.coreCount("Maximum from these counts: %1$lld crafts", $0) } ?? copy.core("Maximum crafts open"))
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

        public var text: String { text(copy: .tool) }

        public func text(copy: AdviceLanguage) -> String {
            if let question { return question }
            var lines = notes + confirm
            if let notice { lines.append(notice) }
            lines.append(copy.core("Covered · %@", coveredCount))
            lines += covered.flatMap { $0.lines(copy: copy) }
            lines.append(copy.core("To check · %@", toCheckCount))
            lines += toCheck.flatMap { $0.lines(copy: copy) }
            if coveredCount == 0 && toCheckCount == 0 { lines.append(copy.core("No matching designs. Try a name or count a material first.")) }
            if let nextOffset {
                if case .passage = copy {
                    lines.append(copy.core("Ask Sprout for more designs."))
                } else if !copy.usesLocalizedProse {
                    lines.append("next_offset: \(nextOffset)")
                }
            }
            return lines.joined(separator: "\n")
        }
    }

    private struct Design {
        let card: CatalogueValue
        let name, id, place: String
        let match: Int
        let needs: [String: Int]
        let sale: Sale?
        var recipeID: String { card["id"]?.string ?? id }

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
            let own = [name, piece?.name, card["name"]?.localized(question.language)]
            let other = [piece?.english, card["name"]?.label, card["slug"]?.string]
            if terms.contains(where: { GameNames.finds($0, in: own, aliases: other) }) { return 2 }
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
                              notes: inout [String], copy: AdviceLanguage) -> [String: Stack] {
        let keys = rows.keys.sorted()
        let latest = question.forDough ? plan?.latestCatalogueStacks : nil
        var stacks: [String: Stack] = [:]
        var aliases: [String: Set<String>] = [:]
        for id in keys {
            let name = rows[id]?["name"]?.localized(question.language) ?? id
            let english = rows[id]?["name"]?.label ?? name
            aliases[id] = Set([id, name, english].map(RecipeGuide.catalogueNameKey))
            var stack = Stack(name: name)
            let saved = question.forDough ? latest?[id]
                : plan?.count(for: .init(id: id, name: name), marketID: nil)
            if let plan, let count = saved {
                let warning = plan.countWarning(count, ingredientID: id, ingredientName: english, copy: copy)
                stack.evidence = copy.core("%@ saved · %@", count.quantity, copy.stamp(count.observedAt))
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
            if matches.isEmpty && (!question.forDough || question.language == "eng") {
                let forms = GiftFinder.singularForms(key)
                matches = keys.filter { aliases[$0]?.isDisjoint(with: forms) == false }
            }
            if matches.count == 1, let id = matches.first {
                spoken[id, default: []].insert(reading.quantity)
                continue
            }
            if matches.isEmpty {
                matches = keys.filter { id in
                    GameNames.finds(key, in: [stacks[id]?.name], aliases: (aliases[id] ?? []).map(Optional.some)) }
            }
            let choices = matches.compactMap { id in stacks[id].map { copy.isTool ? "\($0.name) [\(id)]" : $0.name } }
            let amount = reading.quantity.map(String.init) ?? copy.core("some")
            notes.append(copy.core("Confirm %@ (%@) · %@", reading.name, amount,
                                   choices.isEmpty ? copy.core("No matching material.") : copy.names(choices)))
            for id in matches { possible[id, default: []].append(reading) }
        }
        for id in keys {
            guard var stack = stacks[id] else { continue }
            if let amounts = spoken[id] {
                stack.quantity = amounts.count == 1 ? (amounts.first ?? nil) : nil
                stack.evidence = amounts.count == 1 ? copy.core("your report for this check") : copy.core("conflicting counts · please confirm")
                stack.relevant = true
                if stack.quantity != 0 { stack.mention = id }
            } else if let candidates = possible[id] {
                stack.quantity = nil
                stack.evidence = copy.core("confirm the material")
                stack.relevant = true
                if candidates.count == 1 { stack.conditional = candidates[0].quantity }
                if stack.conditional != 0 { stack.mention = stack.conditional == nil ? "" : candidates[0].name }
            }
            stacks[id] = stack
        }
        if question.forDough {
            protectReservations(in: &stacks, plan: plan, keeping: question.keepInBag, notes: &notes, copy: copy)
        }
        return stacks
    }

    private static func protectReservations(in stacks: inout [String: Stack], plan: PlayGoals?,
                                            keeping minimums: [String: Int], notes: inout [String], copy: AdviceLanguage) {
        var held = minimums
        if let plan {
            // Give the packer the same known counts as the craft comparison, including spoken replacements.
            var packing = plan
            let now = Date.now
            let known = stacks.compactMapValues(\.quantity)
            packing.reportedIngredients = plan.ingredientBag.filter { stacks[$0.itemID] == nil || known[$0.itemID] != nil }
            packing.reportedCrops = plan.cropBag.filter {
                let id = $0.catalogueItemID ?? $0.itemID
                return stacks[id] == nil || known[id] != nil
            }
            packing = packing.forThisCheck(known, at: now)
            for goal in packing.goals where goal.isOpen {
                for item in goal.setup?.items ?? [] {
                    if let id = item.selectedID { held[id, default: 0] += item.quantity }
                }
            }
            let reservations = packing.giftReserves(keeping: held, otherGifts: packing.openPackingGoals.compactMap(\.giftVisit), at: now)
            held = reservations.reserves
            if !reservations.checks.isEmpty {
                notes.append(copy.core("Some reservations need a stock check. Check open goals before using these materials."))
            }
        }
        for (id, amount) in held where amount > 0 {
            guard var stack = stacks[id] else { continue }
            stack.quantity = stack.quantity.map { max(0, $0 - amount) }
            if !stack.evidence.isEmpty { stack.evidence += " · " }
            stack.evidence += copy.core("%@ set aside", copy.number(amount))
            stack.relevant = true
            stacks[id] = stack
        }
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
        var countedMaximum: Int? { open == 0 && !design.needs.isEmpty ? maximum : nil }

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

        static func worth(_ a: Self, _ b: Self) -> Bool {
            guard let left = a.design.sale, let right = b.design.sale else { return first(a, b) }
            return (-left.gain * Double(a.countedMaximum ?? 0), -left.ratio, -left.gain, a.design.name, a.design.recipeID)
                < (-right.gain * Double(b.countedMaximum ?? 0), -right.ratio, -right.gain, b.design.name, b.design.recipeID)
        }

        func saleChoice(_ sale: Sale, currency: String, copy: AdviceLanguage) -> SalePage.Choice {
            let difference = sale.gain > 0 ? copy.core("%@ %@ more", abs(sale.gain).formatted(), currency)
                : copy.core("%@ %@ less", abs(sale.gain).formatted(), currency)
            var summary = copy.core("Per craft · furniture %@ vs materials %@ %@ · %@",
                                    sale.furniture.formatted(), sale.materials.formatted(), currency, difference)
            if let countedMaximum, countedMaximum > 0 {
                let total = abs(sale.gain) * Double(countedMaximum)
                let change = sale.gain > 0 ? copy.core("%@ %@ more in total", total.formatted(), currency)
                    : copy.core("%@ %@ less in total", total.formatted(), currency)
                summary += copy.coreCount(" · %1$lld crafts from free stock, %2$@", countedMaximum, change)
            } else {
                summary += countedMaximum == nil ? copy.core(" · count to check") : copy.core(" · free stock falls short")
            }
            if !covered, let countedMaximum, countedMaximum > 0 {
                summary += copy.core(" · fewer than requested")
            }
            return .init(name: design.name, summary: summary, details: Array(row.lines(copy: copy).dropFirst()))
        }
    }

    public static func report(_ question: Question, using reader: CatalogueReader, plan: PlayGoals?) async throws -> String {
        try await answer(question, using: reader, plan: plan).text
    }

    static func report(_ question: Question, using reader: CatalogueReader, plan: PlayGoals?,
                       itemIDs: Set<String>?, copy: AdviceLanguage = .tool) async throws -> String {
        try await answer(question, using: reader, plan: plan, itemIDs: itemIDs, copy: copy).text(copy: copy)
    }

    /// Word a nested crafting comparison using the caller's whole-answer passage.
    static func reports(_ question: Question, using reader: CatalogueReader, plan: PlayGoals?,
                        itemIDs: Set<String>?, player: PlayerPassage?) async throws -> (text: String, display: String?) {
        let tables = try await loadTables(question, using: reader)
        func render(_ copy: AdviceLanguage) -> String {
            answer(question, tables: tables, plan: plan, itemIDs: itemIDs, copy: copy).text(copy: copy)
        }
        return (render(.tool), player.map { render(.passage($0)) })
    }

    /// The same comparison as rows, for the crafting screen. Bag counts stay on this device.
    public static func answer(_ question: Question, using reader: CatalogueReader, plan: PlayGoals?,
                              copy: AdviceLanguage = .tool) async throws -> Answer {
        try await answer(question, using: reader, plan: plan, itemIDs: nil, copy: copy)
    }

    private static func answer(_ question: Question, using reader: CatalogueReader, plan: PlayGoals?,
                               itemIDs: Set<String>?, copy: AdviceLanguage) async throws -> Answer {
        let tables = try await loadTables(question, using: reader)
        return answer(question, tables: tables, plan: plan, itemIDs: itemIDs, copy: copy)
    }

    private static func answer(_ question: Question, tables: CraftTables, plan: PlayGoals?,
                               itemIDs: Set<String>?, copy: AdviceLanguage) -> Answer {
        let (notes, confirm, notice, questionText, results) = compare(question, tables: tables, plan: plan, itemIDs: itemIDs, copy: copy)
        let ordered = results.sorted(by: Comparison.first)
        let covered = ordered.filter(\.covered)
        let check = ordered.filter { !$0.covered }
        let count = max(covered.count, check.count)
        return Answer(notes: notes, confirm: confirm, notice: notice, question: questionText,
                      covered: covered.dropFirst(question.offset).prefix(question.limit).map(\.row),
                      toCheck: check.dropFirst(question.offset).prefix(question.limit).map(\.row),
                      coveredCount: covered.count, toCheckCount: check.count,
                      nextOffset: question.offset < count - question.limit ? question.offset + question.limit : nil)
    }

    /// Compare listed furniture and raw material prices against the same unspent counts for each design.
    public static func sales(_ request: Question, using reader: CatalogueReader, plan: PlayGoals?) async throws -> SalePage {
        var question = request
        question.forDough = true
        let tables = try await loadTables(question, using: reader)
        return sales(question, tables: tables, plan: plan, copy: .tool)
    }

    public static func bagAnswer(_ request: Question, using reader: CatalogueReader, plan: PlayGoals?,
                                 forDough: Bool, showPlayer: Bool) async throws -> (text: String, display: String?) {
        var question = request
        question.forDough = forDough
        let tables = try await loadTables(question, using: reader)
        return PlayerPassage.answer(showPlayer: showPlayer) { copy in
            if forDough { return sales(question, tables: tables, plan: plan, copy: copy).text(copy: copy) }
            return answer(question, tables: tables, plan: plan, itemIDs: nil, copy: copy).text(copy: copy)
        }
    }

    private static func sales(_ question: Question, tables: CraftTables, plan: PlayGoals?, copy: AdviceLanguage) -> SalePage {
        let (comparisonNotes, confirm, notice, _, results) = compare(question, tables: tables, plan: plan, itemIDs: nil, copy: copy)
        var notes = [
            copy.core("Miracle Parade item tables · No public guide says that Glenn buys furniture. Try selling one piece before making a batch."),
            copy.core("Each design uses the same free stock separately. Check your counts and Inspo Cards before crafting.")
        ] + Array(comparisonNotes.dropFirst(2)) + confirm
        if let notice { notes.append(notice) }
        let ranked = results.sorted(by: Comparison.worth)
        let extra = ranked.filter { ($0.design.sale?.gain ?? 0) > 0 }
        let losses = ranked.filter { ($0.design.sale?.gain ?? 0) < 0 }.sorted {
            $0.covered != $1.covered ? $0.covered : Comparison.worth($0, $1)
        }
        let currency = GameMoney.name("Dough", language: question.language)
        let sections = [(copy.core("Worth crafting"), extra.filter(\.covered)),
                        (copy.core("Check counts or materials"), extra.filter { !$0.covered }),
                        (copy.core("Sell the materials instead"), losses)]
        if extra.isEmpty && losses.isEmpty {
            notes.append(copy.core("No gain or loss found for this check. Count any other materials you want to compare. A missing price or incomplete card leaves the comparison open."))
        }
        let groups = sections.map { title, rows in
            SalePage.Group(title: title, count: rows.count, choices: rows.dropFirst(question.offset).prefix(question.limit)
                .compactMap { row in row.design.sale.map { row.saleChoice($0, currency: currency, copy: copy) } })
        }
        let count = groups.map(\.count).max() ?? 0
        return .init(notes: notes, groups: groups,
                     nextOffset: question.offset < count - question.limit ? question.offset + question.limit : nil)
    }

    private struct CraftTables {
        let recipes, pieces, plants, creatures: [CatalogueValue]
        let savedAt: Date?
    }

    private static func loadTables(_ question: Question, using reader: CatalogueReader) async throws -> CraftTables {
        guard CatalogueReader.languageCodes.contains(question.language),
              (1...1000000000).contains(question.crafts), (1...12).contains(question.limit), question.offset >= 0,
              question.keepInBag.allSatisfy({ RecipeGuide.isGatheringItemID($0.key) && (0...1000000000).contains($0.value) }),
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
        let dates = [recipeTable.savedAt, pieceTable.savedAt, plantTable.savedAt, creatureTable.savedAt]
        return CraftTables(recipes: recipes, pieces: pieces, plants: plants, creatures: creatures, savedAt: dates.compactMap { $0 }.min())
    }

    private static func compare(_ question: Question, tables: CraftTables, plan: PlayGoals?,
                                itemIDs: Set<String>?, copy: AdviceLanguage = .tool)
        -> (notes: [String], confirm: [String], notice: String?, question: String?, results: [Comparison]) {
        let language = question.language
        let notice = tables.savedAt.map {
            copy.core("Designs and materials · Saved reference from %@. Check your Inspo Cards in game.", copy.stamp($0))
        }
        var index: [String: CatalogueValue] = [:]
        for row in tables.pieces + tables.plants + tables.creatures {
            if let id = row["id"]?.string { index[id] = row }
        }
        let saleItems = question.forDough ? (tables.plants + tables.creatures).reduce(into: [String: CatalogueValue]()) { rows, row in
            if let id = row["id"]?.string { rows[id] = row }
        } : [:]
        var materials: [String: CatalogueValue] = [:]
        var designs: [Design] = []
        for card in tables.recipes {
            guard card["output"]?["kind"]?.string == "furniture", let id = card["output"]?["id"]?.string,
                  RecipeGuide.isFurnitureID(id), card["id"]?.string != nil else { continue }
            if let itemIDs, !itemIDs.contains(id) { continue }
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
            let sale = question.forDough ? Sale(card: card, piece: index[id], needs: needs, items: saleItems) : nil
            if match > 0 { designs.append(.init(card: card, name: name, id: id, place: place, match: match, needs: needs, sale: sale)) }
        }
        var notes = [copy.core("Miracle Parade · %@ craft(s) per design · each uses the same bag separately.", question.crafts),
                     copy.core("Check your Inspo Cards in game. Room and garden are suggestions. Nothing was saved or spent.")]
        if !question.said.isEmpty {
            let reported = question.said.map { "\($0.name) · " + ($0.quantity.map(String.init) ?? copy.core("some")) }
            notes.append(copy.core("For this check · %@", copy.names(reported)))
        }
        let exact = designs.filter { $0.match == 3 }
        if !question.forDough && Set(exact.map(\.id)).count > 1 {
            let names = exact.map { copy.isTool ? "\($0.name) [\($0.id)]" : $0.name }
            return ([], [], nil, copy.core("Which piece do you mean? %@", copy.names(names)), [])
        }
        var confirm: [String] = []
        let bag = stock(materials, question: question, plan: plan, notes: &confirm, copy: copy)
        let best = designs.map(\.match).max()
        let priceOnly = question.forDough && plan?.latestCatalogueStacks.isEmpty != false && question.said.isEmpty
        let results = designs.filter { design in
            design.match == best && (!question.forDough || (design.sale?.gain ?? 0) != 0)
                && (priceOnly || itemIDs != nil || question.item != nil || design.needs.keys.contains { bag[$0]?.relevant == true })
        }.map { Comparison($0, bag: bag, rows: materials, question: question) }
        return (notes, confirm, notice, nil, results)
    }
}

extension CraftGuide {
    /// What each furniture design is made from, by furniture ID. Only whole public tables are read.
    struct Materials: Sendable {
        let designs: [String: [String: Int]]
        let names: [String: String]

        /// The largest amounts first, so the shopping list starts with the long errand.
        func line(_ amounts: [String: Int]) -> String {
            amounts.map { (name: names[$0.key] ?? $0.key, amount: $0.value) }
                .sorted { $0.amount != $1.amount ? $0.amount > $1.amount : $0.name < $1.name }
                .map { "\($0.amount) \($0.name)" }.joined(separator: ", ")
        }
    }

    static func materials(language: String, using reader: CatalogueReader) async throws -> Materials {
        let cards = try await reader.read([CatalogueValue].self, path: "recipe", route: "recipe-list", params: [], language: language)
        var designs: [String: [String: Int]] = [:]
        var names: [String: String] = [:]
        for card in cards {
            guard let id = card["output"]?["id"]?.string, RecipeGuide.isFurnitureID(id), designs[id] == nil else { continue }
            let needs = Design.requirements(card, crafts: 1)
            guard !needs.isEmpty else { continue }
            designs[id] = needs
            for line in card["materials"]?.array ?? [] {
                guard let item = line["item"], let key = item["id"]?.string else { continue }
                if let name = item["name"]?.localized(language) { names[key] = name }
            }
        }
        for (path, route) in [("forage", "forage-table"), ("critter", "critter-table")] {
            // A missing table costs a name, not the amounts.
            let rows = try? await reader.read([CatalogueValue].self, path: path, route: route, params: [], language: language)
            try Task.checkCancellation()
            for row in rows ?? [] {
                if let id = row["id"]?.string, let name = row["name"]?.localized(language) { names[id] = name }
            }
        }
        return Materials(designs: designs, names: names)
    }
}
