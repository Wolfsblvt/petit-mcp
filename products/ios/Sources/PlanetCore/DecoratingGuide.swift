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

    /// One furniture piece with the catalogue facts a suggestion or a look shows.
    public struct Piece: Sendable, Identifiable {
        public let id, name: String
        /// The set it belongs to, in the game language where the catalogue has one.
        public let set: String?
        public let kind, place: String
        public let size: String?
        public let colors, materials, sources: [String]
        public let craftable: Bool
        public let craftingMaterials: String?
        public let prices: [FurniturePrice]
        let lines: [String]

        public func displayPlace(copy: AdviceLanguage) -> String {
            copy.usesLocalizedProse ? copy.core(place) : (place == "either" ? "room or garden" : place)
        }
    }

    /// Standing shop prices for the pieces still missing, and how far a budget goes when one was given.
    public struct Costs: Sendable {
        public struct Total: Sendable, Identifiable {
            public let currency: String
            public let amount: Decimal
            public var id: String { currency }
        }

        /// The cheapest pieces first, spending only the currency the player named.
        public struct Coverage: Sendable {
            public let pieces, spent, left: Int
            public let unit: String
            public let covered, beyond, unpriced: [String]
        }

        public let totals: [Total]
        public let unpriced: [String]
        public let coverage: Coverage?

        /// The totals and budget coverage as sentences, shared by the screen and Sprout.
        public var lines: [String] { lines(copy: .tool) }

        public func lines(copy: AdviceLanguage) -> [String] {
            var lines = totals.map { copy.core("Standing shop total · %@ %@", $0.amount, $0.currency) }
            if !unpriced.isEmpty { lines.append(copy.core("Without a standing shop price · %@", copy.names(unpriced))) }
            guard let coverage else { return lines }
            let unit = coverage.unit
            lines.append(copy.core("Budget covers %@ of %@ · %@ %@ spent · %@ %@ left", coverage.covered.count, coverage.pieces, coverage.spent, unit, coverage.left, unit))
            if !coverage.covered.isEmpty { lines.append(copy.core("Cheapest first · %@", copy.names(coverage.covered))) }
            if !coverage.beyond.isEmpty { lines.append(copy.core("Beyond budget · %@", copy.names(coverage.beyond))) }
            if !coverage.unpriced.isEmpty { lines.append(copy.core("No standing price in %@ · %@", unit, copy.names(coverage.unpriced))) }
            return lines
        }
    }

    /// A published set that suits the question, with Sprout's reasons kept apart from the catalogue's facts.
    public struct SetIdea: Sendable, Identifiable {
        /// The catalogue's set name, which opens the set as a look.
        public let id: String
        public let name: String
        public let fitting, pieces: Int
        public let reasons: [String]
        public let colors, materials, sources: String
        /// Fitting pieces the player did not name as owned. Nil when none of them was named.
        public let missing: Int?
        public let costs: Costs?

        func lines(copy: AdviceLanguage) -> [String] {
            var lines = [copy.core("Set · %@ · %@ of %@ pieces fit", name, fitting, pieces),
                         copy.core("Why I suggest it · %@", reasons.joined(separator: " · ")),
                         copy.core("Catalogue · %@ · %@ · %@", colors, materials, sources)]
            if let missing { lines.append(copy.core("Missing · %@ of %@ fitting pieces", missing, fitting)) }
            return lines + (costs?.lines(copy: copy) ?? [])
        }
    }

    public struct PieceIdea: Sendable, Identifiable {
        public let piece: Piece
        public let reasons: [String]
        public var id: String { piece.id }

        func lines(copy: AdviceLanguage) -> [String] { [copy.core("Why I suggest it · %@", reasons.joined(separator: " · "))] + piece.lines }
    }

    /// An opened set or the pieces the player chose, checked against what they said they own.
    public struct Look: Sendable {
        public enum Entry: Sendable, Identifiable {
            case leftOut(id: String, name: String, reason: String)
            case piece(Piece, have: Bool)

            public var id: String {
                switch self {
                case .leftOut(let id, _, _): return id
                case .piece(let piece, _): return piece.id
                }
            }

            func lines(copy: AdviceLanguage) -> [String] {
                switch self {
                case .leftOut(_, let name, let reason): return [copy.core("Left out · %@ · %@", name, reason)]
                case .piece(let piece, let have): return [have ? copy.core("Have") : copy.core("Missing")] + piece.lines
                }
            }
        }

        public let set: String?
        public let setPieces: Int
        public let reasons: [String]
        /// Names that matched no piece or several.
        public let questions: [String]
        public let entries: [Entry]
        public let outside: [String]
        public let missing, fitting: Int
        public let costs: Costs?
        public let craftingMaterials: [String]

        func lines(copy: AdviceLanguage) -> [String] {
            var lines: [String] = []
            if let set {
                lines.append(copy.core("Set · %@ · %@ pieces", set, setPieces))
                if !reasons.isEmpty { lines.append(copy.core("Why I suggest it · %@", reasons.joined(separator: " · "))) }
            }
            lines += questions
            guard !entries.isEmpty else { return lines }
            lines += entries.flatMap { $0.lines(copy: copy) }
            if !outside.isEmpty { lines.append(copy.core("Owned outside this look · %@", copy.names(outside))) }
            lines.append(copy.core("Missing · %@ of %@ fitting pieces", missing, fitting))
            return lines + (costs?.lines(copy: copy) ?? []) + craftingMaterials
        }
    }

    /// One decorating answer as rows. The decorating screen draws them and Sprout says `text`.
    public struct Answer: Sendable {
        public static let caveat = "My suggestions use names, colours and materials. The catalogue lists no style. Room and garden fit is a guess from kind and slot. Check placement and rotating shelves in game."
        public static let source = "Miracle Parade · https://api.miracleparade.com/v1/furniture?langs=eng · " + ReferenceTable.source("shops").absoluteString

        /// The words, place, size and budget as understood.
        public let asked: [String]
        /// What could not be read or matched.
        public let warnings: [String]
        /// Set when a saved copy of a table answered instead of the source.
        public let notice: String?
        /// A question back to the player in place of suggestions.
        public let question: String?
        public let sets: [SetIdea]
        public let ideas: [PieceIdea]
        public let look: Look?
        public let rating: [String]
        let hint: String?

        public var text: String { text(copy: .tool) }

        public func text(copy: AdviceLanguage) -> String {
            var lines = asked + warnings
            if let notice { lines.append(notice) }
            if let look { lines += look.lines(copy: copy) } else { lines += sets.flatMap { $0.lines(copy: copy) } + ideas.flatMap { $0.lines(copy: copy) } }
            if let question { lines.append(question) }
            lines += rating
            if let hint { lines.append(hint) }
            return (lines + [copy.core(Self.caveat), Self.source]).joined(separator: "\n")
        }
    }

    /// The feels, colours and materials the planner reads, for a screen that offers them as choices.
    public static var feelChoices: [String] { DecoratingReading.feelChoices }
    public static var colorChoices: [String] { DecoratingReading.colorChoices }
    public static var materialChoices: [String] { DecoratingReading.materialChoices }
    /// The currencies a decorating budget can be given in.
    public static let budgetCurrencies = ["Dough", "Footprint", "Bazaar Jelly"]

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
    public static func report(_ question: Question, using reader: CatalogueReader, copy: AdviceLanguage = .tool) async throws -> String {
        try await answer(question, using: reader, copy: copy).text(copy: copy)
    }

    /// The same comparison as rows, for the decorating screen.
    public static func answer(_ question: Question, using reader: CatalogueReader, copy: AdviceLanguage = .tool) async throws -> Answer {
        let table = try await reader.furnitureTable(language: question.language)
        let ratingLanguage = copy == .player ? GameLanguage.preferred([PlayerLanguage.identifier]).rawValue : "eng"
        let rating = question.homeRating ? try await reader.furnitureReference("home-rating", language: ratingLanguage) : nil
        let upgrades = question.homeRating ? try await reader.furnitureReference("upgrades", language: question.language) : nil
        let pieces = table.pieces
        let sets = Dictionary(grouping: pieces.filter { $0.theme != nil }, by: { $0.theme ?? "" })
        let available = Set(pieces.map(\.kind).filter { !$0.isEmpty })
        var named: [(word: String, pieces: Set<String>)] = []
        var asked: [String] = []
        var warnings: [String] = []
        if !question.feel.isEmpty { asked.append(copy.core("Your words · %@", question.feel)) }
        if let place = question.place {
            if copy.usesLocalizedProse {
                asked.append(place == "room" ? copy.core("For the room") : copy.core("For the garden"))
            } else { asked.append("For the " + place) }
        }
        if let limit = question.maxSize { asked.append(copy.core("Up to %@ either way round", limit.label)) }
        if let budget = question.budget {
            asked.append(copy.core("Budget · %@ %@", budget.amount, GameMoney.name(budget.currency, language: question.language)))
        }
        for kind in question.kinds {
            let matching = ItemKind.pieces(kind, in: pieces)
            if matching.isEmpty {
                warnings.append(copy.core("No kind named “%@”. Known kinds · %@", kind, copy.names(available.sorted().map { copy.core($0) })))
            } else if !named.contains(where: { $0.word == kind }) {
                named.append((kind, matching))
            }
        }
        if !table.pricesAvailable { warnings.append(copy.core("Couldn’t read the shop table. Prices and budget coverage are unknown.")) }
        if question.homeRating, rating == nil { warnings.append(copy.core("Couldn’t read the Home Rating table.")) }
        let owned = resolve(question.have, in: pieces, warnings: &warnings, copy: copy)
        let isLook = question.setName != nil || !question.pieces.isEmpty
        var materials: CraftGuide.Materials?
        if isLook, pieces.contains(where: \.craftable) {
            materials = try? await CraftGuide.materials(language: question.language, using: reader)
            try Task.checkCancellation()
        }
        let guide = Self(question: question, pieces: pieces, sets: sets, reading: .init(question, pieces: pieces),
                         asked: named, askedPieces: named.reduce(into: Set<String>()) { $0.formUnion($1.pieces) }, rating: rating?.table,
                         houses: upgrades.map { BiggerProject.houseLines($0.table, language: question.language, copy: copy) } ?? [],
                         pricesAvailable: table.pricesAvailable, owned: owned, materials: materials)
        let saved = [table.savedAt, rating?.savedAt, upgrades?.savedAt]
        let notice = copy.usesLocalizedProse
            ? saved.compactMap { $0 }.min().map { copy.core("Furniture and shops · Saved reference from %@. Check prices and shelves in game.", copy.stamp($0)) }
            : CatalogueReader.savedNotice("Furniture and shops", dates: saved, check: "Check prices and shelves in game.")
        if isLook {
            let result = guide.look(copy: copy)
            return Answer(asked: asked, warnings: warnings, notice: notice, question: result.question, sets: [], ideas: [],
                          look: result.look, rating: result.rating, hint: nil)
        }
        let result = guide.ideas(copy: copy)
        return Answer(asked: asked, warnings: warnings + result.unmet, notice: notice, question: result.question, sets: result.sets,
                      ideas: result.ideas, look: nil, rating: result.rating, hint: result.hint)
    }

    /// The evaluator only looks inside the home, so a garden fence is no cheap way to a better rating.
    private var wantedPlace: String? {
        question.place ?? (question.homeRating && question.setName == nil && question.pieces.isEmpty ? "room" : nil)
    }

    private func exclusion(_ piece: FurniturePiece, checkKind: Bool = true, copy: AdviceLanguage = .tool) -> String? {
        if let place = wantedPlace, piece.place != place && piece.place != "either" {
            if copy.usesLocalizedProse { return piece.place == "room" ? copy.core("suits a room") : copy.core("suits a garden") }
            return "suits a " + piece.place
        }
        if checkKind, !askedPieces.isEmpty && !askedPieces.contains(piece.id) { return copy.core("another kind") }
        if let limit = question.maxSize, let size = piece.size, !size.fits(limit) { return copy.core("too big") }
        return nil
    }

    private func row(_ piece: FurniturePiece, copy: AdviceLanguage) -> Piece {
        let label = copy == .player ? GameNames().playerName(piece.id, fallback: piece.name) : "\(piece.name) [\(piece.id)]"
        var facts = [label]
        if let theme = (copy.usesLocalizedProse ? piece.displayTheme : nil) ?? piece.theme { facts.append(theme) }
        if !piece.kind.isEmpty { facts.append(copy.core(piece.kind)) }
        facts.append(copy.core(piece.place))
        if let size = piece.size { facts.append(size.label) }
        else if question.maxSize != nil { facts.append(copy.core("size unknown")) }
        facts += (piece.colors + piece.materials).map { copy.core($0) }
        let craftingMaterials: String?
        if piece.craftable, let materials, let needs = materials.designs[piece.id] {
            craftingMaterials = materials.line(needs)
        } else {
            craftingMaterials = nil
        }
        if piece.craftable {
            facts.append(craftingMaterials.map { copy.core("craft from %@", $0) } ?? copy.core("craftable · ask plan_furniture for materials"))
        }
        if !piece.sources.isEmpty { facts.append(piece.sources.joined(separator: ", ")) }
        return Piece(id: piece.id, name: piece.name, set: piece.displayTheme ?? piece.theme, kind: piece.kind, place: piece.place,
                     size: piece.size?.label, colors: piece.colors, materials: piece.materials, sources: piece.sources,
                     craftable: piece.craftable, craftingMaterials: craftingMaterials, prices: piece.prices,
                     lines: [facts.joined(separator: " · ")] + piece.prices.map { price in
                         "  " + (copy.usesLocalizedProse ? price.shop + " · " + price.presentation(copy: copy) : price.line())
                     })
    }

    private func ideas(copy: AdviceLanguage) -> (question: String?, sets: [SetIdea], ideas: [PieceIdea], rating: [String], hint: String?, unmet: [String]) {
        let needsMatch = reading.understood || sets.keys.contains(where: reading.names)
            || pieces.contains { $0.displayTheme.map(reading.names) == true }
        guard needsMatch || question.place != nil || !askedPieces.isEmpty || question.budget != nil else {
            return (copy.core("How should the room or garden feel? Try cozy cottage, or name a colour, material or piece."), [], [],
                    (rating.map { HomeRating.rules($0, copy: copy) } ?? []) + houses, nil, [])
        }
        var ranked: [(theme: String, fit: [FurniturePiece], score: Double, reasons: [String])] = []
        for (theme, members) in sets {
            let fitting = members.filter { exclusion($0, checkKind: false) == nil }
            guard !fitting.isEmpty, askedPieces.isEmpty || members.contains(where: { askedPieces.contains($0.id) }) else { continue }
            let match = reading.match(reading.names(theme) ? theme : members.first?.displayTheme ?? theme, pieces: members, copy: copy)
            guard !needsMatch || match.score > 0 else { continue }
            var reasons = match.reasons
            if let place = wantedPlace {
                if copy.usesLocalizedProse {
                    reasons.append(place == "room" ? copy.core("%@ of %@ pieces suit a room", fitting.count, members.count)
                        : copy.core("%@ of %@ pieces suit a garden", fitting.count, members.count))
                } else {
                    reasons.append("\(fitting.count) of \(members.count) pieces suit a \(place)")
                }
            }
            let includes = fitting.filter { askedPieces.contains($0.id) }.map(\.name)
            if !includes.isEmpty { reasons.append(copy.core("includes %@", copy.names(includes))) }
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
        let have = Set(owned.map(\.id))
        let shown = Set(ranked.prefix(3).map(\.theme))
        var suggested: [SetIdea] = []
        for set in ranked.prefix(3) {
            let members = sets[set.theme] ?? []
            let missing = set.fit.filter { !have.contains($0.id) }
            suggested.append(SetIdea(id: set.theme, name: members.first?.displayTheme ?? set.theme, fitting: set.fit.count,
                                     pieces: members.count, reasons: set.reasons,
                                     colors: palette(members.flatMap(\.colors), limit: 3, copy: copy),
                                     materials: palette(members.flatMap(\.materials), limit: 3, copy: copy),
                                     sources: palette(members.flatMap(\.sources), limit: 4),
                                     missing: missing.count != set.fit.count ? missing.count : nil, costs: costs(missing)))
        }
        var suggestions: [(piece: FurniturePiece, match: DecoratingReading.Match, price: Int?)] = []
        for piece in pieces where exclusion(piece) == nil && !have.contains(piece.id) {
            if let theme = piece.theme, shown.contains(theme) { continue }
            let price = question.budget.flatMap { piece.standingPrice(in: $0.currency)?.amount }
            if let budget = question.budget, let price, price > budget.amount { continue }
            let match = reading.match(piece, asked: asked.map(\.word), copy: copy)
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
        var chosen: [PieceIdea] = []
        var taken = Set<String>()
        var unmet: [String] = []
        // Someone who asks for a chair, a shelf and a lantern sees one of each before a second chair.
        for (word, ids) in asked {
            let fitting = suggestions.filter { ids.contains($0.piece.id) }
            if let idea = fitting.first(where: { !taken.contains($0.piece.id) }) {
                taken.insert(idea.piece.id)
                if let theme = idea.piece.theme { perSet[theme, default: 0] += 1 }
                let plain = reading.understood ? copy.core("the kind you asked for; nothing in the catalogue ties it to the mood")
                    : copy.core("the kind you asked for")
                chosen.append(PieceIdea(piece: row(idea.piece, copy: copy), reasons: idea.match.reasons.isEmpty ? [plain] : idea.match.reasons))
            } else if fitting.isEmpty, !ranked.prefix(3).contains(where: { set in set.fit.contains { ids.contains($0.id) } }) {
                unmet.append(word)
            }
        }
        for idea in suggestions where chosen.count < 5 && !taken.contains(idea.piece.id) && (idea.match.score > 0 || !reading.understood) {
            // The cheapest pieces are often all fences. A small budget should still show more than one kind.
            if question.budget != nil, askedPieces.isEmpty {
                perKind[idea.piece.kind, default: 0] += 1
                if perKind[idea.piece.kind, default: 0] > 2 { continue }
            }
            if let theme = idea.piece.theme {
                guard perSet[theme, default: 0] < 2 else { continue }
                perSet[theme, default: 0] += 1
            }
            chosen.append(PieceIdea(piece: row(idea.piece, copy: copy),
                                    reasons: idea.match.reasons.isEmpty ? [copy.core(idea.piece.kind)] : idea.match.reasons))
        }
        let rules = (rating.map { HomeRating.rules($0, copy: copy) } ?? []) + houses
        if suggested.isEmpty && chosen.isEmpty && unmet.isEmpty {
            return (copy.core("No match. Try another colour, material or kind, or open a set by name."), [], [], rules, nil, [])
        }
        return (nil, suggested, chosen, rules,
                copy.core("Open a set with set_name or choose pieces by name or ID. Pass have to see what’s missing."),
                unmet.isEmpty ? [] : [copy.core("Nothing fits the place, size or budget for %@.", copy.names(unmet))])
    }

    private func palette(_ values: [String], limit: Int, copy: AdviceLanguage = .tool) -> String {
        let counts = Dictionary(grouping: values, by: { $0 }).mapValues(\.count)
        let sorted = counts.keys.sorted { a, b in
            counts[a] != counts[b] ? counts[a, default: 0] > counts[b, default: 0] : a < b
        }
        return copy.names(sorted.prefix(limit).map { "\(copy.core($0)) (\(counts[$0, default: 0]))" })
    }

    private static func resolve(_ names: [String], in pieces: [FurniturePiece], warnings: inout [String], copy: AdviceLanguage) -> [FurniturePiece] {
        var found: [FurniturePiece] = []
        for name in names {
            let key = RecipeGuide.catalogueNameKey(name)
            let exact = pieces.filter { $0.id == name || [$0.name, $0.english].map(RecipeGuide.catalogueNameKey).contains(key) }
            if exact.count == 1, let piece = exact.first {
                found.append(piece)
            } else {
                let choices = exact.isEmpty ? pieces.filter {
                    GameNames.finds(key, in: [$0.name], aliases: [$0.english])
                } : exact
                let options = choices.prefix(6).map { "\($0.name) [\($0.id)]" }.joined(separator: ", ")
                warnings.append(copy.core("Which piece did you mean by “%@”? %@", name, options))
            }
        }
        return found
    }

    private func look(copy: AdviceLanguage) -> (question: String?, look: Look?, rating: [String]) {
        var chosen: [FurniturePiece] = []
        var title: String?
        var setPieces = 0
        var reasons: [String] = []
        if let name = question.setName {
            let key = RecipeGuide.catalogueNameKey(name)
            let aliases = sets.mapValues { members in
                [members.first?.theme, members.first?.displayTheme].compactMap { $0 }.map(RecipeGuide.catalogueNameKey)
            }
            let exact = sets.keys.filter { aliases[$0]?.contains(key) == true }
            let close = sets.keys.filter { theme in
                GameNames.finds(key, in: [sets[theme]?.first?.displayTheme], aliases: [sets[theme]?.first?.theme])
                    || aliases[theme]?.contains { GameNames.containsWords(key, query: $0) } == true
            }
            let options = exact.isEmpty ? close : exact
            guard options.count == 1, let theme = options.first, let members = sets[theme] else {
                let choices = options.isEmpty ? Array(sets.keys) : options
                return (copy.core("Which set did you mean by “%@”? %@", name, copy.names(choices.sorted())), nil, [])
            }
            chosen = members
            title = members.first?.displayTheme ?? theme
            setPieces = members.count
            if !question.feel.isEmpty { reasons = reading.match(theme, pieces: members, copy: copy).reasons }
        }
        var questions: [String] = []
        chosen += Self.resolve(question.pieces, in: pieces, warnings: &questions, copy: copy)
        guard !chosen.isEmpty else {
            return (nil, Look(set: title, setPieces: setPieces, reasons: reasons, questions: questions, entries: [],
                              outside: [], missing: 0, fitting: 0, costs: nil, craftingMaterials: []), [])
        }
        let have = Set(owned.map(\.id))
        var seen = Set<String>()
        var fitting: [FurniturePiece] = []
        var entries: [Look.Entry] = []
        for piece in chosen where seen.insert(piece.id).inserted {
            if let reason = exclusion(piece, copy: copy) {
                entries.append(.leftOut(id: piece.id, name: piece.name, reason: reason))
                continue
            }
            fitting.append(piece)
            entries.append(.piece(row(piece, copy: copy), have: have.contains(piece.id)))
        }
        let outside = owned.filter { !seen.contains($0.id) }
        let missing = fitting.filter { !have.contains($0.id) }
        let look = Look(set: title, setPieces: setPieces, reasons: reasons, questions: questions, entries: entries,
                        outside: outside.map(\.name), missing: missing.count, fitting: fitting.count, costs: costs(missing), craftingMaterials: craftingMaterials(missing))
        return (nil, look, rating.map { HomeRating.lines($0, pieces: fitting, copy: copy) } ?? [])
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
    private func costs(_ pieces: [FurniturePiece]) -> Costs? {
        guard pricesAvailable, !pieces.isEmpty else { return nil }
        var totals: [String: Decimal] = [:]
        var unpriced: [String] = []
        for piece in pieces {
            if let price = piece.standingPrice() {
                totals[price.displayCurrency ?? price.currency, default: 0] += Decimal(price.amount)
            } else {
                unpriced.append(piece.name)
            }
        }
        let rows = totals.keys.sorted().map { Costs.Total(currency: $0, amount: totals[$0, default: 0]) }
        guard let budget = question.budget else { return Costs(totals: rows, unpriced: unpriced, coverage: nil) }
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
        let coverage = Costs.Coverage(pieces: pieces.count, spent: budget.amount - left, left: left,
                                      unit: GameMoney.name(budget.currency, language: question.language),
                                      covered: covered, beyond: beyond, unpriced: other.map(\.name))
        return Costs(totals: rows, unpriced: unpriced, coverage: coverage)
    }
}
