import Foundation

/// Looks up public gift preferences independently of the player's roster or inventory.
public struct NeighborGuide: Sendable {
    public static let shared = NeighborGuide(reader: .shared)
    public static let saved = NeighborGuide(reader: .saved)
    let reader: CatalogueReader
    public init(session: URLSession = .shared) { reader = CatalogueReader(session: session) }
    init(reader: CatalogueReader) { self.reader = reader }

    public struct Neighbor: Decodable, Identifiable, Sendable {
        public let id, slug: String
        let name: [String: String]?
        public var title: String { name?["eng"] ?? slug }
        public var bondNames: Set<String> { Set(name?.values.map { $0 } ?? []).union([id, slug, title]) }
        public func title(in language: String) -> String { name?.gameName(language) ?? slug }
    }

    public enum Reaction: String, CaseIterable, Codable, Sendable {
        case loved = "Loved", liked = "Liked", disliked = "Disliked", conflicting = "Conflicting reports"

        public func label(copy: AdviceLanguage) -> String {
            switch self {
            case .loved: copy.core("Loved")
            case .liked: copy.core("Liked")
            case .disliked: copy.core("Disliked")
            case .conflicting: copy.core("Conflicting reports")
            }
        }
    }
    public struct Gift: Decodable, Identifiable, Sendable {
        public let id, title: String
        public let reaction: Reaction
    }

    /// Public candidate facts can support a category clue without establishing an individual reaction.
    public struct Candidate: Sendable {
        public let id, title: String
        public let reaction: Reaction?
        public let traits: [String]

        public init(id: String, title: String, reaction: Reaction?, traits: [String]) {
            self.id = id
            self.title = title
            self.reaction = reaction
            self.traits = traits
        }

        var report: String {
            (["\(title) [\(id)] · \(reaction?.rawValue ?? "Unlisted in the public guide")"] + traits).joined(separator: " · ")
        }
    }

    /// One listed favorite compared to a single planet's dated player counts.
    public struct Favorite: Identifiable, Sendable {
        public let gift: Gift
        public var id: String { gift.id }
        public let count: BagCrop?
        let countIsLater: Bool
        public let needsRecount: Bool
        public let otherVisits: [String]
        let reserved: Int
        public let neededForRecipe: String?
        public let canCount: Bool
        let marketID: String?

        public var canSuggest: Bool {
            (count?.quantity ?? 0) - otherVisits.count > reserved && !countIsLater && !needsRecount && neededForRecipe == nil
        }
        public var usableSurplus: Int { canSuggest ? (count?.quantity ?? 0) - otherVisits.count - reserved : 0 }
        public func detail(localTime: Bool = false, copy: AdviceLanguage = .tool) -> String {
            let plans = (reserved > 0 ? copy.core(" Keep %@ in the bag.", reserved) : "") +
                (otherVisits.isEmpty ? "" : copy.core(" %@ needed for %@.", otherVisits.count, otherVisits.joined(separator: ", ")))
            if !canCount { return copy.core("Couldn’t match the market grade. Check in game.") + plans }
            guard let count else { return copy.core("No count recorded.") + plans }
            let prefix = needsRecount ? copy.core("Recount before packing. ") : ""
            let date = copy.usesLocalizedProse ? copy.stamp(count.observedAt) : (localTime ? count.observedAt.formatted() : count.observedAt.ISO8601Format())
            if countIsLater { return copy.core("Check the count dated after this plan · %@.", date) + plans }
            let recipe = neededForRecipe.map { copy.core(" Keep this stack for %@.", $0) } ?? ""
            return prefix + copy.core("%@ counted · %@ · %@.", count.quantity, date, count.sourceLabel(copy: copy)) + plans + recipe
        }
    }

    /// Dated guide overlap has no item IDs and cannot take part in packing.
    public struct Hints: Sendable {
        fileprivate let likes, avoids: [String]
        fileprivate let caution: String?
        fileprivate let checked: String
        public let guide, wiki: URL

        public var lines: [String] { lines(copy: .tool) }
        public var report: String { report(copy: .tool) }

        public func report(copy: AdviceLanguage) -> String {
            (lines(copy: copy) + [guide.absoluteString, wiki.absoluteString]).joined(separator: "\n")
        }

        public func lines(copy: AdviceLanguage) -> [String] {
            var result: [String] = []
            if !likes.isEmpty { result.append(copy.core("May like · %@", copy.names(likes.map { copy.core($0) }))) }
            if !avoids.isEmpty { result.append(copy.core("May dislike · %@", copy.names(avoids.map { copy.core($0) }))) }
            if let caution { result.append(copy.core(caution)) }
            result.append(copy.core("Community guides compared %@. These clues don’t confirm individual gifts.", checked))
            return result
        }
    }

