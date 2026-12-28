import Foundation

/// A player look assembled from public clothing, outfit sets and standing player shop prices.
public enum OutfitGuide {
    public struct Question: Sendable {
        public var language = "eng"
        public var feel = ""
        public var traits: [String] = []
        public var wearing: [String] = []
        public var have: [String] = []
        public var pieces: [String] = []
        public var setName: String?
        public var budget: (amount: Int, currency: String)?
        public init() {}
    }

    /// One piece of a look: what the catalogue lists, whether it is owned and why it was paired.
    public struct PieceRow: Sendable, Identifiable {
        public let id, name, slot: String
        public let owned: Bool
        /// Where the ownership comes from: the player named it, or a dated saved count.
        public let evidence: String
        /// The catalogue's own styles, colours and materials.
        public let traits: [String]
        /// Sprout's reason for the pairing, kept apart from the catalogue's traits.
        public let pairing: String?
        public let sources: [String]
        public let prices: [FurniturePrice]
        let priceLines: [String]

        func lines(copy: AdviceLanguage) -> [String] {
            var lines = ["\(name) [\(id)] · \(copy.core(slot)) · " + (owned ? copy.core("owned") : copy.core("missing"))]
            if !evidence.isEmpty { lines.append(evidence) }
            if !traits.isEmpty { lines.append(copy.core("Catalogue · %@", traits.joined(separator: " · "))) }
            if let pairing { lines.append(copy.core("Pairing · %@", pairing)) }
            if !sources.isEmpty { lines.append(sources.joined(separator: " · ")) }
            return lines + (copy.usesLocalizedProse ? prices.map { $0.presentation(copy: copy) } : priceLines)
        }
    }

    /// A published set, the player's selection or Sprout's mix, priced for the pieces still missing.
    public struct Look: Sendable, Identifiable {
        public struct Total: Sendable, Identifiable {
            public let currency: String
            public let amount: Decimal
            public var id: String { currency }
        }

        public let id: String
        public let name: String
        /// A set the catalogue publishes, as opposed to a selection or a mix.
        public let published: Bool
        public let pieces: [PieceRow]
        public let missing: [String]
        public let totals: [Total]
        public let unpriced: [String]
        public let openSlots: [String]
        /// A suggestion with an open slot or an unpriced piece. Its amounts are subtotals.
        public let partial: Bool
        /// How the look compares with the budget, when one was given.
        public let budgetNote: String?

        /// What is missing, what it costs and what stays open, as sentences shared by the screen and Sprout.
        public var summary: [String] { summary(copy: .tool) }

        public func summary(copy: AdviceLanguage) -> [String] {
            var lines = [copy.core("Missing · %@", missing.isEmpty ? copy.core("none") : copy.names(missing))]
            if !openSlots.isEmpty { lines.append(copy.core("Open slots · %@", copy.names(openSlots.map { copy.core($0) }))) }
            lines += totals.map { "\(partial ? copy.core("Listed pieces subtotal") : copy.core("Standing total")) · \($0.amount) \($0.currency)" }
            if !unpriced.isEmpty { lines.append(copy.core("Unpriced for this check · %@", copy.names(unpriced))) }
            if let budgetNote { lines.append(budgetNote) }
            return lines
        }

        func lines(copy: AdviceLanguage) -> [String] { [name] + pieces.flatMap { $0.lines(copy: copy) } + summary(copy: copy) }
    }

    /// One outfit answer as rows. The outfit screen draws them and Sprout says `text`.
    public struct Answer: Sendable {
        public static let source = "Miracle Parade · clothing and shop listings"
        public static let caution = "Missing means zero or unconfirmed ownership. Check stock and unlocks in game. Only standing player prices count."

        /// What could not be read, and the budget as understood.
        public let notes: [String]
        /// Set when a saved copy of a table answered instead of the source.
        public let notice: String?
        /// A question back to the player. When it stands alone, nothing else is said.
        public let question: String?
        let alone: Bool
        public let looks: [Look]

        static func asking(_ question: String) -> Answer {
            Answer(notes: [], notice: nil, question: question, alone: true, looks: [])
        }

        public var text: String { text(copy: .tool) }

