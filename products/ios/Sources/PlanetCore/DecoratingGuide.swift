import Foundation

/// A read-only decorating question. Ownership comes only from the pieces the player names.
public struct DecoratingGuide: Sendable {
    public struct Size: Sendable {
        let width, depth: Double

        public init?(text: String) {
            let pattern = #"^([0-9]+(?:\.[0-9]+)?)\s*[x×*]\s*([0-9]+(?:\.[0-9]+)?)$"#
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard value.range(of: pattern, options: .regularExpression) != nil else { return nil }
            let parts = value.split { "x×*".contains($0) }.compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard parts.count == 2, parts.allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
            self.init(width: parts[0], depth: parts[1])
        }

        init(width: Double, depth: Double) {
            self.width = width
            self.depth = depth
        }

        func fits(_ limit: Size) -> Bool {
            min(width, depth) <= min(limit.width, limit.depth) && max(width, depth) <= max(limit.width, limit.depth)
        }

        var label: String {
            [width, depth].map { $0.formatted(.number.grouping(.never)) }.joined(separator: "×")
        }
    }

    public struct Budget: Sendable {
        let amount: Int
        let currency: String

        public init?(amount: Int, currency: String) {
            guard (1...1_000_000_000).contains(amount), let currency = DecoratingReading.currency(currency) else { return nil }
            self.amount = amount
            self.currency = currency
        }
    }

    public struct Question: Sendable {
        public var language = "eng"
        public var feel = ""
        public var place: String?
        public var colors: [String] = []
        public var materials: [String] = []
        public var kinds: [String] = []
        public var maxSize: Size?
        public var budget: Budget?
        public var setName: String?
        public var pieces: [String] = []
        public var have: [String] = []
        public var homeRating = false

        public init() {}

        public mutating func setTraits(colors: [String], materials: [String]) -> Bool {
            self.colors = colors.compactMap(DecoratingReading.color)
            self.materials = materials.compactMap(DecoratingReading.material)
            return self.colors.count == colors.count && self.materials.count == materials.count
        }
    }

    private let question: Question
    private let pieces: [FurniturePiece]
    private let sets: [String: [FurniturePiece]]
    private let reading: DecoratingReading
    /// The pieces behind each kind the player named, in their order.
    private let asked: [(word: String, pieces: Set<String>)]
    private let askedPieces: Set<String>
    private let rating: CatalogueValue?
    private let houses: [String]
    private let pricesAvailable: Bool
    private let owned: [FurniturePiece]
    /// Read only for one chosen look.
    private let materials: CraftGuide.Materials?