    private struct Notes: Decodable, Sendable {
        struct Row: Decodable, Sendable {
            let likes, avoids: [String]
            let caution, checked: String?
        }
        let checked: String
        let guide, wiki: URL
        let neighbors: [String: Row]

        static let bundled: Notes? = {
            guard let url = Bundle.module.url(forResource: "gift-hints", withExtension: "json"),
                  let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(Notes.self, from: data)
        }()
    }

    /// Read bundled guidance for an exact English name or slug without contacting the catalogue.
    public static func giftHints(for name: String) -> Hints? {
        let slug = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let notes = Notes.bundled, let row = notes.neighbors[slug] else { return nil }
        return Hints(likes: row.likes, avoids: row.avoids, caution: row.caution, checked: row.checked ?? notes.checked,
                     guide: notes.guide, wiki: notes.wiki.appendingPathComponent(slug, isDirectory: true))
    }

    public struct Visit: Sendable {
        public let neighbor: Neighbor
        public let birthday: String?
        public let gifts: [Gift]
        public let namesUnavailable: Bool
        let marketIDs: [String: String]?
        var syntheticExample = false
        public var candidates: [Candidate] = []
        /// The source's English lines. Clue matching and the assistant read these.
        public var profileFacts: [String] = []
        /// What the source publishes for each line, by its English original, and the language it was read in.
        struct PublishedFact: Sendable { let label, value: [String: String] }
        var publishedFacts: [String: PublishedFact] = [:]
        public internal(set) var language = "eng"
        public var giftSources: [String: String] = [:]
        public var lovedGifts: [Gift] { gifts.filter { $0.reaction == .loved } }
        /// Shopkeepers and other staff have a catalogue page without a gift profile. That differs from tastes nobody has published yet.
        public static let noGiftTastes = "Gift tastes: None in the game data. This character is not one of the residents with gift tastes."
        public var hasGiftTastes: Bool { !profileFacts.contains(Self.noGiftTastes) }

        /// A profile line in the player's language. The source's rare English-only lines say so.
        public func shown(_ fact: String, copy: AdviceLanguage = .player) -> String {
            func own(_ text: String) -> String { Self.translatedHere.contains(text) ? copy.core(text) : text }
            guard let row = publishedFacts[fact], let english = row.value["eng"] else { return own(fact) }
            let label = row.label[language] ?? own(row.label["eng"] ?? "")
            if language != "eng", let value = row.value[language], !value.isEmpty { return "\(label): \(value)" }
            guard language != "eng", !Self.translatedHere.contains(english) else { return "\(label): \(own(english))" }
            return copy.core("%@ (in English): %@", label, english)
        }

        /// Published lines without a translation at the source that this app carries itself.
        private static let translatedHere: Set = [
            noGiftTastes, "Galaxy", "Hexia", "Taffeh", "Encounter",
            "Part of your planet's staff: no Starsea encounter needed.",
            "Joins your planet through a Memo that opens once Glenn's Goods is built.",
            "Met at the beginning of the tutorial"
        ]

        /// The birthday as a day and month, without a year the game doesn't publish.
        public var birthdayTitle: String? {
            guard let parts = birthday?.split(separator: "-").compactMap({ Int($0) }), parts.count == 2 else { return birthday }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            // A leap year keeps 29 February.
            guard let date = calendar.date(from: DateComponents(year: 2024, month: parts[0], day: parts[1])) else { return birthday }
            var style = Date.FormatStyle.dateTime.month(.wide).day().locale(PlayerLanguage.locale)
            style.timeZone = .gmt
            return date.formatted(style)
        }
        public var hints: Hints? {
            syntheticExample ? nil : NeighborGuide.giftHints(for: neighbor.slug)
        }
        public var source: URL? {
            syntheticExample ? nil : URL(string: "https://miracleparade.com/neighbors/")!.appendingPathComponent(neighbor.slug)
        }