        public func text(copy: AdviceLanguage) -> String {
            if alone, let question { return question }
            var lines = [copy.core(Self.source), copy.core(Self.caution)] + notes
            if let notice { lines.append(notice) }
            lines += looks.flatMap { $0.lines(copy: copy) }
            if let question { lines.append(question) }
            return lines.joined(separator: "\n")
        }
    }

    private static let core = ["top", "bottoms", "footwear"]
    private static let aliases = [
        "grey": "gray", "colourful": "multicolor", "colorful": "multicolor", "blau": "blue", "weiß": "white",
        "schwarz": "black", "rot": "red", "grün": "green", "grau": "gray", "gelb": "yellow", "braun": "brown",
        "sportlich": "sporty", "romantisch": "romantic", "klassisch": "classic", "verspielt": "playful",
        "bleu": "blue", "azul": "blue", "blu": "blue", "hiver": "winter", "invierno": "winter",
        "inverno": "winter", "snowy": "winter", "snow": "winter", "wintry": "winter"
    ]

    private static func words(_ text: String) -> Set<String> {
        Set(RecipeGuide.catalogueNameKey(text).split { !$0.isLetter && !$0.isNumber && $0 != "-" }
            .map { aliases[String($0)] ?? String($0) })
    }

    private struct Piece {
        let id, name, english, slot, kind: String
        let styles, colors, materials, sources: [String]
        let offers: [ShopListing]
        var owned = false
        var evidence = ""
        var score = 0
        var reasons: [String] = []
        var traits: [String] { styles + colors + materials }

        init?(_ row: CatalogueValue, language: String, listings: [String: [ShopListing]]) {
            guard let id = row["id"]?.string, id.hasPrefix("clothing."), RecipeGuide.isPublicItemID(id),
                  let name = row["name"]?.localized(language), let slot = row.field("slot")?.string,
                  slot.hasPrefix("clothing:"), slot.count > 9 else { return nil }
            self.id = id
            self.name = name
            english = row["name"]?.label ?? name
            self.slot = String(slot.dropFirst(9))
            kind = (row.field("subType")?.string ?? "").replacingOccurrences(of: "clothing:", with: "")
            styles = row.tags("styles")
            colors = row.tags("colors")
            materials = row.tags("materials")
            let labels = (row.field("sources")?.array ?? []).compactMap { $0["label"]?.localized(language) }
            sources = labels.isEmpty ? row.facts(["Default unlocked", "Obtained from", "How to get", "Found in box"],
                                                language: language) : labels
            offers = listings[id] ?? []
        }

        func price(_ currency: String?) -> ShopListing? {
            let standing = offers.filter { !$0.conditional && (currency == nil || $0.price.currency == currency) }
            guard Set(standing.map { $0.price.currency }).count == 1 else { return nil }
            return standing.min { $0.price.amount < $1.price.amount }
        }

        mutating func assess(_ words: Set<String>, anchors: [Piece], named: Set<String>, plan: PlayGoals?, copy: AdviceLanguage) {
            if named.contains(id) {
                owned = true
                evidence = copy.core("you named it")
            } else if let plan, let stack = plan.count(for: .init(id: id, name: name), marketID: nil) {
                let warning = plan.countWarning(stack, ingredientID: id, ingredientName: english, copy: copy)
                owned = stack.quantity > 0 && warning == nil
                evidence = copy.core("%@ saved · %@", stack.quantity, copy.stamp(stack.observedAt))
                if let warning { evidence += " · " + warning }
            }
            for (sentence, values, weight) in [("requested style %@", styles, 3),
                                                ("requested color %@", colors, 4),
                                                ("requested material %@", materials, 2)] {
                let matches = words.intersection(values)
                if !matches.isEmpty {
                    score += weight
                    reasons.append(copy.core(sentence, copy.names(matches.sorted().map { copy.core($0) })))
                }
            }
            if words.contains("winter") {
                let hints = OutfitGuide.words(english)
                if !hints.isDisjoint(with: ["winter", "beanie", "scarf", "coat", "parka", "sweater", "cardigan"]) {
                    score += 4
                    reasons.append(copy.core("winter cue in the name"))
                } else if ["outerwear", "knitwear", "boots", "long-socks", "tights"].contains(kind) {
                    score += 2
                    reasons.append(copy.core("winter idea · %@", copy.core(kind)))
                } else if ["shorts", "sandals", "t-shirt", "short-skirt"].contains(kind)
                            || !hints.isDisjoint(with: ["shorts", "sandals"]) {
                    score -= 4
                }
            }
            if anchors.contains(where: { $0.id == id }) {
                reasons.insert(copy.core("your starting piece"), at: 0)
                return
            }
            for anchor in anchors {
                let shared = Set(styles).intersection(anchor.styles)
                if !shared.isEmpty {
                    score += 3
                    reasons.append(copy.core("shares %@ style with %@", copy.names(shared.sorted().map { copy.core($0) }), anchor.name))
                }
                let repeated = Set(colors).intersection(anchor.colors)
                if !repeated.isEmpty {
                    score += 2
                    reasons.append(copy.core("repeats %@ from %@", copy.names(repeated.sorted().map { copy.core($0) }), anchor.name))
                }
            }
            if reasons.isEmpty && !Set(colors).isDisjoint(with: ["white", "gray", "black"])
                && (!anchors.isEmpty || !words.isDisjoint(with: ["blue", "white", "black", "pink", "green", "brown",
                                                                 "yellow", "red", "gray", "purple", "orange", "gold", "teal", "silver", "multicolor"])) {
                score += 1
                reasons.append(copy.core("neutral accent"))
            }
        }
    }

