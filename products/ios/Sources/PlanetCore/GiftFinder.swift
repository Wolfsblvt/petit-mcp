import Foundation

/// Start from one item and show which Neighbors are known to love, like or dislike it, and why.
///
/// This mirrors `find_who_likes_item` on the servers. The player's words are matched against the whole public name
/// index, and the item's whole public table is read, so the catalogue never learns which item, Neighbor or roster the
/// player asked about. An exact gift listing and a liked or disliked trait stay labelled apart.
public enum GiftFinder {
    public enum Reaction: String, CaseIterable, Sendable { case loved, liked, mixed, disliked, unknown }

    /// Why a Neighbor probably reacts that way: an exact listing, or one of their published traits that the item has.
    public struct Reason: Sendable, Equatable {
        public enum Basis: String, Sendable { case listedLoved, listedLiked, listedDisliked, likedTrait, dislikedTrait }
        public let basis: Basis
        public let tag: String?
        public let itemIs: String?

        private func evidence(_ copy: AdviceLanguage) -> String {
            copy == .player ? (displayEvidence ?? itemIs ?? "") : (itemIs ?? "")
        }

        fileprivate let displayEvidence: String?

        var exact: Bool { [.listedLoved, .listedLiked, .listedDisliked].contains(basis) }
        var positive: Bool { [.listedLoved, .listedLiked, .likedTrait].contains(basis) }

        public var text: String { text(copy: .tool) }

        public func text(copy: AdviceLanguage) -> String {
            switch basis {
            case .listedLoved: copy.core("Exact gift listing · loved")
            case .listedLiked: copy.core("Exact gift listing · liked")
            case .listedDisliked: copy.core("Exact gift listing · disliked")
            case .likedTrait: copy.core("Liked trait · %@ · item %@", GiftFinder.label(tag ?? "", copy: copy), evidence(copy))
            case .dislikedTrait: copy.core("Disliked trait · %@ · item %@", GiftFinder.label(tag ?? "", copy: copy), evidence(copy))
            }
        }
    }

    public struct Line: Sendable {
        public let name: String
        public let reaction: Reaction
        public let reasons: [Reason]
        /// Only for an unknown reaction: whether the catalogue publishes any gift preference for this Neighbor.
        public let preferencesPublished: Bool?
        public let favorLevel: Int?
        public let giftToday: GiftRoundTiming?

        public var details: [String] { details(copy: .tool) }

        public func details(copy: AdviceLanguage) -> [String] {
            var head: [String] = []
            if let favorLevel { head.append(copy.core("Card favor %@", favorLevel)) }
            switch giftToday {
            case .recorded?: head.append(copy.core("gift already reported this game day"))
            case .checkGift?: head.append(copy.core("a date-only gift report may fall in this game day, check the counter"))
            case .unreported?: head.append(copy.core("no gift reported this game day"))
            case nil: break
            }
            if reaction == .unknown {
                head.append(preferencesPublished == true ? copy.core("no listed reaction to this item") : copy.core("no gift preferences published"))
            }
            return head
        }

        var text: String { text(copy: .tool) }

        func text(copy: AdviceLanguage) -> String {
            let reaction = copy == .tool ? self.reaction.rawValue : copy.core("gift reaction: " + self.reaction.rawValue)
            let head = [name, reaction] + details(copy: copy)
            return ([head.joined(separator: " · ")] + reasons.map { "  " + $0.text(copy: copy) }).joined(separator: "\n")
        }

        var order: (Int, Int, String) {
            (Reaction.allCases.firstIndex(of: reaction) ?? 4, reasons.contains(where: \.exact) ? 0 : 1, name)
        }
    }

    /// How the player's words resolved to one public item.
    public enum Resolution: Sendable {
        case item(id: String)
        case choose([NameMatching.Entry])
        case notFound
    }

    static let closeNames = 6
    private static let colorGroup = #"^([a-z]+)-(?:fruit|vegetable)$"#
    private static let colorFruitSlots: Set<String> = ["red fruit", "yellow fruit", "green fruit", "blue fruit"]
    private static let fruitSlots = colorFruitSlots.union(["fruit"])
    private static let seafoodSlots: Set = ["seafood", "crab", "lobster", "sea urchin", "shellfish", "shrimp"]
    private static let creatureTags = ["fish": "creature:aquatic-creature", "critter": "creature:shore-dweller"]
    public static let neighborSource = URL(string: "https://api.miracleparade.com/v1/neighbor?langs=eng")!

    public static func coverage(copy: AdviceLanguage) -> String { copy.core(coverage) }

    public static let coverage = "Reactions come from the catalogue's per-gift lists and its published liked and disliked traits. "
        + "A trait match says why a Neighbor probably reacts that way and is shown apart from an exact gift listing. Only colours, "
        + "materials, styles, kinds of furniture or clothing, plants, dish types and a few dish ingredients are compared; other "
        + "traits and other grades of the same crop are not. A Neighbor with no listed reaction is unknown, not neutral. Favor "
        + "levels are dated Planet Card readings, and no report of a gift is not proof that none was given."