        /// Match public dish-type and required ingredient labels to guide clues. Exact reactions remain independent.
        public func cookingAlternatives(in book: DishGuide, plan: PlayGoals, learnedOnly: Bool = false,
                                        at now: Date = .now) -> [CookingAlternative] {
            let notes = syntheticExample ? nil : Notes.bundled?.neighbors[neighbor.slug]
            func categories(_ label: String) -> [String] {
                profileFacts.filter { $0.lowercased().hasPrefix(label + ": ") }.flatMap {
                    $0.dropFirst(label.count + 2).split(whereSeparator: { ",;·".contains($0) }).map(String.init)
                }
            }
            func key(_ value: String) -> String {
                let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return ["dessert": "desserts", "drink": "drinks", "grilled dish": "grilled food",
                        "grilled dishes": "grilled food", "stew": "stews"][normalized] ?? normalized
            }
            let likes = Set(((notes?.likes ?? []) + categories("also likes")).map(key))
            let avoids = Set(((notes?.avoids ?? []) + categories("also dislikes")).map(key))
            var seen = Set<String>()
            return book.dishes.compactMap { dish -> CookingAlternative? in
                guard seen.insert(dish.id).inserted, let name = dish.name, let slug = dish.slug else { return nil }
                // Exact listed gifts are handled by favorites, including explicit dislikes and conflicts.
                guard !gifts.contains(where: { $0.id == dish.id }) else { return nil }
                let types = Set((dish.dishType ?? "").split(whereSeparator: { ",;·".contains($0) }).map { key(String($0)) })
                var traits = types
                for ingredient in dish.ingredients {
                    let label = ingredient.replacingOccurrences(of: #" \((common|uncommon|rare|stellar)\)$"#, with: "", options: .regularExpression)
                    if ["fish", "freshwater fish", "saltwater fish"].contains(label) { traits.insert("dishes containing fish") }
                    if ["seafood", "crab", "lobster", "sea urchin", "shellfish", "shrimp"].contains(label) { traits.insert("dishes containing seafood") }
                    // A required slot that takes a whole fruit class. Named fruits and "Fruit / Flower" stay unmatched.
                    if ["fruit", "red fruit", "yellow fruit", "green fruit", "blue fruit"].contains(label) { traits.insert("fruit dishes") }
                }
                let matched = traits.intersection(likes)
                guard !matched.isEmpty else { return nil }
                let mark = plan.recipeBookEntries.first { $0.recipeID == dish.id }
                let legacy = plan.recipeCollectionEntry(named: name, recipeID: dish.id, uniqueName: book.uniquelyIdentifies(name, as: dish.id))
                let knowledge = PlayGoals.recipeKnowledge(mark, legacy: legacy, at: now)
                guard !learnedOnly || knowledge == .learned else { return nil }
                let sourceLabels = [
                    notes.map { "Community guides compared \($0.checked ?? Notes.bundled?.checked ?? "date unavailable")" },
                    profileFacts.contains(where: { $0.lowercased().hasPrefix("also likes:") || $0.lowercased().hasPrefix("also dislikes:") }) ? "Miracle Parade public Neighbor profile" : nil
                ].compactMap { $0 }
                return CookingAlternative(id: dish.id, title: name, slug: slug, clues: matched.sorted(),
                                          avoidClues: traits.intersection(avoids).sorted(), knowledge: knowledge,
                                          observation: mark, legacy: legacy, conditions: dish.conditions,
                                          playerConditions: dish.conditions(copy: .player), sources: sourceLabels)
            }.sorted { a, b in
                if a.avoidClues.isEmpty != b.avoidClues.isEmpty { return a.avoidClues.isEmpty }
                if (a.knowledge == .learned) != (b.knowledge == .learned) { return a.knowledge == .learned }
                return a.title < b.title
            }
        }

        /// Preserve catalogue order within each reaction. Conflicting and disliked gifts stay in the guide only.
        public func favorites(in plan: PlayGoals) -> [Favorite] {
            // Saving a choice replaces this same visit. Only other open visits need another unit.
            let others = plan.openPackingGoals.compactMap(\.giftVisit).filter { !$0.isFor(self) }
            return favorites(in: plan, allocating: others, recipeHolds: plan.recipeHolds(after: others))
        }

        /// Compare the ready gifts and the ingredients for each possible dish against the same commitments.
        public func giftComparison(in plan: PlayGoals, keeping requested: [String: Int])
            -> (favorites: [Favorite], reserves: [String: Int], checks: [String]) {
            let others = plan.openPackingGoals.compactMap(\.giftVisit).filter { !$0.isFor(self) }
            let holds = plan.recipeHolds(after: others, keeping: requested)
            let budget = plan.giftReserves(keeping: requested, otherGifts: others)
            let choices = favorites(in: plan, allocating: others, recipeHolds: holds, keeping: requested)
            var checks = budget.checks
            if let warning = plan.planningBag(at: .now).warning { checks.insert(warning, at: 0) }
            return (choices, budget.reserves, checks)
        }

        func favorites(in plan: PlayGoals, allocating others: [SavedGiftVisit], recipeHolds: [String: String],
                       keeping reserved: [String: Int] = [:]) -> [Favorite] {
            let now = Date.now
            let favorites = gifts.filter { $0.reaction == .loved } + gifts.filter { $0.reaction == .liked }
            return favorites.map { gift in
                let missingGrade = marketIDs == nil && (gift.id.hasPrefix("forage.") || gift.id.hasPrefix("crop."))
                let item = RecipeIngredient(id: gift.id, name: gift.title)
                let market = marketIDs?[gift.id]
                let count = missingGrade ? nil : plan.count(for: item, marketID: market)
                let planned = others.filter { $0.uses(gift.id, marketID: market) }
                return Favorite(gift: gift, count: count,
                                countIsLater: count.map { $0.observedAt > now } ?? false,
                                needsRecount: count.map { plan.needsRecount($0, ingredientID: gift.id, ingredientName: gift.title) } ?? false,
                                otherVisits: planned.map(\.neighborName), reserved: reserved[gift.id] ?? 0,
                                neededForRecipe: recipeHolds[gift.id],
                                canCount: !missingGrade, marketID: market)
            }
        }

        /// Both choices use the same bag and leave the other planned stops and recipe holds in place.
        public func giftOptions(in plan: PlayGoals, favorites: [Favorite]) -> (variety: Favorite, surplus: Favorite)? {
            let history = plan.possibleLastGifts(for: neighbor.title)
            guard !history.isEmpty else { return nil }
            let usable = favorites.filter(\.canSuggest).sorted { $0.usableSurplus > $1.usableSurplus }
            func couldRepeat(_ favorite: Favorite) -> Bool {
                history.contains { $0.matches(items: [favorite.id, favorite.gift.title]) }
            }
            guard let surplus = usable.first, couldRepeat(surplus),
                  let variety = usable.first(where: { !couldRepeat($0) }) else { return nil }
            return (variety, surplus)
        }

        public var report: String {
            var lines = [neighbor.title]
            for reaction in Reaction.allCases {
                let choices = gifts.filter { $0.reaction == reaction }.map { gift in
                    gift.title == gift.id ? gift.id : "\(gift.title) [\(gift.id)]"
                }
                if !choices.isEmpty { lines.append(reaction.rawValue + ": " + choices.joined(separator: ", ")) }
            }
            if let birthday { lines.append("Birthday: " + birthday) }
            if !profileFacts.isEmpty {
                lines.append("Miracle Parade public profile:")
                lines += profileFacts
            }
            if gifts.isEmpty { lines.append("No gift preferences are listed for individual items.") }
            if namesUnavailable { lines.append("Some gift names are unavailable. Their catalogue IDs are shown.") }
            lines.append("Source: " + (source?.absoluteString ?? "Sample planet"))
            if let hints { lines.append(hints.report) }
            if !candidates.isEmpty {
                lines.append("Compared public candidates:")
                lines += candidates.map(\.report)
            }
            lines.append("Use any player-reported reaction alongside the public guide. Check today's gift availability in game.")
            return lines.joined(separator: "\n")
        }

        public func playerReport(names: GameNames) -> String {
            let copy = AdviceLanguage.player
            var lines = [names.playerName(neighbor.id, fallback: neighbor.title(in: names.code))]
            for reaction in Reaction.allCases {
                let choices = gifts.filter { $0.reaction == reaction }.map {
                    names.playerName($0.id, fallback: $0.title)
                }
                if !choices.isEmpty { lines.append(reaction.label(copy: copy) + ": " + copy.names(choices)) }
            }
            if let birthday { lines.append(copy.core("Birthday: %@", birthdayTitle ?? birthday)) }
            if !profileFacts.isEmpty {
                lines.append(copy.core("Miracle Parade public profile (original wording):"))
                lines += profileFacts.map { shown($0, copy: copy) }
            }
            if gifts.isEmpty { lines.append(copy.core("No gift preferences are listed for individual items.")) }
            if namesUnavailable { lines.append(copy.core("Some gift names are unavailable; check the Neighbor’s tastes in game.")) }
            lines.append(copy.core("Source: %@", source?.absoluteString ?? copy.core("Sample planet")))
            if let hints { lines.append(hints.report(copy: copy)) }
            if !candidates.isEmpty {
                lines.append(copy.core("Compared public candidates:"))
                lines += candidates.map { candidate in
                    let name = names.playerName(candidate.id, fallback: candidate.title)
                    let reaction = candidate.reaction?.label(copy: copy) ?? copy.core("Unlisted in the public guide")
                    return ([name, reaction] + candidate.traits.map { copy.core($0) }).joined(separator: " · ")
                }
            }
            lines.append(copy.core("What you saw a Neighbor enjoy counts too. Check today’s gift availability in the game."))
            return lines.joined(separator: "\n")
        }
    }