    private struct Outfit {
        let name, english: String
        let pieces: [Piece]
        var slots: Set<String> { Set(pieces.map(\.slot)) }
        var openSlots: [String] {
            let required = slots.contains("one-piece") ? ["footwear"] : OutfitGuide.core
            return required.filter { !slots.contains($0) }
        }
        var conflicts: Bool {
            slots.count != pieces.count || (slots.contains("one-piece") && !slots.isDisjoint(with: ["top", "bottoms"]))
        }

        /// A choice of skirt or jeans produces two prices, never one bill for both.
        static func published(_ table: CatalogueValue?, items: [String: Piece], language: String) -> [Outfit] {
            var looks: [Outfit] = []
            for section in table?["sections"]?.array ?? [] {
                for row in section["rows"]?.array ?? [] {
                    guard let name = row["set"]?.localized(language), let refs = row["pieces"]?.array, !refs.isEmpty,
                          (row["count"]?.whole ?? refs.count) == refs.count else { continue }
                    let pieces = refs.compactMap { $0["ref"]?.string }.compactMap { items[$0] }
                    guard pieces.count == refs.count else { continue }
                    let slots = Dictionary(grouping: pieces, by: \.slot)
                    var variants: [[Piece]] = [[]]
                    var seen = Set<String>()
                    for slot in pieces.map(\.slot) where seen.insert(slot).inserted {
                        guard let options = slots[slot] else { continue }
                        variants = variants.flatMap { variant in options.map { variant + [$0] } }
                    }
                    for variant in variants {
                        let look = Outfit(name: name, english: row["set"]?.label ?? name, pieces: variant)
                        if !look.conflicts { looks.append(look) }
                    }
                }
            }
            return looks
        }
    }

    private struct Quote {
        let look: Outfit
        let currency: String?
        let budget: Int?
        let suggestion: Bool
        var totals: [String: Decimal] = [:]
        var unpriced: [String] = []
        var cost: Decimal { totals.values.reduce(0, +) }
        var partial: Bool { suggestion && (!look.openSlots.isEmpty || !unpriced.isEmpty) }
        var fits: Bool { budget.map { !partial && unpriced.isEmpty && cost <= Decimal($0) } ?? true }

        init(_ look: Outfit, currency: String?, budget: Int?, suggestion: Bool = false) {
            self.look = look
            self.currency = currency
            self.budget = budget
            self.suggestion = suggestion
            for piece in look.pieces where !piece.owned {
                if let offer = piece.price(currency) {
                    totals[offer.displayCurrency, default: 0] += Decimal(offer.price.amount)
                } else {
                    unpriced.append(piece.name)
                }
            }
        }