    /// English plurals the catalogue does not carry: strawberries, tomatoes, carrots.
    public static func singularForms(_ text: String) -> [String] {
        let word = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = word.lowercased()
        var forms: [String] = []
        if lowered.hasSuffix("ies") && word.count > 4 { forms.append(String(word.dropLast(3)) + "y") }
        if lowered.hasSuffix("es") && word.count > 3 { forms.append(String(word.dropLast(2))) }
        if lowered.hasSuffix("s") && word.count > 3 { forms.append(String(word.dropLast(1))) }
        return forms
    }

    static func label(_ tag: String, copy: AdviceLanguage = .tool) -> String {
        let label = (tag.split(separator: ":", maxSplits: 1).last.map(String.init) ?? tag).replacingOccurrences(of: "-", with: " ")
        guard copy.usesLocalizedProse else { return label }
        let translated = copy.core(label)
        return translated == label ? copy.core("Catalogue trait “%@”", label) : translated
    }

    /// Find one public item from the player's words by comparing them on the device with the public name index.
    public static func resolve(_ text: String, using reader: CatalogueReader, language: String = "eng") async throws -> Resolution {
        try await resolveItem(text, using: reader, language: language).resolution
    }

    private static func resolveItem(_ text: String, using reader: CatalogueReader, language: String) async throws
        -> (resolution: Resolution, savedAt: Date?) {
        let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !said.isEmpty else { throw CatalogueReader.Failure.invalidQuery }
        if RecipeGuide.isPublicItemID(said) { return (.item(id: said), nil) }
        var labels = [said]
        for form in singularForms(said) where !labels.contains(form) { labels.append(form) }
        let (found, date) = try await reader.giftNames(labels, language: language, close: closeNames)
        return (resolveName(said, labels: labels, found: found, language: language), date)
    }

    private static func resolveName(_ said: String, labels: [String], found: NameMatching, language: String) -> Resolution {
        if let entry = found.matched[said] { return .item(id: entry.id) }
        if let open = found.unresolved.first(where: { $0.name == said && $0.reason == .ambiguous }) {
            return .choose(open.candidates)
        }
        let singular = labels.dropFirst().compactMap { found.matched[$0] }
        let ambiguous = found.unresolved.filter { $0.reason == .ambiguous }.flatMap(\.candidates)
        let possible = singular + ambiguous
        if Set(possible.map(\.id)).count == 1, let entry = possible.first { return .item(id: entry.id) }
        if !possible.isEmpty { return .choose(possible) }
        var candidates: [NameMatching.Entry] = []
        for open in found.unresolved {
            for entry in open.candidates where !candidates.contains(where: { $0.id == entry.id }) { candidates.append(entry) }
        }
        // "Strawberrys" for "Strawberry": the one name the player's word extends is what they mean.
        let key = RecipeGuide.catalogueNameKey(said)
        let extended = candidates.filter { $0.name.count > 3 && key.hasPrefix(RecipeGuide.catalogueNameKey($0.name)) }
        if language == "eng", extended.count == 1 { return .item(id: extended[0].id) }
        return candidates.isEmpty ? .notFound : .choose(Array(candidates.prefix(closeNames * 2)))
    }

    // MARK: The item's published traits

    private static func listed(_ value: CatalogueValue?) -> [String] {
        switch value?["value"] {
        case .text(let tag)?: return tag.contains(":") ? [tag] : []
        case .list(let tags)?: return tags.compactMap(\.string).filter { $0.contains(":") }
        default: return []
        }
    }

    /// The published traits an item can be compared on, each with where it came from. Anything else is not compared.
    struct ItemTrait {
        let tag: String
        let via: String
        let displayEvidence: String
    }