    public struct CookingAlternative: Identifiable, Sendable {
        public let id, title, slug: String
        public let clues, avoidClues: [String]
        public let knowledge: PlayGoals.RecipeKnowledge
        public let observation: RecipeBookEntry?
        public let legacy: CollectionNote?
        public let conditions: String
        let playerConditions: String
        public let sources: [String]

        /// The clues and recipe-book status for the dish list. The page explains where the clues come from.
        public var playerReport: String {
            let copy = AdviceLanguage.player
            var lines = [copy.core("May like · %@", copy.names(clues.map { copy.core($0) }))]
            if !avoidClues.isEmpty { lines.append(copy.core("May dislike · %@", copy.names(avoidClues.map { copy.core($0) }))) }
            lines.append(playerConditions)
            lines.append(copy.core("Recipe book: %@", knowledge.label(copy: copy)))
            return lines.filter { !$0.isEmpty }.joined(separator: "\n")
        }

        public var report: String {
            var lines = ["\(title) [\(id)] · Individual reaction unknown", "May like: " + clues.joined(separator: ", ")]
            if !avoidClues.isEmpty { lines.append("May dislike: " + avoidClues.joined(separator: ", ")) }
            lines.append("Recipe knowledge: \(knowledge.rawValue) · " + conditions)
            if let observation { lines.append("Recipe book: \(observation.mark.rawValue) · \(observation.observedAt)") }
            if let legacy { lines.append("Collection report: " + legacy.description) }
            lines += sources
            return lines.joined(separator: "\n")
        }
    }