    /// Compare one question with the whole public furniture and shop tables on this device.
    public static func report(_ question: Question, using reader: CatalogueReader) async throws -> String {
        let table = try await reader.furnitureTable(language: question.language)
        let rating = question.homeRating ? try await reader.furnitureReference("home-rating") : nil
        let upgrades = question.homeRating ? try await reader.furnitureReference("upgrades", language: question.language) : nil
        let pieces = table.pieces
        let sets = Dictionary(grouping: pieces.filter { $0.theme != nil }, by: { $0.theme ?? "" })
        let available = Set(pieces.map(\.kind).filter { !$0.isEmpty })
        var named: [(word: String, pieces: Set<String>)] = []
        var lines: [String] = []
        if !question.feel.isEmpty { lines.append("Your words · " + question.feel) }
        if let place = question.place { lines.append("For the " + place) }
        if let limit = question.maxSize { lines.append("Up to \(limit.label) either way round") }
        if let budget = question.budget {
            lines.append("Budget · \(budget.amount) \(GameMoney.name(budget.currency, language: question.language))")
        }
        for kind in question.kinds {
            let matching = ItemKind.pieces(kind, in: pieces)
            if matching.isEmpty {
                lines.append("No kind named “\(kind)”. Known kinds · " + available.sorted().joined(separator: ", "))
            } else if !named.contains(where: { $0.word == kind }) {
                named.append((kind, matching))
            }
        }
        if !table.pricesAvailable { lines.append("Couldn’t read the shop table. Prices and budget coverage are unknown.") }
        if question.homeRating, rating == nil { lines.append("Couldn’t read the Home Rating table.") }
        let owned = resolve(question.have, in: pieces, warnings: &lines)
        let isLook = question.setName != nil || !question.pieces.isEmpty
        var materials: CraftGuide.Materials?
        if isLook, pieces.contains(where: \.craftable) {
            materials = try? await CraftGuide.materials(language: question.language, using: reader)
            try Task.checkCancellation()
        }
        let guide = Self(question: question, pieces: pieces, sets: sets, reading: .init(question, pieces: pieces),
                         asked: named, askedPieces: named.reduce(into: Set<String>()) { $0.formUnion($1.pieces) }, rating: rating,
                         houses: upgrades.map { BiggerProject.houseLines($0, language: question.language) } ?? [], pricesAvailable: table.pricesAvailable, owned: owned,
                         materials: materials)
        if isLook {
            lines += guide.look()
        } else {
            lines += guide.ideas()
        }
        lines.append("My suggestions use names, colours and materials. The catalogue lists no style. Room and garden fit is a guess from kind and slot. Check placement and rotating shelves in game.")
        lines.append("Miracle Parade · https://api.miracleparade.com/v1/furniture?langs=eng · " + ReferenceTable.source("shops").absoluteString)
        return lines.joined(separator: "\n")
    }

    /// The evaluator only looks inside the home, so a garden fence is no cheap way to a better rating.
    private var wantedPlace: String? {
        question.place ?? (question.homeRating && question.setName == nil && question.pieces.isEmpty ? "room" : nil)
    }

    private func exclusion(_ piece: FurniturePiece, checkKind: Bool = true) -> String? {
        if let place = wantedPlace, piece.place != place && piece.place != "either" { return "suits a " + piece.place }
        if checkKind, !askedPieces.isEmpty && !askedPieces.contains(piece.id) { return "another kind" }
        if let limit = question.maxSize, let size = piece.size, !size.fits(limit) { return "too big" }
        return nil
    }

    private func details(_ piece: FurniturePiece) -> [String] {
        var facts = [piece.name + " [\(piece.id)]"]
        if let theme = piece.theme { facts.append(theme) }
        if !piece.kind.isEmpty { facts.append(piece.kind) }
        facts.append(piece.place)
        if let size = piece.size { facts.append(size.label) }
        else if question.maxSize != nil { facts.append("size unknown") }
        facts += piece.colors + piece.materials
        if piece.craftable {
            if let materials, let needs = materials.designs[piece.id] { facts.append("craft from " + materials.line(needs)) }
            else { facts.append("craftable · ask plan_furniture for materials") }
        }
        if !piece.sources.isEmpty { facts.append(piece.sources.joined(separator: ", ")) }
        return [facts.joined(separator: " · ")] + piece.prices.map { "  " + $0.line() }
    }

