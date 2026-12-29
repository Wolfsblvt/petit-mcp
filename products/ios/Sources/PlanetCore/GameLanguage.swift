import Foundation

/// The game's catalogue codes are independent of the language of the app's controls.
public enum GameLanguage: String, CaseIterable, Codable, Sendable {
    case eng, deu, fra, spa, por, ita, rus, tur, vie, tha, jpn, kor, chs, cht

    public var label: String {
        switch self {
        case .eng: "English"
        case .deu: "Deutsch"
        case .fra: "Français"
        case .spa: "Español"
        case .por: "Português"
        case .ita: "Italiano"
        case .rus: "Русский"
        case .tur: "Türkçe"
        case .vie: "Tiếng Việt"
        case .tha: "ไทย"
        case .jpn: "日本語"
        case .kor: "한국어"
        case .chs: "简体中文"
        case .cht: "繁體中文"
        }
    }

    public static let preferenceKey = "gameLanguage"
    /// Whether the player picked a language, rather than following the device.
    public static var isChosen: Bool { UserDefaults.standard.string(forKey: preferenceKey) != nil }
    public static var selected: Self {
        UserDefaults.standard.string(forKey: preferenceKey).flatMap(Self.init(rawValue:))
            ?? preferred([PlayerLanguage.identifier])
    }

    private static let codes: [String: Self] = [
        "en": .eng, "de": .deu, "fr": .fra, "es": .spa, "pt": .por, "it": .ita,
        "ru": .rus, "tr": .tur, "vi": .vie, "th": .tha, "ja": .jpn, "ko": .kor
    ]

    /// The Apple language tag of the same language, for the texts the app ships itself.
    var languageTag: String {
        switch self {
        case .chs: "zh-Hans"
        case .cht: "zh-Hant"
        default: Self.codes.first { $0.value == self }?.key ?? "en"
        }
    }

    /// The same Miracle Parade page in this language. The site puts our language code in front of the path, except for English.
    public func page(for url: URL) -> URL {
        guard self != .eng, url.host?.lowercased() == "miracleparade.com",
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        let path = parts.percentEncodedPath
        if let first = path.split(separator: "/").first, Self(rawValue: String(first)) != nil { return url }
        parts.percentEncodedPath = "/" + rawValue + (path == "/" ? "" : path)
        return parts.url ?? url
    }

    /// Use the first supported device preference. An explicit Chinese script wins over the region.
    public static func preferred(_ identifiers: [String]) -> Self {
        for identifier in identifiers {
            let parts = identifier.lowercased().split { $0 == "-" || $0 == "_" }
            guard let base = parts.first else { continue }
            if base == "zh" {
                if parts.contains("hant") { return .cht }
                if parts.contains("hans") { return .chs }
                return parts.contains(where: { ["tw", "hk", "mo"].contains($0) }) ? .cht : .chs
            }
            if let code = codes[String(base)] { return code }
        }
        return .eng
    }
}

extension Dictionary where Key == String, Value == String {
    func gameName(_ language: String) -> String? {
        self[language].flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } ?? self["eng"]
    }
}

/// A read-only presentation of public names. The journal always keeps the original observation.
public struct GameNames: Codable, Sendable {
    public private(set) var language: GameLanguage
    public var code: String { language.rawValue }
    public var isEmpty: Bool { entries.isEmpty }
    private struct Names: Codable, Sendable {
        let display: String
        let english: String?
        // Older indexes can still supply matching and English names. They cannot certify a translation.
        let confirmedLanguage: GameLanguage?
    }
    private var entries: [String: Names] = [:]
    private var slugs: [String: String] = [:]
    private var marketIDs: [String: String] = [:]
    private var neighbors: [String: String] = [:]

    public init(language: GameLanguage = .eng) { self.language = language }