    private struct Detail: Decodable {
        struct Reference: Decodable { let id: String }
        struct Birthday: Decodable {
            struct Value: Decodable { let month, day: Int }
            let value: Value?
        }
        let id, kind, slug: String
        let name: [String: String]?
        let lovedGifts, likedGifts, dislikedGifts: [Reference]?
        let birthday: Birthday?
        private struct Galaxy: Decodable { let value: String? }
        private struct Unlock: Decodable { let value: [String: String]? }
        private struct GiftProfile: Decodable { let value: String? }
        let profileFacts: [String]
        private let publishedFacts: [String: Visit.PublishedFact]

        var preferences: (ids: [String], reactions: [String: Reaction]) {
            var reactions: [String: Reaction] = [:]
            var ids: [String] = []
            let groups: [(Reaction, [Reference]?)] = [(.loved, lovedGifts), (.liked, likedGifts), (.disliked, dislikedGifts)]
            for (reaction, refs) in groups {
                for ref in refs ?? [] {
                    if let previous = reactions[ref.id] {
                        if previous != reaction { reactions[ref.id] = .conflicting }
                    } else {
                        reactions[ref.id] = reaction
                        ids.append(ref.id)
                    }
                }
            }
            return (ids, reactions)
        }

        func visit(names: [String: String], marketIDs: [String: String]?, candidates: [Candidate] = [], language: String) -> Visit {
            let (ids, reactions) = preferences
            let gifts = ids.compactMap { id in reactions[id].map { Gift(id: id, title: names[id] ?? id, reaction: $0) } }
            let date = birthday?.value
            return Visit(neighbor: Neighbor(id: id, slug: slug, name: name),
                         birthday: date.map { String(format: "%02d-%02d", $0.month, $0.day) }, gifts: gifts,
                         namesUnavailable: ids.contains { names[$0] == nil }, marketIDs: marketIDs,
                         candidates: candidates, profileFacts: profileFacts,
                         publishedFacts: publishedFacts, language: language)
        }

        private enum CodingKeys: String, CodingKey {
            case id, kind, slug, name, lovedGifts, likedGifts, dislikedGifts, birthday, galaxy, unlock, giftProfile, extra
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            id = try fields.decode(String.self, forKey: .id)
            kind = try fields.decode(String.self, forKey: .kind)
            slug = try fields.decode(String.self, forKey: .slug)
            name = try fields.decodeIfPresent([String: String].self, forKey: .name)
            lovedGifts = try fields.decodeIfPresent([Reference].self, forKey: .lovedGifts)
            likedGifts = try fields.decodeIfPresent([Reference].self, forKey: .likedGifts)
            dislikedGifts = try fields.decodeIfPresent([Reference].self, forKey: .dislikedGifts)
            birthday = try fields.decodeIfPresent(Birthday.self, forKey: .birthday)
            var facts: [String] = []
            var published: [String: Visit.PublishedFact] = [:]
            if let galaxy = try? fields.decode(Galaxy.self, forKey: .galaxy), let value = galaxy.value {
                let fact = "Galaxy: \(value)"
                facts.append(fact)
                published[fact] = .init(label: ["eng": "Galaxy"], value: ["eng": value.capitalized])
            }
            if let unlock = try? fields.decode(Unlock.self, forKey: .unlock), let value = unlock.value?["eng"] {
                let fact = "Encounter: \(value)"
                facts.append(fact)
                published[fact] = .init(label: ["eng": "Encounter"], value: unlock.value ?? [:])
            }
            if let tastes = try? fields.decode(GiftProfile.self, forKey: .giftProfile), tastes.value == "none" { facts.append(Visit.noGiftTastes) }
            let relevant = Set(["role", "also likes", "also dislikes", "bff outfit", "secret recipe",
                                "voyage skills", "luca fruit", "seasonal neighbor", "favorite home style"])
            let extra = (try? fields.decode([Entity.Fact].self, forKey: .extra)) ?? []
            for fact in extra {
                if let label = fact.label?["eng"], relevant.contains(label.lowercased()),
                   let value = fact.value?["eng"], !value.isEmpty {
                    let line = "\(label): \(value)"
                    facts.append(line)
                    published[line] = .init(label: fact.label ?? [:], value: fact.value ?? [:])
                }
            }
            profileFacts = facts
            publishedFacts = published
        }
    }
    private struct Entity: Decodable {
        struct Fact: Decodable { let label, value: [String: String]? }
        let id: String
        let name: [String: String]?
        let extra: [Fact]?