        func row(copy: AdviceLanguage) -> Look {
            let pieces = look.pieces.map { piece -> PieceRow in
                let traits = [("style %@", piece.styles), ("color %@", piece.colors), ("material %@", piece.materials)]
                    .compactMap { sentence, values in
                        values.isEmpty ? nil : copy.core(sentence, copy.names(values.map { copy.core($0) }))
                    }
                var pairing: String?
                if !piece.reasons.isEmpty {
                    pairing = copy.usesLocalizedProse ? piece.reasons.joined(separator: " · ") : piece.reasons.joined(separator: ", ")
                } else if !look.english.isEmpty {
                    pairing = copy.core("part of the published set")
                } else if piece.owned {
                    pairing = copy.core("already in your wardrobe")
                }
                return PieceRow(id: piece.id, name: piece.name, slot: piece.slot, owned: piece.owned, evidence: piece.evidence,
                                traits: traits, pairing: pairing, sources: piece.sources, prices: piece.offers.map(\.price),
                                priceLines: piece.offers.map { $0.price.line(displayCurrency: $0.displayCurrency) })
            }
            var note: String?
            if let budget {
                let left = Decimal(budget) - cost
                let unit = totals.keys.first ?? currency ?? ""
                if left < 0 { note = copy.core("At least %@ %@ short", -left, unit) }
                else if fits { note = copy.core("Within budget · %@ %@ left", left, unit) }
                else { note = copy.core("Full cost unknown · check before buying") }
            }
            return Look(id: ([look.name] + look.pieces.map(\.id)).joined(separator: "·"), name: look.english.isEmpty ? copy.core(look.name) : look.name,
                        published: !look.english.isEmpty, pieces: pieces,
                        missing: look.pieces.filter { !$0.owned }.map(\.name),
                        totals: totals.keys.sorted().map { Look.Total(currency: $0, amount: totals[$0, default: 0]) },
                        unpriced: unpriced, openSlots: look.openSlots, partial: partial, budgetNote: note)
        }
    }

    private static func resolve(_ names: [String], items: [Piece], notes: inout [String], copy: AdviceLanguage) -> [Piece] {
        var found: [Piece] = []
        for name in names {
            let key = RecipeGuide.catalogueNameKey(name)
            let exact = items.filter { piece in
                [piece.id, piece.name, piece.english].map(RecipeGuide.catalogueNameKey).contains(key)
            }
            if exact.count == 1, let piece = exact.first {
                if !found.contains(where: { $0.id == piece.id }) { found.append(piece) }
            } else {
                let choices = exact.isEmpty ? items.filter {
                    RecipeGuide.catalogueNameKey($0.name).contains(key) || RecipeGuide.catalogueNameKey($0.english).contains(key)
                } : exact
                let options = choices.prefix(6).map { "\($0.name) [\($0.id)]" }.joined(separator: ", ")
                notes.append(copy.core("Confirm %@ · %@", name, options.isEmpty ? copy.core("no match") : options))
            }
        }
        return found
    }

    /// Keep enough for later core slots before choosing the strongest pairing.
    private static func mix(_ items: [Piece], anchors: [Piece], winter: Bool, budget: Int?, currency: String?, copy: AdviceLanguage) -> Outfit {
        var slots = anchors.contains(where: { $0.slot == "one-piece" }) ? ["footwear"] : core
        if winter { slots.append("headwear") }
        slots.removeAll { slot in anchors.contains { $0.slot == slot } }
        var options: [String: [(piece: Piece, cost: Int?)]] = [:]
        let fillCore = winter || budget != nil || !anchors.isEmpty || items.contains { $0.score > 0 || $0.owned }
        for piece in items where slots.contains(piece.slot) {
            let cost = piece.owned ? 0 : piece.price(currency)?.price.amount
            if let budget, (cost == nil || (cost ?? 0) > budget) { continue }
            if piece.score > 0 || piece.owned || (fillCore && core.contains(piece.slot) && piece.score == 0) {
                options[piece.slot, default: []].append((piece, cost))
            }
        }
        var chosen = anchors
        var remaining = budget
        for (index, slot) in slots.enumerated() {
            var choices = options[slot] ?? []
            if let left = remaining {
                var reserve = 0
                for later in slots.dropFirst(index + 1) where core.contains(later) {
                    reserve += options[later]?.compactMap { $0.cost }.min() ?? 0
                }
                choices = choices.filter { ($0.cost ?? 0) <= left }
                let reserved = choices.filter { ($0.cost ?? 0) <= left - reserve }
                if !reserved.isEmpty { choices = reserved }
            }
            func rank(_ piece: Piece) -> Int {
                chosen.filter { !Set($0.colors).isDisjoint(with: piece.colors) }.count
            }
            let pick = choices.min { a, b in
                if a.piece.score != b.piece.score { return a.piece.score > b.piece.score }
                let first = rank(a.piece), second = rank(b.piece)
                if first != second { return first > second }
                return (a.cost ?? Int.max, a.piece.id) < (b.cost ?? Int.max, b.piece.id)
            }
            if let pick {
                chosen.append(pick.piece)
                if let left = remaining { remaining = left - (pick.cost ?? 0) }
            }
        }
        return Outfit(name: copy.core("Sprout’s mix"), english: "", pieces: chosen)
    }