    init(language: GameLanguage, rows: [(row: IndexName, english: IndexName?)]) {
        self.init(language: language)
        var ambiguous = Set<String>()
        for (row, english) in rows {
            guard let display = row.displayName ?? english?.displayName else { continue }
            entries[row.id] = Names(display: display, english: english?.displayName,
                                    confirmedLanguage: !row.isEnglishFallback && row.displayName != nil ? language : nil)
            if (row.kind ?? english?.kind) == "neighbor", let name = english?.displayName ?? row.displayName {
                neighbors[ReportedVisit.nameKey(name)] = display
            }
            if let slug = row.slug ?? english?.slug, let kind = row.kind ?? english?.kind {
                let key = kind + "/" + slug
                if let previous = slugs[key], previous != row.id { ambiguous.insert(key) }
                slugs[key] = row.id
            }
            // Starmigo uses the numeric suffix of a crop or forage ID. A collision is unresolved.
            if row.id.hasPrefix("crop.") || row.id.hasPrefix("forage.") {
                let suffix = String(row.id.dropFirst(row.id.hasPrefix("crop.") ? 5 : 7))
                guard !suffix.isEmpty, suffix.utf8.allSatisfy({ (48...57).contains($0) }) else { continue }
                if let previous = marketIDs[suffix], previous != row.id { ambiguous.insert(suffix) }
                marketIDs[suffix] = row.id
            }
        }
        for key in ambiguous {
            slugs[key] = nil
            marketIDs[key] = nil
        }
    }

    /// Preserve the requested language for other guides when only English labels are available.
    func forLanguage(_ language: GameLanguage) -> Self {
        var copy = self
        copy.language = language
        return copy
    }

    public func name(_ id: String?, fallback: String) -> String {
        id.flatMap { entries[$0]?.display } ?? SampleNames.display(fallback, language: language)
    }

    public func market(_ id: String?, fallback: String) -> String {
        name(id.flatMap { marketIDs[$0] }, fallback: fallback)
    }

    /// A player-facing market label carries uncertainty about a missing translated name.
    public func playerMarket(_ id: String?, fallback: String?) -> String {
        let label = id.map { fallback == "Item " + $0 } == true ? nil : fallback
        return playerLabel(id.flatMap { marketIDs[$0] }, fallback: label, reference: id)
    }

    public func playerBid(_ bid: HomeShopReading.Bid) -> String {
        playerMarket(bid.itemID, fallback: bid.name)
    }

    /// Resolve a published crop label only when the catalogue supplies an unambiguous exact match.
    public func playerCropLabel(_ label: String) -> String {
        guard language != .eng else { return label }
        let matches = entries.filter { id, entry in
            id.hasPrefix("crop.") && (entry.english == label || entry.display == label)
        }
        return playerName(matches.count == 1 ? matches.first?.key : nil, fallback: label)
    }

    /// Preserve player labels and mark catalogue names whose selected spelling is unknown.
    public func playerStack(_ stack: BagCrop) -> String {
        if stack.isPersonalItem { return stack.label }
        let id = stack.catalogueItemID ?? marketIDs[stack.itemID] ?? stack.itemID
        return playerLabel(id, fallback: stack.name, reference: stack.itemID)
    }

    public func bid(_ bid: HomeShopReading.Bid) -> String {
        market(bid.itemID, fallback: bid.label)
    }

    public func note(_ note: CollectionNote) -> String {
        name(note.catalogueID, fallback: note.name)
    }

    public func stack(_ stack: BagCrop) -> String {
        if stack.isPersonalItem { return stack.label }
        if let id = stack.catalogueItemID { return name(id, fallback: stack.label) }
        return name(stack.itemID, fallback: market(stack.itemID, fallback: stack.label))
    }

    public func watch(_ watch: PriceWatch) -> String {
        let title = market(watch.itemID, fallback: watch.name)
        return "\(title) [\(watch.itemID)] · target \(watch.minimum) Dough per unit"
    }

    /// Format the watch for the app without exposing a known grade's locator.
    public func playerWatch(_ watch: PriceWatch) -> String {
        watch.label(names: self, copy: .player)
    }

    public func requirement(_ slot: RecipeRequirement) -> String {
        guard let item = slot.choices.first, slot.label == item.name || slot.label == item.id else { return slot.label }
        return name(item.id, fallback: slot.label)
    }

    public func recipe(_ recipe: SavedRecipe) -> String {
        name(recipe.recipeID ?? slugs["recipe/" + recipe.slug], fallback: recipe.title)
    }