        private enum CodingKeys: String, CodingKey { case id, name, extra }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            id = try fields.decode(String.self, forKey: .id)
            name = try fields.decodeIfPresent([String: String].self, forKey: .name)
            extra = try? fields.decode([Fact].self, forKey: .extra)
        }

        var giftTraits: [String] {
            let relevant = Set(["Color", "Material", "Type", "Style", "Dish type", "Ingredients"])
            return (extra ?? []).compactMap { fact in
                guard let label = fact.label?["eng"], relevant.contains(label),
                      let value = fact.value?["eng"], !value.isEmpty else { return nil }
                return "\(label): \(value)"
            }
        }

        func giftSource(language: String) -> String? {
            for fact in extra ?? [] {
                guard let label = fact.label?["eng"], ["How to get", "Obtained from"].contains(label),
                      let value = fact.value?.gameName(language), !value.isEmpty else { continue }
                return value
            }
            return nil
        }
    }

    /// Load fictional preferences only from the bundled practice calendar.
    public static func sampleVisits(from data: Data) throws -> [Visit] {
        struct Example: Decodable {
            let id, slug: String
            let name: [String: String]
            let birthday: Detail.Birthday
            let gifts: [Gift]
            let marketIDs: [String: String]
        }
        return try JSONDecoder().decode([Example].self, from: data).map { row in
            let neighbor = Neighbor(id: row.id, slug: row.slug, name: row.name)
            let date = row.birthday.value.map { String(format: "%02d-%02d", $0.month, $0.day) }
            return Visit(neighbor: neighbor, birthday: date, gifts: row.gifts, namesUnavailable: false,
                         marketIDs: row.marketIDs, syntheticExample: true)
        }
    }

    /// Fetch the same public table for every planet. Matching and dates stay on the phone.
    public func birthdays(language: String = "eng") async throws -> BirthdayCalendar {
        try await birthdayReading(language: language).calendar
    }

    func birthdayReading(language: String) async throws -> (calendar: BirthdayCalendar, savedAt: Date?) {
        let reading = try await reader.wholeTable(BirthdayCalendar.self, path: "neighbor", route: "neighbor-list",
                                                  language: language)
        var table = reading.table
        table.language = language
        return (table, reading.savedAt)
    }

    func bondGuide() async throws -> ReferenceTable { try await reader.referenceTable("bond-levels") }

    /// Fetch one public profile index for the round and resolve only the public item IDs needed by the matched profiles.
    func rosterVisits(for names: [String], language: String = "eng") async throws -> [String: Visit] {
        let allProfiles = try await reader.read([Detail].self, path: "neighbor", route: "neighbor-list",
                                                params: [], language: language, publicGuide: true)
        var publicNames: [String: [Detail]] = [:]
        for profile in allProfiles where profile.kind == "neighbor" {
            let aliases = [profile.name?["eng"] ?? profile.slug, profile.name?[language]].compactMap { $0 }
            for key in Set(aliases.map(ReportedVisit.nameKey)) {
                publicNames[key, default: []].append(profile)
            }
        }
        let matches = names.compactMap { name -> (String, Detail)? in
            let key = ReportedVisit.nameKey(name)
            guard let entries = publicNames[key], entries.count == 1, let detail = entries.first else { return nil }
            return (key, detail)
        }
        let ids = Set(matches.flatMap { $0.1.preferences.ids }).sorted()
        var titles: [String: String] = [:]
        for start in stride(from: 0, to: ids.count, by: 50) {
            let page = ids.dropFirst(start).prefix(50)
            let params = [URLQueryItem(name: "ids", value: page.joined(separator: ","))]
            if let items = try? await reader.read([Entity].self, path: "entities", route: "entities", params: params, language: language, publicGuide: true) {
                for item in items where page.contains(item.id) { titles[item.id] = item.name?.gameName(language) }
            }
            try Task.checkCancellation()
        }
        let grades = try await reader.marketIDs(for: Set(ids))
        return Dictionary(uniqueKeysWithValues: matches.map { key, detail in
            (key, detail.visit(names: titles, marketIDs: grades, language: language))
        })
    }

    public struct BirthdayCalendar: Decodable, Sendable {
        private struct Entry: Decodable, Sendable {
            let id, slug, kind: String
            let name: [String: String]?
            let birthday: Detail.Birthday?
        }
        private let entries: [Entry]
        fileprivate var language = "eng"

