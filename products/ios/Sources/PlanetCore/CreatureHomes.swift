import Foundation

/// Creature care joins whole public tables to the current planet's dated records on the device.
public enum CreatureHomes {
    public struct Home: Identifiable, Sendable {
        public let id, name, size, purpose: String
        public let acquisition, shopOffers: [String]
        public var lines: [String] { [purpose, size] + acquisition + shopOffers }
    }

    public struct Attraction: Identifiable, Sendable {
        public let id, name: String
        public let creatures: [String]
        public var line: String { name + " · " + creatures.joined(separator: ", ") }
    }

    public struct Report: Sendable {
        public let homes: [Home]
        public let attractions: [Attraction]
        public let notes: [String]
        public let catchClues: [String]
        public let crafting: String?

        public var text: String {
            var sections = notes + catchClues
            sections += homes.map { ([$0.name] + $0.lines).joined(separator: "\n") }
            if let crafting { sections.append(crafting) }
            sections += attractions.map(\.line)
            sections.append("Miracle Parade · https://miracleparade.com/furniture · https://miracleparade.com/guides/vignettes")
            return sections.joined(separator: "\n\n")
        }
    }

    public static let petNote = "The public guides I’m using don’t list dogs, cats or other pets that follow you. You can look for homes made for fish, insects or shore creatures, or build a Vignette that attracts a visitor."
    public static let limits = "The size is how much floor space the home takes up. The guide doesn’t say exactly which creatures fit, how many fit, or whether you can take one out again. Check in game before placing a favorite."

    // The leaf type identifies a home. These published rows describe a narrower intended group.
    private static let specialties: [String: CatchGuide.Kind] = [
        "furniture.1816": .fish, "furniture.1817": .fish, "furniture.1818": .fish,
        "furniture.1819": .bug, "furniture.1820": .bug, "furniture.1821": .bug,
        "furniture.1822": .shore, "furniture.1823": .shore
    ]

    public static func load(kind: CatchGuide.Kind? = nil, creature: String? = nil, language: String = "eng",
                            plan: PlayGoals? = nil, using reader: CatalogueReader = .shared, copy: AdviceLanguage = .tool) async throws -> Report {
        async let furniture = try? reader.furnitureTable(language: language)
        async let creatures = try? CatchGuide.loadTable(using: reader, language: language)
        async let vignettes = try? reader.referenceTable("vignettes", language: language)
        let furnitureTable = await furniture
        let creatureTable = await creatures
        let rows = creatureTable?.rows ?? []
        let selected = selection(rows, kind: kind, creature: creature, language: language, plan: plan, copy: copy)
        let homes = (furnitureTable?.pieces ?? []).filter { piece in
            guard piece.leafType == "furniture:eco-tank" else { return false }
            guard let kind = selected.kind, let specialty = specialties[piece.id] else { return true }
            return kind == specialty
        }
        let craftIDs = Set(homes.filter(\.craftable).map(\.id))
        var crafting: String?
        if !craftIDs.isEmpty {
            var question = CraftGuide.Question()
            question.language = language
            question.limit = 12
            crafting = try? await CraftGuide.report(question, using: reader, plan: plan, itemIDs: craftIDs, copy: copy)
        }
        let table = await vignettes
        let attractions = table?.vignetteAttractions(for: selected.ids, localizedNames: true).map {
            Attraction(id: $0.match.id, name: $0.name, creatures: $0.creatures.map(\.title))
        } ?? []
        try Task.checkCancellation()
        if furnitureTable == nil && table == nil && rows.isEmpty {
            throw CatalogueReader.Failure.unavailable
        }

        var notes = selected.notes
        if let date = creatureTable?.date {
            notes.append(copy.core("Creatures · Saved reference from %@. Check catches in game.", copy.stamp(date)))
        }
        if furnitureTable == nil { notes.append(copy.core("The furniture guide could not be read.")) }
        else if homes.isEmpty { notes.append(copy.core("The furniture table returned no matching creature homes.")) }
        if furnitureTable?.pricesAvailable == false { notes.append(copy.core("Shop listings could not be read.")) }
        if crafting == nil && !craftIDs.isEmpty { notes.append(copy.core("Recipe materials could not be read.")) }
        if table == nil { notes.append(copy.core("The Vignette guide could not be read.")) }
        else if attractions.isEmpty { notes.append(copy.core("The Vignette guide lists no attractions for this selection.")) }
        notes.append(copy.core(limits))
        return Report(homes: homes.map { home($0, copy: copy) }, attractions: attractions, notes: notes,
                      catchClues: selected.catchClues, crafting: crafting)
    }