    public func ingredients(_ recipe: SavedRecipe) -> [String] {
        guard let slots = recipe.requirements, slots.count == recipe.ingredients.count else { return recipe.ingredients }
        return zip(slots, recipe.ingredients).map { slot, original in
            let title = requirement(slot)
            let examples = slot.choices.prefix(slot.examples ?? slot.choices.count)
            let labels = examples.map { name($0.id, fallback: $0.name) }
            guard title != slot.label || labels != examples.map(\.name) else { return original }
            let quantity = slot.quantity.map { "\($0) × " } ?? ""
            let options = original.contains(" — options: ") && !labels.isEmpty ? " — options: " + labels.joined(separator: ", ") : ""
            return quantity + title + options
        }
    }

    /// Format confirmed ingredient names and mark fallback names without rewriting the saved recipe.
    func playerIngredients(_ recipe: SavedRecipe, copy: AdviceLanguage) -> [String] {
        guard copy.usesLocalizedProse || language != .eng else { return recipe.ingredients }
        guard let slots = recipe.requirements, slots.count == recipe.ingredients.count else { return recipe.ingredients }
        return zip(slots, recipe.ingredients).map { slot, original in
            let title = slot.choices.first.map { item in
                slot.label == item.name || slot.label == item.id ? playerName(item.id, fallback: slot.label) : slot.label
            } ?? slot.label
            let quantity = slot.quantity.map { "\($0) × " } ?? ""
            let examples = slot.choices.prefix(slot.examples ?? slot.choices.count)
            guard original.contains(" — options: "), !examples.isEmpty else { return quantity + title }
            return copy.core("%@%@ — options: %@", quantity, title,
                             copy.names(examples.map { playerName($0.id, fallback: $0.name) }))
        }
    }

    public func neighbor(_ visit: SavedGiftVisit) -> String {
        name(slugs["neighbor/" + visit.neighborSlug], fallback: visit.neighborName)
    }

    /// Planet Cards list residents by name. Someone the catalogue does not know keeps the Card's spelling.
    public func neighbor(named name: String) -> String {
        neighbors[ReportedVisit.nameKey(name)] ?? SampleNames.display(name, language: language)
    }

    /// A roster name can be reported in either language. Localize only an unambiguous catalogue match.
    func playerNeighbor(named name: String) -> String {
        guard language != .eng else { return neighbor(named: name) }
        let key = ReportedVisit.nameKey(name)
        let matches = slugs.filter { slug, id in
            guard slug.hasPrefix("neighbor/"), let entry = entries[id] else { return false }
            return [entry.english, entry.display].compactMap { $0 }.contains { ReportedVisit.nameKey($0) == key }
        }
        let ids = Set(matches.values)
        return playerName(ids.count == 1 ? ids.first : nil, fallback: name)
    }

    /// Only the generated title follows the catalogue. A renamed goal is player prose.
    public func goal(_ goal: PlayGoal) -> String {
        if let recipe = goal.recipe {
            let title = self.recipe(recipe)
            if goal.title == recipe.title { return title }
            if goal.title == recipe.defaultGoalTitle { return (recipe.isMaterialCraft ? "Craft " : "Cook ") + title }
        }
        if let visit = goal.giftVisit, goal.title == "Visit " + visit.neighborName {
            return "Visit " + neighbor(visit)
        }
        return goal.title
    }

    /// Present generated goal titles using catalogue evidence and a complete app-language phrase.
    /// A player-edited title is their own text. Stored titles and tool output use `goal(_:)`.
    public func playerGoal(_ goal: PlayGoal) -> String {
        if let recipe = goal.recipe, goal.title == recipe.title || goal.title == recipe.defaultGoalTitle {
            let id = recipe.recipeID ?? slugs["recipe/" + recipe.slug]
            let name = playerName(id, fallback: recipe.title)
            if goal.title == recipe.title { return name }
            return recipe.isMaterialCraft ? String(localized: "Craft \(name)", bundle: .module)
                : String(localized: "Cook \(name)", bundle: .module)
        }
        if let visit = goal.giftVisit, goal.title == "Visit " + visit.neighborName {
            let name = playerName(slugs["neighbor/" + visit.neighborSlug], fallback: visit.neighborName)
            return String(localized: "Visit \(name)", bundle: .module)
        }
        if goal.moveIn != nil, goal.title == "Plan a move-in" {
            return AdviceLanguage.player.core("Plan a move-in")
        }
        if let sighting = goal.sighting, goal.title == "Revisit a sighting · " + CreatureGuide.habitatTitle(sighting.habitat) {
            let habitat = CreatureGuide.habitatTitle(sighting.habitat, copy: .player)
            return AdviceLanguage.player.core("Revisit a sighting · %@", habitat)
        }
        return goal.title
    }