        public init(from decoder: Decoder) throws {
            entries = try [Entry](from: decoder)
            guard !entries.isEmpty, entries.allSatisfy({ $0.kind == "neighbor" }) else {
                throw CatalogueReader.Failure.unavailable
            }
        }

        /// Public birthday choices are available without a saved planet or resident roster.
        public func reminderOccasions(from date: Date = .now, occurrenceYear: Int? = nil) -> [ReminderOccasion] {
            entries.compactMap { reminderOccasion(for: $0, from: date, occurrenceYear: occurrenceYear) }
                .sorted { ($0.published, $0.title) < ($1.published, $1.title) }
        }

        public func reminderOccasion(id: String, from date: Date = .now, occurrenceYear: Int? = nil) -> ReminderOccasion? {
            let matches = entries.filter { $0.id == id }
            guard matches.count == 1, let row = matches.first else { return nil }
            return reminderOccasion(for: row, from: date, occurrenceYear: occurrenceYear)
        }

        private func reminderOccasion(for row: Entry, from date: Date, occurrenceYear: Int?) -> ReminderOccasion? {
            guard let birthday = row.birthday?.value,
                  let day = ReminderOccasion.birthdayDay(month: birthday.month, day: birthday.day,
                                                         from: date, occurrenceYear: occurrenceYear),
                  let title = row.name?.gameName(language), !title.isEmpty else { return nil }
            return ReminderOccasion(kind: .birthday, sourceID: row.id, title: title, published: day)
        }

        public struct Occasion: Identifiable, Sendable {
            public let neighbor: Neighbor
            public let date: String
            fileprivate let giftGoal: PlayGoal?
            public var gift: SavedGiftVisit? { giftGoal?.giftVisit }
            /// Only a birthday on the selected game day can be the next birthday stop.
            public let visit: NeighborRound.Stop?
            public var id: String { neighbor.id }
        }

        public struct Week: Sendable {
            public let occasions: [Occasion]
            fileprivate let issues: [Issue]
            public var gaps: [String] { issues.map(\.original) }
            public var nextVisit: Occasion? { occasions.first { $0.visit?.visitedToday == false } }

            /// A reported visit does not establish gift delivery. Pack open gifts in calendar order.
            public var giftGoalIDs: [UUID] { occasions.compactMap { $0.giftGoal?.id } }

            public func gaps(in passage: PlayerPassage) -> [String] { gaps(copy: .passage(passage)) }
            public func gaps(copy: AdviceLanguage) -> [String] { issues.map { copy.isTool ? $0.original : $0.line(copy: copy) } }
        }

        fileprivate enum Issue: Sendable {
            case noMatch(String), severalMatches(String), missingBirthday(String), multipleGifts(String), coverage(ResidentRoster)

            var original: String {
                switch self {
                case .noMatch(let name): name + " · no English match"
                case .severalMatches(let name): name + " · several matches"
                case .missingBirthday(let name): name + " · birthday unknown"
                case .multipleGifts(let name): name + " · several open gift plans. Choose one before packing."
                case .coverage(let roster): roster.coverage
                }
            }

            func line(copy: AdviceLanguage) -> String {
                switch self {
                case .noMatch(let name): copy.core("No catalogue match for %@.", name)
                case .severalMatches(let name): copy.core("Several residents match %@.", name)
                case .missingBirthday(let name): copy.core("Birthday unknown for %@.", name)
                case .multipleGifts(let name): copy.core("Several gift plans for %@ are open. Choose one before packing.", name)
                case .coverage(let roster): roster.coverage(copy: copy)
                }
            }
        }

        private static var dayFormat: DateFormatter {
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.calendar = Calendar(identifier: .gregorian)
            format.dateFormat = "yyyy-MM-dd"
            return format
        }

        static func dayText(_ date: Date) -> String { dayFormat.string(from: date) }

        public static func gameDate(_ text: String) -> Date? {
            let format = dayFormat
            guard let date = format.date(from: text), format.string(from: date) == text else { return nil }
            return date
        }