    private static func selection(_ rows: [CatalogueValue], kind: CatchGuide.Kind?, creature: String?,
                                  language: String, plan: PlayGoals?, copy: AdviceLanguage)
        -> (kind: CatchGuide.Kind?, ids: Set<String>?, notes: [String], catchClues: [String]) {
        var notes = kind == nil && creature == nil ? [copy.core(petNote)] : []
        if let creature {
            let query = RecipeGuide.catalogueNameKey(creature)
            let matches = rows.filter { row in
                [row["id"]?.string, row["slug"]?.string, row["name"]?.localized(language), row["name"]?.english]
                    .compactMap { $0 }.map(RecipeGuide.catalogueNameKey).contains(query)
            }
            if matches.count == 1, let row = matches.first, let id = row["id"]?.string,
               let group = row["category"]?.string.flatMap({ CatchGuide.categoryKind[$0] }) {
                let name = row["name"]?.localized(language) ?? id
                let marks = plan.map { CatchGuide.marks(for: rows, plan: $0, language: language).evidence[id] ?? [] } ?? []
                if marks.contains(where: { $0.kind == "discovered" }) {
                    notes.append(copy.core("You saved a discovery for %@. Check your bag to see if you still have one.", name))
                }
                var clues = [copy.core("Where to find %@", name)]
                if let habitat = CreatureGuide.habitatTitle(of: row, language: language) { clues.append(copy.core(habitat)) }
                let windows = CatchGuide.listedWindows(row["spawn"]?.array ?? [], localized: copy.usesLocalizedProse)
                clues += windows.isEmpty ? [copy.core("The catch guide has no listed windows.")] : windows
                return (group, [id], notes, clues)
            }
            if matches.count > 1 {
                let choices = matches.compactMap { row -> String? in
                    guard let id = row["id"]?.string else { return nil }
                    return (row["name"]?.localized(language) ?? id) + " [\(id)]"
                }
                notes.append(copy.core("Which creature do you mean? %@", copy.names(choices)))
            } else if rows.isEmpty {
                notes.append(copy.core("The public catch list could not be read."))
            } else {
                notes += [copy.core("I couldn’t match that name in the public catch list."), copy.core(petNote)]
            }
        }
        let ids = kind.flatMap { group -> Set<String>? in
            guard !rows.isEmpty else { return nil }
            return Set(rows.compactMap { row in
                row["category"]?.string.flatMap { CatchGuide.categoryKind[$0] } == group ? row["id"]?.string : nil
            })
        }
        return (kind, ids, notes, [])
    }

    private static func home(_ piece: FurniturePiece, copy: AdviceLanguage) -> Home {
        let purpose = switch specialties[piece.id] {
        case .fish: "Made for fish"
        case .bug: "Made for insects"
        case .shore: "Made for shore creatures"
        case nil: "The guide gives no specific creature group for this home."
        }
        return Home(id: piece.id, name: piece.name, size: piece.size.map { copy.core("%@ tiles", $0.label) } ?? copy.core("Size unlisted"),
                    purpose: copy.core(purpose), acquisition: piece.sources,
                    shopOffers: piece.prices.map { copy.usesLocalizedProse ? $0.shop + " · " + $0.presentation(copy: copy) : $0.line() })
    }
}