    static func itemTags(_ row: CatalogueValue, language: String = "eng") -> [ItemTrait] {
        let copy = AdviceLanguage.player
        var tags: [ItemTrait] = []
        func add(_ tag: String, _ via: String, _ display: String) {
            if !tags.contains(where: { $0.tag == tag }) {
                tags.append(ItemTrait(tag: tag, via: via, displayEvidence: display))
            }
        }
        for field in ["colors", "materials", "styles", "subType", "leafType"] {
            for tag in listed(row[field]) { add(tag, "listed in the catalogue", copy.core("listed in the catalogue")) }
        }
        for group in row["countsAs"]?.array ?? [] {
            guard let key = group["key"]?.string else { continue }
            let name = group["name"]?.english ?? key
            let displayName = group["name"]?.localized(language) ?? label("plant:" + key, copy: copy)
            let groupEvidence = copy.core("counts as “%@”", displayName)
            if let range = key.range(of: colorGroup, options: .regularExpression), range == key.startIndex..<key.endIndex,
               let color = key.split(separator: "-").first {
                add("color:" + color, "counts as " + name, groupEvidence)
            }
            add("plant:" + key, "counts as " + name, groupEvidence)
        }
        var facts: [String: String] = [:]
        for extra in row["extra"]?.array ?? [] {
            if let label = extra["label"]?.english, let value = extra["value"]?.english, facts[label] == nil { facts[label] = value }
        }
        if let dish = facts["Dish type"], !dish.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let kind = (dish.split(separator: "·").first.map(String.init) ?? dish).trimmingCharacters(in: .whitespaces)
            let tag = "dish:" + kind.lowercased().replacingOccurrences(of: " ", with: "-")
            add(tag, "is a " + kind.lowercased(), copy.core("belongs to this dish type: %@", label(tag, copy: copy)))
        }
        if let ingredients = facts["Ingredients"] {
            for trait in dishIngredientTags(ingredients) {
                add(trait.tag, trait.via, trait.displayEvidence)
            }
        }
        if row["kind"]?.string == "critter", let category = row["category"]?.string, let tag = creatureTags[category] {
            add(tag, "its kind of creature", copy.core("from its creature group"))
        }
        if row["kind"]?.string == "critter", row["category"]?.string == "bug",
           let name = row["name"]?.english, RecipeGuide.catalogueNameKey(name).split(separator: " ").contains("beetle") {
            let source = "the catalogue names it as a beetle"
            add("creature:beetle", source, copy.core(source))
        }
        return tags
    }

    /// Whole-class slots only. A named fruit or "Fruit / Flower" stays unmatched, as in the Neighbor visit planner.
    static func dishIngredientTags(_ ingredients: String) -> [ItemTrait] {
        let copy = AdviceLanguage.player
        var tags: [ItemTrait] = []
        for slot in ingredients.split(separator: "+") {
            let label = RecipeGuide.catalogueNameKey(String(slot))
                .replacingOccurrences(of: #" \((common|uncommon|rare|stellar)\)$"#, with: "", options: .regularExpression)
            let tag: String? = if fruitSlots.contains(label) { "ingredient:contains-fruit" }
                else if seafoodSlots.contains(label) { "ingredient:contains-seafood" }
                else if label == "tomato" { "ingredient:contains-tomato" }
                else { nil }
            if let tag, !tags.contains(where: { $0.tag == tag }) {
                let evidence = if colorFruitSlots.contains(label) {
                    copy.core("recipe calls for this fruit group: %@", Self.label("plant:" + label.replacingOccurrences(of: " ", with: "-"), copy: copy))
                } else {
                    copy.core("recipe calls for this ingredient: %@", Self.label("ingredient:" + label, copy: copy))
                }
                tags.append(ItemTrait(tag: tag, via: "needs a \(label) slot", displayEvidence: evidence))
            }
        }
        return tags
    }

    // MARK: Neighbors

    /// One public Neighbor row with the fields that state gift reactions.
    struct Neighbor: Sendable {
        let row: CatalogueValue
        var id: String { row["id"]?.string ?? "" }
        var language = "eng"
        var name: String { row["name"]?.localized(language) ?? row["slug"]?.string ?? id }
        var keys: Set<String> {
            Set([name, row["name"]?.english, row["slug"]?.string, row["id"]?.string].compactMap { $0 }.map(ReportedVisit.nameKey))
        }

        /// Listed reactions by item ID, or nil when a listing cannot be read.
        var listings: [String: Set<String>]? {
            var reactions: [String: Set<String>] = [:]
            for (reaction, field) in [("loved", "lovedGifts"), ("liked", "likedGifts"), ("disliked", "dislikedGifts")] {
                guard let value = row[field], value != .null else { continue }
                guard let rows = value.array else { return nil }
                for item in rows {
                    guard let id = item["id"]?.string else { return nil }
                    reactions[id, default: []].insert(reaction)
                }
            }
            return reactions
        }

        func tags(_ field: String) -> [String] { row[field]?["value"]?.array?.compactMap(\.string) ?? [] }

        var publishesPreferences: Bool {
            !(listings ?? [:]).isEmpty || !tags("likedTags").isEmpty || !tags("dislikedTags").isEmpty
        }

        /// One Neighbor's listed reaction to the item, separating an exact gift listing from a liked or disliked trait.
        func reaction(to itemID: String, tags itemTags: [ItemTrait]) -> (Reaction, [Reason]) {
            let listed = listings?[itemID] ?? []
            var reasons: [Reason] = []
            let exact: [(String, Reason.Basis)] = [("loved", .listedLoved), ("liked", .listedLiked), ("disliked", .listedDisliked)]
            for (kind, basis) in exact where listed.contains(kind) {
                reasons.append(Reason(basis: basis, tag: nil, itemIs: nil, displayEvidence: nil))
            }
            let traits: [(String, Reason.Basis)] = [("likedTags", .likedTrait), ("dislikedTags", .dislikedTrait)]
            for (field, basis) in traits {
                for tag in tags(field) {
                    if let match = itemTags.first(where: { $0.tag == tag }) {
                        reasons.append(Reason(basis: basis, tag: tag, itemIs: match.via, displayEvidence: match.displayEvidence))
                    }
                }
            }
            let positive = reasons.contains(where: \.positive)
            let negative = reasons.contains { !$0.positive }
            let verdict: Reaction = positive && negative ? .mixed
                : positive ? (listed.contains("loved") ? .loved : .liked)
                : negative ? .disliked : .unknown
            return (verdict, reasons)
        }
    }

    /// The whole public Neighbor table, the same request for every player.
    static func neighbors(using reader: CatalogueReader, language: String = "eng") async throws -> [Neighbor] {
        try await neighborTable(using: reader, language: language).rows
    }

    static func neighborTable(using reader: CatalogueReader, language: String) async throws -> (rows: [Neighbor], savedAt: Date?) {
        let (rows, savedAt) = try await reader.wholeTable([CatalogueValue].self, path: "neighbor", route: "neighbor-list", language: language)
        guard !rows.isEmpty, rows.allSatisfy({ $0["kind"]?.string == "neighbor" }) else { throw CatalogueReader.Failure.unavailable }
        return (rows.map { Neighbor(row: $0, language: language) }, savedAt)
    }

    /// Read fixed lists even for one stack. The public source receives no bag IDs or names.
    private static func publicRows(for ids: Set<String>, using reader: CatalogueReader,
                                   language: String) async throws -> (items: [String: CatalogueValue], incomplete: Bool) {
        var items: [String: CatalogueValue] = [:]
        var incomplete = false
        for kind in ["crop", "forage", "critter", "recipe", "item", "material", "furniture", "clothing"] {
            do {
                let rows = try await reader.read([CatalogueValue].self, path: kind, route: kind + "-list",
                                                 params: [], language: language, publicGuide: true)
                for row in rows {
                    if let id = row["id"]?.string, ids.contains(id) { items[id] = row }
                }
            } catch {
                try Task.checkCancellation()
                incomplete = true
            }
        }
        return (items, incomplete)
    }

    /// Spare stacks one Neighbor may like for a published trait, when no listed favorite is free. The reaction stays unknown.
    static func bagClues(for neighborID: String, in plan: PlayGoals, reserving reserves: [String: Int], using reader: CatalogueReader,
                         language: String, limit: Int = 5) async throws -> [String] {
        let spare = plan.latestCatalogueStacks.filter { id, stack in stack.quantity > (reserves[id] ?? 0) }
        guard !spare.isEmpty else { return [] }
        let table: [Neighbor]
        do {
            table = try await neighbors(using: reader, language: language)
        } catch {
            try Task.checkCancellation()
            return ["Couldn’t compare the rest of your bag with their likes. Check the likes in game."]
        }
        guard let neighbor = table.first(where: { $0.id == neighborID }), neighbor.publishesPreferences else { return [] }
        let (items, incomplete) = try await publicRows(for: Set(spare.keys), using: reader, language: language)
        let matches = spare.compactMap { id, stack -> (quantity: Int, line: String)? in
            guard let item = items[id] else { return nil }
            let (reaction, reasons) = neighbor.reaction(to: id, tags: itemTags(item))
            // A listed favorite already has its own line above, with its holds and recounts.
            guard reaction == .liked, !reasons.contains(where: \.exact) else { return nil }
            let name = item["name"]?.localized(language) ?? stack.label
            let quantity = stack.quantity - (reserves[id] ?? 0)
            let why = reasons.compactMap { reason in reason.tag.map { "\(label($0)) (\(reason.itemIs ?? "listed"))" } }
            var line = "\(name) [\(id)] · may like \(why.joined(separator: ", ")) · \(quantity) spare of \(stack.quantity)"
                + " counted \(stack.observedAt.ISO8601Format())"
            if plan.needsRecount(stack, ingredientID: id, ingredientName: name) { line += " · recount before gifting" }
            return (quantity, line)
        }.sorted { ($1.quantity, $0.line) < ($0.quantity, $1.line) }
        var lines = matches.isEmpty ? [] : ["Spare in your bag with a trait they like · reaction unknown"]
        lines += matches.prefix(limit).map(\.line)
        if incomplete { lines.append("Some item tables were unavailable, so other matches in your bag are unknown.") }
        return lines
    }

    /// Without a roster, show alternatives from the uncommitted bag. A liking says nothing about residence.
    static func bagIdeas(in plan: PlayGoals, reserving reserves: [String: Int], using reader: CatalogueReader,
                         language: String, limit: Int, copy: AdviceLanguage = .tool) async throws
        -> (lines: [String], first: NeighborGuide.GiftRoundPlan.BagIdea?) {
        let spare = plan.latestCatalogueStacks.filter { id, stack in stack.quantity > (reserves[id] ?? 0) }
        guard !spare.isEmpty else { return ([], nil) }
        let neighbors: [Neighbor]
        do {
            neighbors = try await Self.neighbors(using: reader, language: language)
        } catch {
            try Task.checkCancellation()
            let saved = plan.goals.compactMap(\.giftVisit).compactMap { gift -> String? in
                guard let stack = spare[gift.giftID], gift.reaction == .loved || gift.reaction == .liked,
                      !plan.needsRecount(stack, ingredientID: gift.giftID, ingredientName: gift.giftName) else { return nil }
                let count = stack.quantity - (reserves[gift.giftID] ?? 0)
                return copy.core("%@ · %@ spare of %@ counted %@ · %@ · %@ on saved visit %@", gift.giftName, count, stack.quantity, copy.stamp(stack.observedAt), gift.neighborName, gift.reaction.label(copy: copy), copy.stamp(gift.savedAt))
            }
            return ([copy.core("Couldn’t check public gift preferences. Recheck the bag and the Neighbor’s likes in game.")]
                    + Array(saved.prefix(min(6, limit))), nil)
        }
        let (items, incomplete) = try await publicRows(for: Set(spare.keys), using: reader, language: language)
        var ideas: [(loved: Int, liked: Int, line: String, first: NeighborGuide.GiftRoundPlan.BagIdea?)] = []
        var recounts: [String] = []
        for (id, stack) in spare {
            let item = items[id]
            let name = item?["name"]?.localized(language) ?? stack.label
            if plan.needsRecount(stack, ingredientID: id, ingredientName: name) {
                recounts.append(name)
                continue
            }
            let tags = item.map { itemTags($0) } ?? []
            var loved: [String] = [], liked: [String] = [], clues: [String] = []
            var seen = Set<String>()
            for neighbor in neighbors where neighbor.row["role"]?.string != "npc" && seen.insert(neighbor.id).inserted {
                let (reaction, reasons) = neighbor.reaction(to: id, tags: tags)
                if reaction == .loved { loved.append(neighbor.name) }
                if reaction == .liked {
                    if reasons.contains(where: \.exact) { liked.append(neighbor.name) }
                    else { clues.append(neighbor.name) }
                }
            }
            guard !loved.isEmpty || !liked.isEmpty || !clues.isEmpty else { continue }
            let quantity = stack.quantity - (reserves[id] ?? 0)
            var parts = [copy.core("%@ · %@ spare of %@ counted %@", name, quantity, stack.quantity, copy.stamp(stack.observedAt))]
            if !loved.isEmpty { parts.append(copy.core("Loved by %@", copy.names(loved.sorted()))) }
            if !liked.isEmpty { parts.append(copy.core("Liked by %@", copy.names(liked.sorted()))) }
            if !clues.isEmpty { parts.append(copy.core("Liked trait · %@", copy.names(clues.sorted()))) }
            let first = (loved.sorted().first ?? liked.sorted().first).map {
                NeighborGuide.GiftRoundPlan.BagIdea(item: name, neighbor: $0, countedAt: stack.observedAt)
            }
            ideas.append((loved.count, liked.count + clues.count, parts.joined(separator: " · "), first))
        }
        ideas.sort { (-$0.loved, -$0.liked, $0.line) < (-$1.loved, -$1.liked, $1.line) }
        var lines = [copy.core("Miracle Parade · possible gifts from your bag. These are alternatives. Residence is unknown.")]
        if incomplete { lines.append(copy.core("Some item tables were unavailable. Check for other traits before gifting.")) }
        if !recounts.isEmpty { lines.append(copy.core("Recount before gifting: %@", copy.names(recounts.sorted()))) }
        if ideas.isEmpty { lines.append(copy.core("No matching likes found for the spare counts.")) }
        lines += ideas.prefix(min(6, limit)).map(\.line)
        return (lines, ideas.prefix(min(6, limit)).compactMap(\.first).first)
    }

    /// The item's whole public table, so the source never learns which item the player asked about.
    private static func itemRow(_ id: String, using reader: CatalogueReader, language: String) async throws -> (row: CatalogueValue?, savedAt: Date?) {
        guard RecipeGuide.isPublicItemID(id), let kind = id.split(separator: ".").first.map(String.init) else {
            throw CatalogueReader.Failure.invalidQuery
        }
        let (rows, savedAt) = try await reader.wholeTable([CatalogueValue].self, path: kind, route: kind + "-list", language: language)
        return (rows.first { $0["id"]?.string == id }, savedAt)
    }

    /// The planet's dated roster and reported gifts. Nothing in it is sent anywhere.
    public struct Planet: Sendable {
        public let card: PlanetReading?
        public let plan: PlayGoals
        /// Start of the current game day when the player gave a clock. Without it, today's gifts are not checked.
        public let giftCutoff: Date?
        public let now: Date

        public init(card: PlanetReading?, plan: PlayGoals, giftCutoff: Date?, now: Date = .now) {
            self.card = card
            self.plan = plan
            self.giftCutoff = giftCutoff
            self.now = now
        }

        /// Prefer a confirmed catalogue identity, including a linked harvest grade. A personal label
        /// can start a name search, but its local ID cannot identify a public item.
        public var bag: [(item: String, stack: BagCrop)] {
            var items = plan.latestCatalogueStacks.compactMap { id, stack -> (String, BagCrop)? in
                guard RecipeGuide.isPublicItemID(id), stack.quantity > 0 else { return nil }
                return (id, stack)
            }
            for stack in plan.ingredientBag + plan.cropBag where stack.quantity > 0 && stack.catalogueItemID == nil {
                if let name = stack.name, !name.isEmpty, !RecipeGuide.isPublicItemID(stack.itemID) {
                    items.append((name, stack))
                }
            }
            return items.sorted { ($0.1.label, $0.0) < ($1.1.label, $1.0) }
        }
    }

    /// A search can ask the player to choose an exact item before comparing any gifts.
    public struct Answer: Sendable {
        public enum Outcome: Sendable {
            case choose([NameMatching.Entry])
            case notFound
            case missing(String)
            case matches(Matches)
        }

        public let outcome: Outcome
        public let notice: String?

        public var text: String { text(copy: .tool) }

        public func text(copy: AdviceLanguage) -> String {
            switch outcome {
            case .choose(let options):
                if copy == .player {
                    return ([copy.core("Which item do you mean? Choose one of these names.")] + options.map(\.name)).joined(separator: "\n")
                }
                return (["Which item do you mean? Ask the player, then pass its catalogue ID as item."] + options.map(\.line)
                        + ["Miracle Parade search index"]).joined(separator: "\n")
            case .notFound:
                return copy == .player
                    ? copy.core("I couldn’t find that item in the public catalogue. Try the name shown in the game.")
                    : "No item in the public catalogue has that name. Try the item's name as it appears in the game, or its catalogue ID."
            case .missing(let id):
                return copy.core("Miracle Parade no longer lists %@. Try the item's name as it appears in the game.", id)
            case .matches(let result):
                return result.text(copy: copy)
            }
        }
    }

    /// The planet's dated roster and other listed reactions stay in separate groups, including unknowns.
    public struct Matches: Sendable {
        public let itemName, id: String
        public let kind: String?
        public let traits: String
        public let rosterHeading: String?
        public let local, others: [Line]
        public let rosterNotes: [String]
        public let needsClock: Bool
        public let noReaction, noPreferences: [String]
        public let sourcedTips: [SourcedTip]
        let sample: Bool

        var text: String { text(copy: .tool) }

        func text(copy: AdviceLanguage) -> String {
            let title = copy == .player ? copy.core("Who would like %@?", itemName)
                : "Who would like \(itemName) [\(id)]" + (kind.map { " · " + $0 } ?? "")
            var lines = [title, traits]
            if let rosterHeading { lines.append(rosterHeading) }
            lines += local.map { $0.text(copy: copy) }
            lines += rosterNotes
            if needsClock {
                lines.append(copy == .player
                    ? copy.core("Tell Sprout your game server or when the next reset is to check today’s reported gifts.")
                    : "Give the game server or the next reset in clock to see which gifts are already reported today.")
            }
            lines.append(copy.core(rosterHeading == nil ? "Neighbors" : "Other Neighbors"))
            lines += others.isEmpty ? [copy.core("No other Neighbor has a listed reaction to this item.")] : others.map { $0.text(copy: copy) }
            if !noReaction.isEmpty { lines.append(copy.core("No listed reaction · %@", copy.names(noReaction))) }
            if !noPreferences.isEmpty { lines.append(copy.core("No gift preferences published · %@", copy.names(noPreferences))) }
            if !sourcedTips.isEmpty {
                lines.append(copy.core("Community gift tips · separate from catalogue reactions"))
                lines += sourcedTips.map { $0.text(copy: copy) }
            }
            if sample {
                lines.append(copy.core("Sample planet · fictional gift preferences"))
            } else {
                lines.append(GiftFinder.coverage(copy: copy))
                lines.append("Miracle Parade · " + GiftFinder.neighborSource.absoluteString)
            }
            return lines.joined(separator: "\n")
        }
    }

    /// A shared resource choice that applies to the exact item or a supported exact category key.
    public struct SourcedTip: Sendable {
        public let neighbor, item, basis, reaction, how, why: String
        public let sources: [String]

        /// Describe the tip's evidence without turning it into a catalogue reaction.
        public func evidence(copy: AdviceLanguage) -> String {
            switch basis {
            case "exact": copy.core("Exact catalogue item")
            case "category": copy.core("Listed category")
            default: copy.core("Community guide")
            }
        }

        func text(copy: AdviceLanguage) -> String {
            let reactionText: String
            switch reaction {
            case "loved": reactionText = copy.core("Guide reaction: loved")
            case "liked": reactionText = copy.core("Guide reaction: liked")
            default: reactionText = copy.core("Community guide suggestion only")
            }
            return ([copy.core("%@ · %@", neighbor, item), evidence(copy: copy), reactionText, how, why] + sources)
                .filter { !$0.isEmpty }.joined(separator: "\n  ")
        }
    }

    public static func answer(_ text: String, using reader: CatalogueReader, planet: Planet?, language: String = "eng") async throws -> String {
        try await lookup(text, using: reader, planet: planet, language: language).text
    }

    /// Match locally against whole public tables. Only the page needs the age of an offline copy.
    public static func lookup(_ text: String, using reader: CatalogueReader, planet: Planet?, language: String = "eng",
                              copy: AdviceLanguage = .tool) async throws -> Answer {
        try await lookupReplies(text, using: reader, planet: planet, language: language, copies: [copy])[0]
    }

    /// The app and model use the same item, roster and preference read.
    public static func lookupReplies(_ text: String, using reader: CatalogueReader, planet: Planet?,
                                     language: String, copies: [AdviceLanguage]) async throws -> [Answer] {
        let (table, neighborsDate) = try await neighborTable(using: reader, language: language)
        let (resolution, indexDate) = try await resolveItem(text, using: reader, language: language)
        func result(_ outcome: Answer.Outcome, itemDate: Date? = nil, copy: AdviceLanguage) -> Answer {
            let dates = [neighborsDate, indexDate, itemDate]
            let notice = dates.compactMap { $0 }.min().map {
                copy.core("Gift guide · Saved reference from %@. Check preferences in game.", copy.stamp($0))
            }
            return Answer(outcome: outcome, notice: notice)
        }
        let id: String
        switch resolution {
        case .item(let found): id = found
        case .choose(let options): return copies.map { result(.choose(options), copy: $0) }
        case .notFound: return copies.map { result(.notFound, copy: $0) }
        }
        let (item, itemDate) = try await itemRow(id, using: reader, language: language)
        guard let item else { return copies.map { result(.missing(id), itemDate: itemDate, copy: $0) } }
        return copies.map { copy in
            result(.matches(compare(item, id: id, table: table, planet: planet, language: language, copy: copy)),
                   itemDate: itemDate, copy: copy)
        }
    }

    /// The practice calendar already contains the two fictional Neighbors' exact gift lists.
    /// Use those listings with the same comparison and never ask for a real catalogue table.
    /// Names from the player's game language are shown and accepted beside the English ones.
    public static func sampleLookup(_ text: String, visits: [NeighborGuide.Visit], planet: Planet?,
                                    names: GameNames = GameNames(), copy: AdviceLanguage = .tool) -> Answer {
        let gifts = visits.flatMap(\.gifts)
        let key = RecipeGuide.catalogueNameKey(text)
        let options = gifts.filter { gift in
            gift.id == text || [gift.title, names.name(gift.id, fallback: gift.title)].contains {
                RecipeGuide.catalogueNameKey($0).contains(key)
            }
        }
        let ids = Set(options.map(\.id))
        guard let gift = options.first else { return Answer(outcome: .notFound, notice: nil) }
        if ids.count > 1 {
            let entries = ids.sorted().compactMap { id -> NameMatching.Entry? in
                guard let title = options.first(where: { $0.id == id })?.title else { return nil }
                return .init(id: id, name: names.name(id, fallback: title), alt: nil, kind: nil, slug: nil, catalogueNumber: nil)
            }
            return Answer(outcome: .choose(entries), notice: nil)
        }
        let table = visits.map { visit in
            func listings(_ reaction: NeighborGuide.Reaction) -> CatalogueValue {
                .list(visit.gifts.filter { $0.reaction == reaction }.map { .fields(["id": .text($0.id)]) })
            }
            return Neighbor(row: .fields([
                "id": .text(visit.neighbor.id), "name": .fields(["eng": .text(visit.neighbor.title)]),
                "lovedGifts": listings(.loved), "likedGifts": listings(.liked), "dislikedGifts": listings(.disliked)
            ]))
        }
        let item = CatalogueValue.fields(["name": .fields(["eng": .text(gift.title)])])
        return Answer(outcome: .matches(compare(item, id: gift.id, table: table, planet: planet, language: "eng", sample: true, copy: copy)), notice: nil)
    }

    static func compare(_ row: CatalogueValue, id: String, table: [Neighbor], planet: Planet?,
                        language: String, sample: Bool = false, copy: AdviceLanguage = .tool,
                        guide: [String: EasyGifts.Row]? = nil) -> Matches {
        let tags = itemTags(row, language: language)
        let itemName = row["name"]?.localized(language) ?? id
        let traits = tags.isEmpty ? copy.core("No published traits to compare. Only exact gift listings apply.")
            : copy.core("Traits compared · %@", copy.names(tags.map { trait in
                let evidence = copy == .player ? trait.displayEvidence : trait.via
                return "\(label(trait.tag, copy: copy)) (\(evidence))"
            }))

        let roster = planet?.card.flatMap { $0.observedAt <= (planet?.now ?? .now) ? $0.roster : nil }
        var here: [String: (name: String, favor: Int?)] = [:]
        var unmatched: [String] = []
        if let roster {
            for name in roster.names {
                let key = ReportedVisit.nameKey(name)
                let ids = Set(table.filter { $0.keys.contains(key) }.map(\.id))
                if ids.count == 1, let only = ids.first { here[only] = (name, roster.favorLevel(for: name)) } else { unmatched.append(name) }
            }
        }
        var local: [Line] = []
        var known: [Line] = []
        var blockedTipSlugs = Set<String>()
        var noReaction: [String] = []
        var noPreferences: [String] = []
        var seen = Set<String>()
        for neighbor in table where seen.insert(neighbor.id).inserted {
            let (reaction, reasons) = neighbor.reaction(to: id, tags: tags)
            if reaction == .disliked || reaction == .mixed, let slug = neighbor.row["slug"]?.string {
                blockedTipSlugs.insert(slug)
            }
            let mine = here[neighbor.id]
            let timing = mine.flatMap { mine in
                planet.flatMap { planet in planet.giftCutoff.map { planet.plan.giftTiming(for: mine.name, since: $0, through: planet.now) } }
            }
            let line = Line(name: language == "eng" ? (mine?.name ?? neighbor.name) : neighbor.name, reaction: reaction, reasons: reasons,
                            preferencesPublished: reaction == .unknown ? neighbor.publishesPreferences : nil,
                            favorLevel: mine?.favor, giftToday: timing)
            if mine != nil {
                local.append(line)
            } else if reaction == .unknown {
                // Shopkeepers and other staff have no gift preferences. Naming them here reads as if they might take one.
                if neighbor.publishesPreferences { noReaction.append(line.name) }
                else if neighbor.row["role"]?.string != "npc" { noPreferences.append(line.name) }
            } else {
                known.append(line)
            }
        }
        local.sort { $0.order < $1.order }
        known.sort { $0.order < $1.order }

        var rosterHeading: String?
        var notes: [String] = []
        if let planet {
            if let card = planet.card, let roster {
                rosterHeading = copy.core("On your planet · Saved roster · %@ · %@", card.source, copy.stamp(card.observedAt))
                if local.isEmpty { notes.append(copy.core("No Neighbor on the saved roster matched the catalogue.")) }
                if !unmatched.isEmpty { notes.append(copy.core("Roster names the catalogue could not match · %@", copy.names(unmatched))) }
                let coverage = roster.coverage(copy: copy)
                if !coverage.isEmpty { notes.append(coverage) }
            } else {
                notes.append(copy.core("No dated roster is saved for this planet. Share a Planet Card with its Neighbors to put them first."))
            }
        } else {
            notes.append(copy.core("Open a planet to put its Neighbors first with their Favor and today's reported gifts."))
        }
        let tips = sample ? [] : sourcedTips(itemID: id, itemName: itemName, kind: row["kind"]?.string,
                                             language: language, excluding: blockedTipSlugs, guide: guide ?? EasyGifts.guide)
        return Matches(itemName: itemName, id: id, kind: row["kind"]?.string, traits: traits,
                       rosterHeading: rosterHeading, local: local, others: known, rosterNotes: notes,
                       needsClock: planet?.giftCutoff == nil && !local.isEmpty,
                       noReaction: noReaction.sorted(), noPreferences: noPreferences.sorted(), sourcedTips: tips, sample: sample)
    }

    private static func sourcedTips(itemID: String, itemName: String, kind: String?, language: String,
                                    excluding blocked: Set<String>, guide: [String: EasyGifts.Row]) -> [SourcedTip] {
        var tips: [SourcedTip] = []
        for slug in guide.keys.sorted() where !blocked.contains(slug) {
            guard let row = guide[slug] else { continue }
            for choice in [row.first] + row.alternatives {
                let matchesMappedFlower = choice.basis == .category && kind == "forage"
                    && (choice.matchingIDs?.contains(itemID) ?? false)
                guard choice.id == itemID || matchesMappedFlower else { continue }
                func localized(_ field: [String: String]) -> String { field[language] ?? field["eng"] ?? "" }
                tips.append(SourcedTip(neighbor: row.names[language] ?? row.names["eng"] ?? slug, item: itemName,
                                       basis: choice.basis.rawValue, reaction: choice.reaction.rawValue, how: localized(choice.how),
                                       why: localized(choice.why), sources: choice.sources ?? []))
                break
            }
        }
        return tips
    }
}