    private func ideas() -> [String] {
        let needsMatch = reading.understood || sets.keys.contains(where: reading.names)
            || pieces.contains { $0.displayTheme.map(reading.names) == true }
        guard needsMatch || question.place != nil || !askedPieces.isEmpty || question.budget != nil else {
            return ["How should the room or garden feel? Try cozy cottage, or name a colour, material or piece."]
                + (rating.map(HomeRating.rules) ?? []) + houses
        }
        var ranked: [(theme: String, fit: [FurniturePiece], score: Double, reasons: [String])] = []
        for (theme, members) in sets {
            let fitting = members.filter { exclusion($0, checkKind: false) == nil }
            guard !fitting.isEmpty, askedPieces.isEmpty || members.contains(where: { askedPieces.contains($0.id) }) else { continue }
            let match = reading.match(reading.names(theme) ? theme : members.first?.displayTheme ?? theme, pieces: members)
            guard !needsMatch || match.score > 0 else { continue }
            var reasons = match.reasons
            if let place = wantedPlace { reasons.append("\(fitting.count) of \(members.count) pieces suit a \(place)") }
            let includes = fitting.filter { askedPieces.contains($0.id) }.map(\.name)
            if !includes.isEmpty { reasons.append("includes " + includes.joined(separator: ", ")) }
            ranked.append((theme, fitting, match.score * Double(fitting.count) / Double(members.count), reasons))
        }
        ranked.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.fit.count != $1.fit.count { return $0.fit.count > $1.fit.count }
            return $0.theme < $1.theme
        }
        if let budget = question.budget {
            // Two sets the budget can start, then the best one it cannot, which the player may craft or earn instead.
            let starts = ranked.filter { set in
                set.fit.contains { ($0.standingPrice(in: budget.currency)?.amount ?? .max) <= budget.amount }
            }
            let themes = Set(starts.map(\.theme))
            let others = ranked.filter { !themes.contains($0.theme) }
            ranked = Array(starts.prefix(2))
            ranked += others.prefix(1)
            ranked += starts.dropFirst(2)
            ranked += others.dropFirst(1)
        }
        var lines: [String] = []
        let have = Set(owned.map(\.id))
        let shown = Set(ranked.prefix(3).map(\.theme))
        for set in ranked.prefix(3) {
            let members = sets[set.theme] ?? []
            let display = members.first?.displayTheme ?? set.theme
            lines.append("Set · \(display) · \(set.fit.count) of \(members.count) pieces fit")
            lines.append("Why I suggest it · " + set.reasons.joined(separator: " · "))
            lines.append("Catalogue · " + palette(members.flatMap(\.colors), limit: 3)
                         + " · " + palette(members.flatMap(\.materials), limit: 3)
                         + " · " + palette(members.flatMap(\.sources), limit: 4))
            let missing = set.fit.filter { !have.contains($0.id) }
            if missing.count != set.fit.count { lines.append("Missing · \(missing.count) of \(set.fit.count) fitting pieces") }
            lines += costs(missing)
        }
        var suggestions: [(piece: FurniturePiece, match: DecoratingReading.Match, price: Int?)] = []
        for piece in pieces where exclusion(piece) == nil && !have.contains(piece.id) {
            if let theme = piece.theme, shown.contains(theme) { continue }
            let price = question.budget.flatMap { piece.standingPrice(in: $0.currency)?.amount }
            if let budget = question.budget, let price, price > budget.amount { continue }
            let match = reading.match(piece, asked: asked.map(\.word))
            if match.score > 0 || !askedPieces.isEmpty || (price != nil && !reading.understood) { suggestions.append((piece, match, price)) }
        }
        suggestions.sort {
            // With a budget, what the player can buy comes before what has no price in that currency.
            if question.budget != nil, ($0.price == nil) != ($1.price == nil) { return $0.price != nil }
            if $0.match.score != $1.match.score { return $0.match.score > $1.match.score }
            return ($0.price ?? 0, $0.piece.name) < ($1.price ?? 0, $1.piece.name)
        }
        var perSet: [String: Int] = [:]
        var perKind: [String: Int] = [:]
        var taken = Set<String>()
        var unmet: [String] = []
        // Someone who asks for a chair, a shelf and a lantern sees one of each before a second chair.
        for (word, ids) in asked {
            let fitting = suggestions.filter { ids.contains($0.piece.id) }
            if let idea = fitting.first(where: { !taken.contains($0.piece.id) }) {
                taken.insert(idea.piece.id)
                if let theme = idea.piece.theme { perSet[theme, default: 0] += 1 }
                let plain = reading.understood ? "the kind you asked for; nothing in the catalogue ties it to the mood"
                    : "the kind you asked for"
                lines.append("Why I suggest it · " + (idea.match.reasons.isEmpty ? plain : idea.match.reasons.joined(separator: " · ")))
                lines += details(idea.piece)
            } else if fitting.isEmpty, !ranked.prefix(3).contains(where: { set in set.fit.contains { ids.contains($0.id) } }) {
                unmet.append(word)
            }
        }
        var count = taken.count
        for idea in suggestions where count < 5 && !taken.contains(idea.piece.id) && (idea.match.score > 0 || !reading.understood) {
            // The cheapest pieces are often all fences. A small budget should still show more than one kind.
            if question.budget != nil, askedPieces.isEmpty {
                perKind[idea.piece.kind, default: 0] += 1
                if perKind[idea.piece.kind, default: 0] > 2 { continue }
            }
            if let theme = idea.piece.theme {
                guard perSet[theme, default: 0] < 2 else { continue }
                perSet[theme, default: 0] += 1
            }
            count += 1
            let reasons = idea.match.reasons.isEmpty ? [idea.piece.kind] : idea.match.reasons
            lines.append("Why I suggest it · " + reasons.joined(separator: " · "))
            lines += details(idea.piece)
        }
        let rules = (rating.map(HomeRating.rules) ?? []) + houses
        if !unmet.isEmpty { lines.append("Nothing fits the place, size or budget for " + unmet.joined(separator: ", ") + ".") }
        if lines.isEmpty { return ["No match. Try another colour, material or kind, or open a set by name."] + rules }
        lines += rules
        lines.append("Open a set with set_name or choose pieces by name or ID. Pass have to see what’s missing.")
        return lines
    }

    private func palette(_ values: [String], limit: Int) -> String {
        let counts = Dictionary(grouping: values, by: { $0 }).mapValues(\.count)
        let sorted = counts.keys.sorted { a, b in
            counts[a] != counts[b] ? counts[a, default: 0] > counts[b, default: 0] : a < b
        }
        return sorted.prefix(limit).map { "\($0) (\(counts[$0, default: 0]))" }.joined(separator: ", ")
    }

    private static func resolve(_ names: [String], in pieces: [FurniturePiece], warnings: inout [String]) -> [FurniturePiece] {
        var found: [FurniturePiece] = []
        for name in names {
            let key = RecipeGuide.catalogueNameKey(name)
            let exact = pieces.filter { $0.id == name || [$0.name, $0.english].map(RecipeGuide.catalogueNameKey).contains(key) }
            if exact.count == 1, let piece = exact.first {
                found.append(piece)
            } else {
                let choices = exact.isEmpty ? pieces.filter { [$0.name, $0.english].map(RecipeGuide.catalogueNameKey).contains { $0.contains(key) } } : exact
                let options = choices.prefix(6).map { "\($0.name) [\($0.id)]" }.joined(separator: ", ")
                warnings.append("Which piece did you mean by “\(name)”? " + options)
            }
        }
        return found
    }

    private func look() -> [String] {
        var lines: [String] = []
        var chosen: [FurniturePiece] = []
        if let name = question.setName {
            let key = RecipeGuide.catalogueNameKey(name)
            let aliases = sets.mapValues { members in
                [members.first?.theme, members.first?.displayTheme].compactMap { $0 }.map(RecipeGuide.catalogueNameKey)
            }
            let exact = sets.keys.filter { aliases[$0]?.contains(key) == true }
            let close = sets.keys.filter { theme in
                aliases[theme]?.contains { $0.contains(key) || key.contains($0) } == true
            }
            let options = exact.isEmpty ? close : exact
            guard options.count == 1, let theme = options.first, let members = sets[theme] else {
                let choices = options.isEmpty ? Array(sets.keys) : options
                return ["Which set did you mean by “\(name)”? " + choices.sorted().joined(separator: ", ")]
            }
            chosen = members
            let display = members.first?.displayTheme ?? theme
            lines.append("Set · \(display) · \(members.count) pieces")
            if !question.feel.isEmpty {
                let why = reading.match(theme, pieces: members).reasons
                if !why.isEmpty { lines.append("Why I suggest it · " + why.joined(separator: " · ")) }
            }
        }
        chosen += Self.resolve(question.pieces, in: pieces, warnings: &lines)
        guard !chosen.isEmpty else { return lines }
        let have = Set(owned.map(\.id))
        var seen = Set<String>()
        var fitting: [FurniturePiece] = []
        for piece in chosen where seen.insert(piece.id).inserted {
            if let reason = exclusion(piece) {
                lines.append("Left out · \(piece.name) · \(reason)")
                continue
            }
            fitting.append(piece)
            lines.append(have.contains(piece.id) ? "Have" : "Missing")
            lines += details(piece)
        }
        let outside = owned.filter { !seen.contains($0.id) }
        if !outside.isEmpty { lines.append("Owned outside this look · " + outside.map(\.name).joined(separator: ", ")) }
        let missing = fitting.filter { !have.contains($0.id) }
        lines.append("Missing · \(missing.count) of \(fitting.count) fitting pieces")
        lines += costs(missing)
        lines += craftingMaterials(missing)
        if let rating { lines += HomeRating.lines(rating, pieces: fitting) }
        return lines
    }

    /// One of each missing craftable piece, added up for the whole look.
    private func craftingMaterials(_ missing: [FurniturePiece]) -> [String] {
        let craftable = missing.filter(\.craftable)
        guard !craftable.isEmpty else { return [] }
        guard let materials else { return ["Couldn’t read the crafting materials for " + craftable.map(\.name).joined(separator: ", ")] }
        var total: [String: Int] = [:]
        var unlisted: [String] = []
        for piece in craftable {
            guard let needs = materials.designs[piece.id] else { unlisted.append(piece.name); continue }
            total.merge(needs, uniquingKeysWith: +)
        }
        var lines: [String] = []
        if !total.isEmpty {
            lines.append("Materials to craft one of each missing piece · " + materials.line(total))
            lines.append("Each design needs its Inspo Card. Check which ones you have in game.")
        }
        if !unlisted.isEmpty { lines.append("Materials not listed · " + unlisted.joined(separator: ", ")) }
        return lines
    }

    /// Count one standing price per piece and spend only the currency the player named.
    private func costs(_ pieces: [FurniturePiece]) -> [String] {
        guard pricesAvailable, !pieces.isEmpty else { return [] }
        var totals: [String: Decimal] = [:]
        var unpriced: [String] = []
        for piece in pieces {
            if let price = piece.standingPrice() {
                totals[price.displayCurrency ?? price.currency, default: 0] += Decimal(price.amount)
            } else {
                unpriced.append(piece.name)
            }
        }
        var lines = totals.keys.sorted().map { "Standing shop total · \(totals[$0, default: 0]) \($0)" }
        if !unpriced.isEmpty { lines.append("Without a standing shop price · " + unpriced.joined(separator: ", ")) }
        guard let budget = question.budget else { return lines }
        let priced = pieces.compactMap { piece in
            piece.standingPrice(in: budget.currency).map { (piece.name, $0.amount) }
        }.sorted { $0.1 < $1.1 }
        var left = budget.amount
        var covered: [String] = [], beyond: [String] = []
        for (name, amount) in priced {
            if amount <= left {
                left -= amount
                covered.append(name)
            } else {
                beyond.append(name)
            }
        }
        let other = pieces.filter { $0.standingPrice(in: budget.currency) == nil }
        let unit = GameMoney.name(budget.currency, language: question.language)
        lines.append("Budget covers \(covered.count) of \(pieces.count) · \(budget.amount - left) \(unit) spent · \(left) \(unit) left")
        if !covered.isEmpty { lines.append("Cheapest first · " + covered.joined(separator: ", ")) }
        if !beyond.isEmpty { lines.append("Beyond budget · " + beyond.joined(separator: ", ")) }
        if !other.isEmpty { lines.append("No standing price in \(unit) · " + other.map(\.name).joined(separator: ", ")) }
        return lines
    }
}