        /// Match actual calendar days so a leap birthday never moves to March in a shorter year.
        public func week(starting start: Date, roster: ResidentRoster, plan: PlayGoals, now: Date = .now) -> Week {
            let calendar = Calendar(identifier: .gregorian)
            let format = Self.dayFormat
            let days = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
            var occasions: [Occasion] = []
            var gaps: [Issue] = []
            let stops = NeighborRound.orderedStops(roster, reports: plan.visits, now: now, calendar: .current)
            for stop in stops {
                let name = stop.name
                let matches = entries.filter { entry in
                    [entry.name?[language], entry.name?["eng"], entry.slug, entry.id].contains { $0?.caseInsensitiveCompare(name) == .orderedSame }
                }
                guard matches.count == 1, let row = matches.first else {
                    gaps.append(matches.isEmpty ? .noMatch(name) : .severalMatches(name))
                    continue
                }
                guard let birthday = row.birthday?.value,
                      DateComponents(year: 2000, month: birthday.month, day: birthday.day).isValidDate(in: calendar) else {
                    gaps.append(.missingBirthday(name))
                    continue
                }
                if let date = days.first(where: { calendar.component(.month, from: $0) == birthday.month &&
                                                   calendar.component(.day, from: $0) == birthday.day }) {
                    let neighbor = Neighbor(id: row.id, slug: row.slug, name: row.name)
                    // A display name and its catalogue alias can point at the same birthday.
                    guard !occasions.contains(where: { $0.id == neighbor.id }) else { continue }
                    let gifts = plan.goals.filter { $0.isOpen && $0.giftVisit?.neighborSlug == row.slug }
                    if gifts.count > 1 {
                        gaps.append(.multipleGifts(name))
                    }
                    occasions.append(.init(neighbor: neighbor, date: format.string(from: date),
                                            giftGoal: gifts.count == 1 ? gifts.first : nil,
                                            visit: calendar.isDate(date, inSameDayAs: start) ? stop : nil))
                }
            }
            if !roster.coverage.isEmpty { gaps.append(.coverage(roster)) }
            occasions.sort { ($0.date, $0.neighbor.title) < ($1.date, $1.neighbor.title) }
            return Week(occasions: occasions, issues: gaps)
        }
    }

    /// Match the player's words against the public directory on this device.
    public func search(_ query: String, language: String = "eng") async throws -> [Neighbor] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw CatalogueReader.Failure.invalidQuery }
        let rows = try await reader.read([Neighbor].self, path: "neighbor", route: "neighbor-list", params: [],
                                         language: language, publicGuide: true)
        let key = RecipeGuide.catalogueNameKey(text)
        var exact: [Neighbor] = []
        var partial: [Neighbor] = []
        for row in rows {
            if [row.title, row.title(in: language)].map(RecipeGuide.catalogueNameKey).contains(key) { exact.append(row) }
            else if GameNames.finds(text, in: [row.title(in: language)], aliases: [row.title]) { partial.append(row) }
        }
        return exact + Array(partial.prefix(max(0, 12 - exact.count)))
    }

    /// What else the counted bag holds that this Neighbor may like, once no listed favorite is free.
    public func bagClues(for visit: Visit, in plan: PlayGoals, reserving reserves: [String: Int], language: String = "eng") async throws -> [String] {
        guard visit.source != nil else { return [] }
        return try await GiftFinder.bagClues(for: visit.neighbor.id, in: plan, reserving: reserves, using: reader, language: language)
    }

    public func visit(_ slug: String, candidateIDs: [String] = [], language: String = "eng") async throws -> Visit {
        guard slug.range(of: #"^[a-z0-9][a-z0-9-]{0,119}$"#, options: .regularExpression) != nil else {
            throw CatalogueReader.Failure.invalidSlug
        }
        guard candidateIDs.allSatisfy(RecipeGuide.isGatheringItemID) else { throw CatalogueReader.Failure.invalidQuery }
        let entry = try await reader.read(Detail.self, path: "neighbor/" + slug, route: "neighbor-detail", params: [], language: language, publicGuide: true)
        guard entry.kind == "neighbor", entry.slug == slug else { throw CatalogueReader.Failure.unavailable }
        let (ids, reactions) = entry.preferences
        var seen = Set<String>()
        let candidates = candidateIDs.filter { seen.insert($0).inserted }
        let lookupIDs = ids + candidates.filter { reactions[$0] == nil }
        var names: [String: String] = [:]
        var traits: [String: [String]] = [:]
        var giftSources: [String: String] = [:]
        if !lookupIDs.isEmpty {
            let params = [URLQueryItem(name: "ids", value: lookupIDs.joined(separator: ","))]
            // The Neighbor record still establishes reactions if the separate name lookup fails.
            if let items = try? await reader.read([Entity].self, path: "entities", route: "entities", params: params,
                                                    language: language, publicGuide: true) {
                for item in items {
                    names[item.id] = item.name?.gameName(language)
                    if candidates.contains(item.id) { traits[item.id] = item.giftTraits }
                    if reactions[item.id] == .loved { giftSources[item.id] = item.giftSource(language: language) }
                }
            }
            try Task.checkCancellation()
        }
        var visit = entry.visit(names: names, marketIDs: try await reader.marketIDs(for: Set(ids)), candidates: candidates.map { id in
            Candidate(id: id, title: names[id] ?? id, reaction: reactions[id], traits: traits[id] ?? [])
        }, language: language)
        visit.giftSources = giftSources
        return visit
    }
}