    private static func suggestions(_ looks: [Outfit], words: Set<String>, anchors: [Piece],
                                    budget: Int?, currency: String?) -> [Quote] {
        var ranked: [(look: Outfit, matched: Int, average: Double, owned: Int)] = []
        for look in looks {
            let matched = words.intersection(look.pieces.flatMap(\.traits)).count
            let score = look.pieces.reduce(0) { $0 + $1.score }
            let average = Double(score) / Double(look.pieces.count)
            guard matched > 0 || !anchors.isEmpty || (words.contains("winter") && average > 1)
                    || (budget != nil && words.isEmpty) else { continue }
            ranked.append((look, matched, average, look.pieces.filter(\.owned).count))
        }
        ranked.sort {
            if $0.look.openSlots.isEmpty != $1.look.openSlots.isEmpty { return $0.look.openSlots.isEmpty }
            return ($0.matched, $0.average, $0.owned) > ($1.matched, $1.average, $1.owned)
        }
        var results: [Quote] = []
        var outside: Quote?
        for entry in ranked {
            let quote = Quote(entry.look, currency: currency, budget: budget, suggestion: true)
            if quote.fits {
                results.append(quote)
                if results.count == 2 { break }
            } else if outside == nil && (quote.unpriced.isEmpty || !anchors.isEmpty) {
                outside = quote
            }
        }
        if results.isEmpty, let outside, !words.isEmpty || !anchors.isEmpty { results.append(outside) }
        return results
    }

    public static func report(_ question: Question, using reader: CatalogueReader, plan: PlayGoals?,
                              copy: AdviceLanguage = .tool) async throws -> String {
        try await answer(question, using: reader, plan: plan, copy: copy).text(copy: copy)
    }