    /// A recipe title from the selected game catalogue, with an explicit fallback.
    public func playerRecipe(_ recipe: SavedRecipe) -> String {
        playerName(recipe.recipeID ?? slugs["recipe/" + recipe.slug], fallback: recipe.title)
    }

    /// Name a recipe search result whose locator is a public slug.
    public func playerRecipe(slug: String, fallback: String) -> String {
        playerName(slugs["recipe/" + slug], fallback: fallback)
    }

    /// Show a catalogue label with its selected-language evidence.
    public func playerName(_ id: String?, fallback: String) -> String {
        playerLabel(id, fallback: fallback, reference: id)
    }

    private func playerLabel(_ id: String?, fallback: String?, reference: String?) -> String {
        let entry = id.flatMap { entries[$0] }
        let fallback = fallback?.trimmingCharacters(in: .whitespacesAndNewlines)
        // The sample's made-up names are ours, so their translation is certain.
        if entry == nil, let fallback, let sample = SampleNames.translated(fallback, language: language) { return sample }
        guard let label = entry?.display ?? fallback, !label.isEmpty, label != id, label != reference else {
            let copy = AdviceLanguage.player
            return reference.map { copy.core("Unnamed item (%@)", $0) } ?? copy.core("Unnamed item")
        }
        guard language != .eng, entry?.confirmedLanguage != language else { return label }
        return String(localized: "\(label) (game name unconfirmed)", bundle: .module,
                      comment: "Keep the available spelling when a name in the chosen game language is unverified.")
    }

    public func packingNote(_ gift: SavedGiftVisit) -> String {
        let item = name(gift.giftID, fallback: gift.giftName)
        return "Bring \(item) to \(neighbor(gift)). Catalogue reaction: \(gift.reaction.rawValue)."
    }

    public func playerPackingNote(_ gift: SavedGiftVisit) -> String {
        let copy = AdviceLanguage.player
        let item = playerName(gift.giftID, fallback: gift.giftName)
        let neighbor = playerName(slugs["neighbor/" + gift.neighborSlug], fallback: gift.neighborName)
        return copy.core("Bring %@ to %@. Catalogue reaction: %@.", item, neighbor, gift.reaction.label(copy: copy))
    }

    /// Any part of a name in the player's own language matches, so “Erdbe” finds Erdbeere and “brot” finds Weizenbrot.
    /// Aliases from another language need whole words: “Brot” must not find “Broth”.
    public static func finds(_ query: String, in names: [String?], aliases: [String?] = []) -> Bool {
        let key = RecipeGuide.catalogueNameKey(query)
        guard !key.isEmpty else { return false }
        return names.compactMap { $0 }.contains { $0.localizedStandardContains(query) || RecipeGuide.catalogueNameKey($0).contains(key) }
            || aliases.compactMap { $0 }.contains { containsWords($0, query: query) }
    }

    /// Match consecutive whole words in a published name.
    static func containsWords(_ name: String, query: String) -> Bool {
        let wanted = ItemKind.words(query)
        let words = ItemKind.words(name)
        guard !wanted.isEmpty, wanted.count <= words.count else { return false }
        return (0...(words.count - wanted.count)).contains { start in
            words[start..<(start + wanted.count)].elementsEqual(wanted)
        }
    }

    public func matches(_ id: String?, query: String) -> Bool {
        guard let id, let entry = entries[id] else { return false }
        return Self.finds(query, in: [entry.display], aliases: [entry.english])
    }

    public func matchesMarket(_ id: String?, query: String) -> Bool {
        matches(id.flatMap { marketIDs[$0] }, query: query)
    }

    func matches(_ goal: PlayGoal, query: String) -> Bool {
        if let recipe = goal.recipe, matches(recipe.recipeID ?? slugs["recipe/" + recipe.slug], query: query) { return true }
        if let wish = goal.moveIn, matches(wish.id, query: query) { return true }
        if let visit = goal.giftVisit, matches(slugs["neighbor/" + visit.neighborSlug], query: query) { return true }
        return goal.packingItems.contains { matches($0.id, query: query) }
            || goal.setup?.items.contains { matches($0.selectedID, query: query) } == true
    }
}