    /// The same look as rows, for the outfit screen. A wardrobe count is read on this device and never sent.
    public static func answer(_ question: Question, using reader: CatalogueReader, plan: PlayGoals?, copy: AdviceLanguage = .tool) async throws -> Answer {
        guard CatalogueReader.languageCodes.contains(question.language),
              question.budget.map({ (0...1000000000).contains($0.amount) }) != false else {
            throw CatalogueReader.Failure.invalidQuery
        }
        if question.setName != nil && !question.pieces.isEmpty { return .asking(copy.core("Choose a published set or individual pieces.")) }
        let language = question.language
        let (clothing, clothingDate) = try await reader.wholeTable([CatalogueValue].self, path: "clothing", route: "clothing", language: language)
        let shops = try await reader.furnitureReference("shops", language: language)
        var saved = [clothingDate, shops?.savedAt]
        let offers = shops.map { ShopListing.read($0.table, language: language) } ?? []
        let player = offers.filter { $0.id?.hasPrefix("clothing.") == true && !$0.shelf.hasPrefix("wardrobe") }
        let listings = Dictionary(grouping: player, by: { $0.id ?? "" })
        var seen = Set<String>()
        var items = clothing.compactMap { Piece($0, language: language, listings: listings) }
            .filter { seen.insert($0.id).inserted }
        guard !items.isEmpty else { throw CatalogueReader.Failure.unavailable }
        var notes: [String] = []
        if player.isEmpty { notes.append(copy.core("Player shop prices unavailable.")) }
        var currency: String?
        if let budget = question.budget {
            let key = ShopListing.currencyKey(budget.currency)
            let units = Set(player.filter {
                [$0.price.currency, $0.displayCurrency].map(ShopListing.currencyKey).contains(key)
            }.map { $0.price.currency })
            if !player.isEmpty && units.count != 1 {
                return .asking(copy.core("Which currency? %@", copy.names(Set(player.map(\.displayCurrency)).sorted())))
            }
            currency = units.first ?? budget.currency
            notes.append(copy.core("Budget · %@ %@", budget.amount, GameMoney.name(budget.currency, language: language)))
        }
        var confirm: [String] = []
        let anchors = resolve(question.wearing, items: items, notes: &confirm, copy: copy)
        let owned = resolve(question.have, items: items, notes: &confirm, copy: copy)
        let selected = resolve(question.pieces, items: items, notes: &confirm, copy: copy)
        if !confirm.isEmpty { return .asking(confirm.joined(separator: "\n")) }
        let starting = Set(anchors.map(\.id))
        let named = starting.union(owned.map(\.id))
        let requested = words(([question.feel] + question.traits).joined(separator: " "))
        for index in items.indices { items[index].assess(requested, anchors: anchors, named: named, plan: plan, copy: copy) }
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        let chosen = starting.union(selected.map(\.id))
        let custom = Outfit(name: copy.core("Your selection"), english: "", pieces: items.filter { chosen.contains($0.id) })
        if custom.conflicts { return .asking(copy.core("Choose one piece per slot, or a one-piece instead of a top and bottoms.")) }
        let budget = question.budget?.amount
        func rows(_ quotes: [Quote], asking: String? = nil) -> Answer {
            let notice = copy.usesLocalizedProse
                ? saved.compactMap { $0 }.min().map { copy.core("Clothing and shops · Saved reference from %@. Check prices and stock in game.", copy.stamp($0)) }
                : CatalogueReader.savedNotice("Clothing and shops", dates: saved, check: "Check prices and stock in game.")
            return Answer(notes: notes, notice: notice,
                   question: asking, alone: false, looks: quotes.map { $0.row(copy: copy) })
        }
        if !selected.isEmpty { return rows([Quote(custom, currency: currency, budget: budget)]) }
        let table = try await reader.furnitureReference("outfit-sets", language: language)
        saved.append(table?.savedAt)
        let sets = Outfit.published(table?.table, items: byID, language: language)
        if sets.isEmpty { notes.append(copy.core("Published sets unavailable.")) }
        let possible = sets.filter { starting.isSubset(of: $0.pieces.map(\.id)) }
        if let name = question.setName {
            let key = RecipeGuide.catalogueNameKey(name)
            let exact = sets.filter { [$0.name, $0.english].map(RecipeGuide.catalogueNameKey).contains(key) }
            let matches = exact.isEmpty ? sets.filter {
                RecipeGuide.catalogueNameKey($0.name).contains(key) || RecipeGuide.catalogueNameKey($0.english).contains(key)
            } : exact
            let choices = Set(matches.map(\.name))
            guard choices.count == 1, Set(matches.map(\.english)).count == 1, let choice = choices.first else {
                let options = choices.isEmpty ? Set(sets.map(\.name)) : choices
                let labels = matches.isEmpty ? options : Set(matches.map { "\($0.name) [\($0.english)]" })
                return rows([], asking: copy.core("Which set do you mean? %@", copy.names(labels.sorted())))
            }
            let variants = possible.filter { $0.name == choice }
            if variants.isEmpty { return .asking(copy.core("That set leaves out a starting piece. Choose individual pieces instead.")) }
            return rows(variants.map { Quote($0, currency: currency, budget: budget) })
        }
        var quotes = suggestions(possible, words: requested, anchors: anchors, budget: budget, currency: currency)
        let suggested = !quotes.isEmpty
        let mixed = mix(items, anchors: custom.pieces, winter: requested.contains("winter"), budget: budget, currency: currency, copy: copy)
        if mixed.pieces.count > anchors.count {
            quotes.append(Quote(mixed, currency: currency, budget: budget, suggestion: true))
        } else if !suggested {
            return rows([], asking: copy.core("Try a style, color, material, a starting piece or another budget."))
        }
        return rows(quotes)
    }
}
