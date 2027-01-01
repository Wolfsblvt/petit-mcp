import Foundation

extension VoyageGuide {
    /// Find a public Starboat upgrade answer without forwarding the player's wording.
    public static func upgradeReport(_ query: String, reader: CatalogueReader, language: String) async throws -> String? {
        let text = query.lowercased()
        let words = text.split { !$0.isLetter }.map(String.init)
        let phrase = " " + words.joined(separator: " ") + " "
        let parts = ["battery pack", "akkupaket", "lumia booster", "lumia triebwerk", "propulseur lumia", "lumiapropulsor",
                     "nitro lúmia", "propulsore lumia", "wandering star", "wandering stars", "wandernder stern",
                     "wandernde sterne", "estrella viajera"]
        let boats = ["starboat", "star boat", "sternenboot", "barca estelar", "barco estelar", "vaisseau stellaire",
                     "bateau stellaire", "barca stellare", "звёздная лодка", "звездная лодка", "yıldız teknesi", "thuyền sao"]
        let general = Set(["boat", "boot", "barco", "barca", "bateau", "navire", "nave", "лодка", "tekne", "thuyền"])
        let upgrades = Set(["upgrade", "upgrades", "further", "farther", "range", "boost", "boosts", "booster", "battery",
                            "verbessern", "reichweite", "weiter", "aufrüsten", "améliorer", "portée", "loin",
                            "mejorar", "alcance", "lejos", "melhorar", "longe", "migliorare", "lontano",
                            "улучшить", "дальность", "yükseltme", "menzil", "nâng", "xa"])
        let named = boats.contains { phrase.contains(" " + $0 + " ") }
        let unsegmented = ["เรือแห่งดวงดาว", "スターボート", "별하늘 조각배", "星空小舟", "旅行漂流星", "ルミアブースター"]
        guard parts.contains(where: { phrase.contains(" " + $0 + " ") }) || unsegmented.contains(where: { text.contains($0) })
                || (named && boats.contains(words.joined(separator: " ")))
                || ((named || !general.isDisjoint(with: words)) && !upgrades.isDisjoint(with: words)) else { return nil }
        let table = "https://miracleparade.com/data/upgrades"
        let stars = "https://miracleparade.com/guides/islet-health-and-puzzles"
        let earning = "Earn Wandering Stars by listening to Traveler’s Audio Logs at En Root Signs on Starsea Islets and solving their puzzles.\n" + stars
        let data: CatalogueValue
        do {
            data = try await reader.read(CatalogueValue.self, path: "datasets/upgrades", route: "upgrades",
                                         params: [], language: language, publicGuide: true)
        } catch {
            try Task.checkCancellation()
            return "The Starboat upgrade table is unavailable.\n" + table + "\n\n" + earning
        }
        let rows = data["sections"]?.array?.first(where: { $0["id"]?.string == "starboat" })?["rows"]?.array ?? []
        let steps = rows.compactMap { row -> (Int, String)? in
            guard case .integer(let step)? = row["step"],
                  let upgrade = row["upgrade"]?.localized(language), let result = row["result"]?.localized(language),
                  let cost = row["cost"]?.array, !cost.isEmpty else { return nil }
            let prices = cost.compactMap { item -> String? in
                guard case .integer(let qty)? = item["qty"], qty > 0,
                      let name = item["name"]?.localized(language) else { return nil }
                return "\(qty) × \(name)"
            }
            guard prices.count == cost.count else { return nil }
            return (step, "\(step). \(upgrade) · \(result) · " + prices.joined(separator: " + "))
        }.sorted { $0.0 < $1.0 }
        var lines = ["Starboat upgrades · Miracle Parade", table] + steps.map { $0.1 }
        if steps.isEmpty || steps.count != rows.count { lines.append("Some upgrade steps could not be read. Check the source table.") }
        lines += ["Check your current step in game. The table gives cells and charges and leaves their effects in play unspecified.", earning]
        return lines.joined(separator: "\n")
    }

    /// A choice keeps the chart verdict, the player's reasons and the packing advice together.
    public struct Choice: Sendable {
        public let destination: Destination
        public let reasons: [String]
        public let bring: String
        public let playerReasons: [String]
        public let playerBring: String
    }

    public struct Tonight: Sendable {
        public let plan: Plan
        public let choices: [Choice]
        public let warnings: [String]
        public let playerWarnings: [String]
        public let playerActions: [String]
        public let chartStops: [Destination]
    }

    /// A reason is selected once; its two renderings follow the same ranked stop.
    private struct Wording {
        let tool: String
        let player: (AdviceLanguage) -> String

        init(_ text: String) {
            tool = text
            player = { _ in text }
        }

        init(_ render: @escaping (AdviceLanguage) -> String) {
            tool = render(.tool)
            player = render
        }

        static func join(_ parts: [Wording]) -> Wording {
            Wording { copy in
                parts.map { copy.isTool ? $0.tool : $0.player(copy) }.joined(separator: " · ")
            }
        }
    }

    private struct RankedStop {
        let destination: Destination
        let details: [Wording]
        let packing: [String]
        let score: [Int]
    }

    /// Wood, sap or fibre from a tree the islet table lists.
    private struct Chopped {
        let id, name: String
        let names, trees: Set<String>
    }

    private static let otherLeads = 8

    /// Keep the materials asked for or needed and say which trees drop them.
    private func chopped(_ report: Report, needed: Set<String>, crafting: Set<String>, destinations: [Destination],
                         reader: CatalogueReader, language: String, home: HomeGalaxy) async -> (rows: [Chopped], notes: [Wording]) {
        let wanted = Set((report.want ?? []).map(Self.key))
        guard !wanted.isEmpty || !needed.isEmpty,
              let table = try? await reader.wholeTable([CatalogueValue].self, path: "forage", route: "forage-table",
                                                       language: language) else { return ([], []) }
        let listed = Set(destinations.flatMap(\.islet.specialties).map { Self.key($0.english ?? $0.title) })
        var rows: [Chopped] = []
        var notes: [Wording] = []
        for row in table.table {
            guard let id = row["id"]?.string,
                  let sources = row.facts(["Dropped when chopping"], language: "eng").first else { continue }
            let names = Set([row["name"]?.localized(language), row["name"]?.label, id].compactMap { $0 }.map(Self.key))
            let asked = !names.isDisjoint(with: wanted)
            guard asked || needed.contains(id) else { continue }
            let trees = HomeGalaxy.treeNames(sources)
            let name = row["name"]?.localized(language) ?? id
            rows.append(Chopped(id: id, name: name, names: names, trees: trees))
            guard asked || crafting.contains(id), listed.isDisjoint(with: trees) else { continue }
            let locations = HomeGalaxy.treePlaces(table.table, sources: trees)
            let places = Set(locations.values.flatMap { $0 })
            let from = row.facts(["Dropped when chopping"], language: language).first ?? sources
            if let region = home.region, places.contains(region) {
                let local = locations.keys.filter { locations[$0]?.contains(region) == true }.sorted()
                notes.append(Wording { copy in
                    copy.core("%@ · Check %@ at home before spending an anchor.", name, copy.names(local))
                })
                continue
            }
            if let other = home.other, places == [other] {
                notes.append(Wording { copy in
                    copy.core("%@ drops when you chop %@ in %@.", name, from, other.title) + " " + copy.core(HomeGalaxy.travel)
                })
                continue
            }
            let galaxy = places.count == 1 && !places.contains(.starsea) ? places.first : nil
            notes.append(Wording { copy in
                let first = galaxy.map { " " + copy.core("The catalogue places these trees in the %@ galaxy.", $0.title) } ?? ""
                return copy.core("%@ drops when you chop %@.", name, from) + first
                    + " " + copy.core("No islet here lists them, so look for one before you spend an anchor on it.")
            })
        }
        return (rows, notes)
    }

    private static let equipment: [Skill: String] = [
        .mining: "mattock", .woodcutting: "mattock", .fishing: "fishing rod",
        .bugCatching: "bug net", .beachcombing: "room for shore finds", .harvesting: "room for crops",
    ]

    /// Use the same access checks and departure budget as a named trip. Only this tool asks for a ranking.
    public func tonight(_ asked: Report, saved: PlayGoals?, reader: CatalogueReader,
                        language: String, at now: Date, home: HomeGalaxy = HomeGalaxy(), prose: AdviceLanguage = .tool, player: AdviceLanguage = .tool) async throws -> Tonight {
        func word(_ template: String, _ arguments: any CustomStringConvertible...) -> Wording {
            Wording { $0.message(template, arguments, in: .module) }
        }
        let question = await CatchGuide.Question(region: .starsea, season: asked.season, hour: asked.planetHour,
                                                 weather: asked.weather).resolvingSeason(using: reader)
        var report = asked.changing(season: question.season)
        var base = try plan(report, at: now)
        let expandedSearch = base.destinations.isEmpty && report.destination != nil
        if base.destinations.isEmpty, let resource = report.destination {
            // A resource can come from a listed tree without appearing on the map itself.
            report = report.changing(season: report.season, wanting: resource)
            base = try plan(report, at: now)
        }
        var warnings = question.seasonNotice == nil ? [] : [
            Wording { question.seasonNotice(copy: $0) ?? "" }
        ]
        let goals = saved?.goals.filter(\.isOpen) ?? []
        let wanted = saved?.wantedCreatures(matching: "") ?? []
        let donations = saved?.museumDonations.filter { $0.mark == .notDonated } ?? []
        var creatures: [CreatureGuide.Creature] = []
        var routes: CreatureGuide?
        if !wanted.isEmpty || !donations.isEmpty || report.want?.isEmpty == false || report.craft != nil
            || !goals.isEmpty || report.planetHour != nil || report.weather != nil || report.season != nil {
            if base.destinations.contains(where: { $0.islet.creatures.isEmpty && $0.islet.encounters.isEmpty }) {
                routes = try? await CreatureGuide.load(using: reader, language: language)
                if let routes, routes.isletNotice != nil {
                    warnings.append(Wording { routes.isletNotice(copy: $0) ?? "" })
                }
            }
            var directory = routes?.directory
            if directory == nil { directory = try? await CreatureGuide.loadDirectory(using: reader, language: language) }
            if let directory {
                creatures = directory.creatures
                if directory.offlineNotice != nil {
                    warnings.append(Wording { directory.notice(copy: $0) ?? "" })
                }
            } else {
                warnings.append(word("Creature windows unavailable. Check hours, season and weather in game."))
            }
        }
        var reasons: [String: [Wording]] = [:]
        for note in wanted {
            if let id = note.linkedID {
                reasons[id, default: []].append(word("wanted"))
            } else {
                let matches = creatures.filter { $0.matchesName(note.name) }
                if matches.count == 1, let match = matches.first {
                    reasons[match.id, default: []].append(word("wanted"))
                } else { warnings.append(word("Check the exact creature name for %@.", note.name)) }
            }
        }
        for mark in donations {
            reasons[mark.id, default: []].append(word("marked not donated · %@", mark.observedAt))
        }
        var preview: SavedRecipe?
        if let craft = report.craft {
            preview = try? await RecipeGuide(reader: reader).voyageRecipe(craft, language: language)
            if preview?.requirements == nil { warnings.append(word("Check the recipe for %@ in game.", craft)) }
        }
        if let saved {
            let orders = goals.filter { $0.recipe?.requirements?.isEmpty == false }.map { ($0.id, $0.batchSize) }
            if let recipe = preview, goals.contains(where: { $0.recipe?.slug == recipe.slug }) { preview = nil }
            let packing = saved.packRecipes(orders, preview: preview.map { ($0, 1) }, at: now)
            for gap in packing.gaps {
                let readings = gap.slot.choices.compactMap { item -> Wording? in
                    let markets = saved.cropBag.filter { $0.catalogueItemID == item.id }
                    guard let count = saved.count(for: item, marketID: markets.count == 1 ? markets.first?.itemID : nil),
                          count.observedAt <= now else { return nil }
                    return Wording {
                        $0.core("%@ %@ counted %@", item.name, count.quantity, $0.stamp(count.observedAt))
                    }
                }
                let check = packing.hasUncheckedOptions || readings.count != gap.slot.choices.count || !packing.recheck.isEmpty
                let detail = word(check ? "check bag for %@ for %@" : "need %@ for %@", gap.remaining, gap.goal)
                for item in gap.slot.choices {
                    reasons[item.id, default: []].append(Wording.join([detail] + readings))
                }
            }
            for goal in goals {
                for item in goal.setup?.items ?? [] {
                    guard let id = item.selectedID else { continue }
                    let name = item.selectedName ?? item.name
                    let market = saved.cropBag.filter { $0.catalogueItemID == id }
                    guard let count = saved.count(for: .init(id: id, name: name), marketID: market.count == 1 ? market.first?.itemID : nil),
                          saved.countWarning(count, ingredientID: id, ingredientName: name, at: now) == nil,
                          count.quantity < item.quantity else { continue }
                    reasons[id, default: []].append(Wording {
                        $0.core("need %@ for %@ · %@ counted %@", item.quantity - count.quantity, goal.title,
                                count.quantity, $0.stamp(count.observedAt))
                    })
                }
            }
        } else if let preview {
            for slot in preview.requirements ?? [] {
                for item in slot.choices {
                    reasons[item.id, default: []].append(word("check bag for %@", preview.title))
                }
            }
        }

        let crafting = Set((preview?.requirements ?? []).flatMap { $0.choices.map(\.id) })
        let chopping = await chopped(report, needed: Set(reasons.keys), crafting: crafting,
                                     destinations: base.destinations, reader: reader, language: language, home: home)
        warnings += chopping.notes
        let items = base.destinations.flatMap { $0.islet.creatures + $0.islet.specialties }
        var requested = Set<String>()
        for name in report.want ?? [] {
            let key = Self.key(name)
            var ids = Set(items.filter { item in
                [item.title, item.english, item.ref].compactMap { $0 }.map(Self.key).contains(key)
            }.compactMap(\.ref))
            ids.formUnion(creatures.filter { $0.id == key || $0.matchesName(name) }.map(\.id))
            ids.formUnion(chopping.rows.filter { $0.names.contains(key) }.map(\.id))
            if ids.count == 1, let id = ids.first {
                requested.insert(id)
                reasons[id, default: []].append(word("requested"))
            } else { warnings.append(word("Check the exact name or ID for %@.", name)) }
        }
        let directory = Dictionary(creatures.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let targeted = !(report.want ?? []).isEmpty || report.craft != nil
        var outside = Set<String>()
        var options: [RankedStop] = []
        for destination in base.destinations {
            guard destination.access.rawValue < Access.moreDistinctLandings.rawValue,
                  report.dockableIslets == nil || destination.access == .reportedDockable else { continue }
            let islet = destination.islet
            var seen = Set<String>()
            var details: [Wording] = []
            var others: [(limited: Bool, line: Wording)] = []
            var direct = 0, leaving = 0, strong = 0, confirmed = 0
            let extra = islet.creatures.isEmpty ? routes?.voyageCreatures(named: islet.name) ?? [] : []
            let listedItems = (islet.creatures + islet.specialties).compactMap { item in
                item.ref.map { ($0, item.title) }
            } + extra.map { ($0.id, $0.title) }
            let wood = chopping.rows.compactMap { row in
                islet.specialties.first { row.trees.contains(Self.key($0.english ?? $0.title)) }.map { (row, word("chop %@", $0.title)) }
            }
            for (row, how) in wood where seen.insert(row.id).inserted {
                if requested.contains(row.id) { direct += 1 }
                if reasons[row.id]?.contains(where: { !$0.tool.hasPrefix("check bag") }) == true { strong += 1 }
                details.append(Wording.join([Wording(row.name), how] + (reasons[row.id] ?? [])))
            }
            for (id, name) in listedItems {
                guard seen.insert(id).inserted else { continue }
                var why = reasons[id] ?? []
                let checkingWindow = directory[id] != nil && (report.planetHour != nil || report.weather != nil || report.season != nil)
                // Someone after wood or a dish does not need the rest of the catch list.
                if why.isEmpty && report.destination == nil && (!checkingWindow || targeted) { continue }
                if let creature = directory[id] {
                    let window = creature.voyageWindow(question)
                    guard let fit = window.fit else { outside.insert(name); continue }
                    if window.leaving { leaving += 1 }
                    if fit == .listed { confirmed += 1 }
                    if !window.notes.isEmpty {
                        why.append(Wording {
                            creature.voyageWindow(question, copy: $0).notes.joined(separator: " · ")
                        })
                    }
                } else if id.hasPrefix("critter.") { why.append(word("Check hours, season and weather in game")) }
                if requested.contains(id) { direct += 1 }
                if reasons[id]?.contains(where: { !$0.tool.hasPrefix("check bag") }) == true { strong += 1 }
                let line = Wording.join([Wording(name)] + why)
                if reasons[id] == nil { others.append((!why.isEmpty, line)) } else { details.append(line) }
            }
            let score = [direct, leaving, strong, confirmed, details.count + others.count]
            // A whole fishing table would bury the answer. Keep every personal lead and the rarer windows.
            details += (others.filter(\.limited) + others.filter { !$0.limited }).prefix(Self.otherLeads).map(\.line)
            if others.count > Self.otherLeads { details.append(word("%@ more listed here", others.count - Self.otherLeads)) }
            if details.isEmpty {
                let listed = (islet.specialties + islet.creatures).prefix(2).map(\.title)
                details = [listed.isEmpty ? islet.kind.map(Wording.init) ?? word("Check this encounter") : word("Listed here · %@", listed.joined(separator: ", "))]
            }
            let skill = report.skill ?? islet.kind.flatMap { Self.kindSkills[$0] }
            let tool = skill.flatMap { Self.equipment[$0] }
            let gear = Set([wood.isEmpty ? nil : "mattock", tool].compactMap { $0 }).sorted()
            let packing = gear.isEmpty ? ["room for finds"] : gear
            options.append(RankedStop(destination: destination, details: details, packing: packing, score: score))
        }
        if !outside.isEmpty { warnings.append(word("Outside the listed Starsea windows · %@", outside.sorted().joined(separator: ", "))) }
        options.sort { $1.score.lexicographicallyPrecedes($0.score) }
        if !(report.want ?? []).isEmpty && (options.first?.score.first ?? 0) == 0 {
            options = []
        } else if report.destination == nil && (report.craft != nil || !outside.isEmpty || !(report.want ?? []).isEmpty) {
            options.removeAll { $0.score.last == 0 }
        }
        let choices = options.prefix(3).map { stop in
            Choice(destination: stop.destination, reasons: stop.details.map(\.tool), bring: stop.packing.joined(separator: ", "),
                   playerReasons: stop.details.map { $0.player(player) },
                   playerBring: player.names(stop.packing.map { player.core($0) }))
        }
        if choices.isEmpty { warnings.append(word("Check the chart or change the target before spending an anchor.")) }
        let selected = try plan(report, at: now, preferred: choices.map(\.destination.id), choosing: true, prose: prose)
        // A resource search may open the whole map to find its tree. Only show its matches on the page.
        var stops = expandedSearch ? choices.map(\.destination) : selected.destinations
        if report.dockableIslets != nil { stops.removeAll { $0.access != .reportedDockable } }
        let playerActions = player.isTool ? selected.actions
            : try plan(report, at: now, preferred: choices.map(\.destination.id), choosing: true, prose: player).actions
        return Tonight(plan: selected, choices: choices, warnings: warnings.map(\.tool),
                       playerWarnings: warnings.map { $0.player(player) }, playerActions: playerActions, chartStops: stops)
    }
}


/// Check a reported departure against public islets and companion talents.
public struct VoyageGuide: Sendable {
    public static let preparation = URL(string: "https://tooltip.gg/petit-planet/guides/starsea-travel/")!
    public static let anchorGuide = URL(string: "https://miracleparade.com/guides/star-anchors")!
    private static let anchorCapacity = 10
    public static let map = URL(string: "https://miracleparade.com/starsea")!
    public static let skillsSource = URL(string: "https://api.miracleparade.com/v1/datasets/voyage-companions?langs=eng")!
    private static let snowfallZone = "season-of-snowfall-h84"
    private static let starter = "From the start"
    private static let later = "After landing on 8 different Islets"
    private static let kindSkills: [String: Skill] = [
        "Ore": .mining, "Crop": .harvesting, "Insect": .bugCatching, "Shore-Dweller": .beachcombing,
        "Freshwater Fish": .fishing, "Saltwater Fish": .fishing, "Freshwater and Saltwater Fish": .fishing,
    ]

    public enum Skill: String, CaseIterable, Decodable, Sendable {
        case mining, woodcutting, fishing, bugCatching = "bug-catching", beachcombing, harvesting
        public var label: String { rawValue.capitalized }

        public var displayTitle: String {
            switch self {
            case .mining: AdviceLanguage.player.core("Mining")
            case .woodcutting: AdviceLanguage.player.core("Woodcutting")
            case .fishing: AdviceLanguage.player.core("Fishing")
            case .bugCatching: AdviceLanguage.player.core("Bug-Catching")
            case .beachcombing: AdviceLanguage.player.core("Beachcombing")
            case .harvesting: AdviceLanguage.player.core("Harvesting")
            }
        }
    }

    public struct Report: Decodable, Sendable, Equatable {
        public let want: [String]?
        public let craft: String?
        public let season: CreatureGuide.Season?
        public let weather: CreatureGuide.Weather?
        public let planetHour: Int?
        public let voyageUnlocked: Bool?
        public let anchors, plannedLandings, distinctLandings: Int?
        public let zone, destination, observedAt: String?
        public let dockableIslets, companions: [String]?
        public let skill: Skill?

        public init(voyageUnlocked: Bool? = nil, anchors: Int? = nil, plannedLandings: Int? = nil,
                    zone: String? = nil, destination: String? = nil, dockableIslets: [String]? = nil,
                    distinctLandings: Int? = nil, companions: [String]? = nil, skill: Skill? = nil,
                    observedAt: String? = nil, want: [String]? = nil, craft: String? = nil,
                    season: CreatureGuide.Season? = nil, weather: CreatureGuide.Weather? = nil, planetHour: Int? = nil) {
            self.want = want
            self.craft = craft
            self.season = season
            self.weather = weather
            self.planetHour = planetHour
            self.voyageUnlocked = voyageUnlocked
            self.anchors = anchors
            self.plannedLandings = plannedLandings
            self.zone = zone
            self.destination = destination
            self.dockableIslets = dockableIslets
            self.distinctLandings = distinctLandings
            self.companions = companions
            self.skill = skill
            self.observedAt = observedAt
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case voyageUnlocked = "voyage_unlocked", anchors, plannedLandings = "planned_landings"
            case zone, destination, dockableIslets = "dockable_islets", distinctLandings = "distinct_landings"
            case companions, skill, observedAt = "observed_at"
            case want, craft, season, weather, planetHour = "planet_hour"
        }

        /// Set the season. A resource named as the destination becomes something to look for on each islet.
        func changing(season: CreatureGuide.Season?, wanting resource: String? = nil) -> Self {
            .init(voyageUnlocked: voyageUnlocked, anchors: anchors, plannedLandings: plannedLandings, zone: zone,
                  destination: resource == nil ? destination : nil, dockableIslets: dockableIslets,
                  distinctLandings: distinctLandings, companions: companions, skill: skill, observedAt: observedAt,
                  want: resource.map { (want ?? []) + [$0] } ?? want, craft: craft, season: season, weather: weather,
                  planetHour: planetHour)
        }

        public static var fields: Set<String> { Set(CodingKeys.allCases.map(\.rawValue)) }
    }

    public struct Zone: Identifiable, Hashable, Sendable {
        public let id, title: String
        var translated: String? = nil

        public func displayTitle(gameLanguage: GameLanguage) -> String {
            if let translated { return translated }
            return gameLanguage == .eng ? title : AdviceLanguage.player.core("%@ (game name unconfirmed)", title)
        }
    }

    public struct Islet: Identifiable, Sendable {
        public let id, name: String
        let translated: String?
        public var displayName: String { translated ?? name }
        public let zone: Zone
        public let kind, unlock, tiers: String?
        public let specialties, creatures, encounters: [ReferenceTable.ItemReference]
        var isSnowfallZone: Bool { zone.id == VoyageGuide.snowfallZone }
        var isSnowfallEncounter: Bool { isSnowfallZone && !encounters.isEmpty }
    }

    public enum Access: Int, Sendable {
        case reportedDockable, checkChart, checkEncounter, moreDistinctLandings, seasonUpcoming, seasonEnded

        public var label: String { title(language: .tool) }

        public func title(language: AdviceLanguage) -> String {
            switch self {
            case .reportedDockable: language.core("Reported dockable")
            case .checkChart: language.core("Check the current chart")
            case .checkEncounter: language.core("Check for this encounter")
            case .moreDistinctLandings: language.core("More first-time landings needed")
            case .seasonUpcoming: language.core("Season has not opened")
            case .seasonEnded: language.core("Season has ended")
            }
        }
    }

    public struct Destination: Identifiable, Sendable {
        public let islet: Islet
        public let access: Access
        public var id: String { islet.id }
        public var seasonEnd: Date? { islet.isSnowfallEncounter ? Snowfall.end : nil }
    }

    public struct Companion: Identifiable, Sendable {
        public let id, name: String
        public let rating: String?
        public var canHelp: Bool { rating == "Expert" || rating == "Enthusiast" }

        public var displayRating: String? {
            rating(copy: .player)
        }

        public func rating(copy: AdviceLanguage) -> String? {
            switch rating {
            case "Expert": copy.core("Expert")
            case "Enthusiast": copy.core("Enthusiast")
            case "Weak": copy.core("Weak")
            default: rating
            }
        }
    }

    public struct Plan: Sendable {
        public let checkedAt: Date
        public let observedAt: String?
        public let anchors, shortage, remaining: Int?
        public let needed: Int
        public let actions: [String]
        public let destinations: [Destination]
        public let skill: Skill?
        public let crewFor: String?
        public let crewIsReported: Bool
        public let companions: [Companion]
        public let unmatchedCompanions: [String]
        public var crew: [Companion] { Array(companions.filter(\.canHelp).prefix(2)) }

        public var anchorSummary: String { anchorSummary(language: .tool) }

        public func anchorSummary(language: AdviceLanguage) -> String {
            let cost = language.coreCount("%1$lld Star Anchors for %1$lld dockings", needed, one: "One Star Anchor for one docking")
            guard let anchors else { return language.core("%@ · Your count is unknown.", cost) }
            if let shortage, shortage > 0 {
                return language.core("%@ · %@ reported · %@ more needed.", cost, anchors, shortage)
            }
            guard let remaining else { return language.core("%@ · %@ reported · Check this count.", cost, anchors) }
            return language.core("%@ · %@ reported · %@ left if you make every landing.", cost, anchors, remaining)
        }
    }

    private struct CrewMember: Sendable {
        let id, name: String
        let english: String?
        let ratings: [Skill: String]
    }

    public let zones: [Zone]
    public let islets: [Islet]
    public let isletsAvailable, skillsAvailable: Bool
    public let notices: [String]
    private let people: [CrewMember]

    /// Fetch fixed public tables independently so a missing reference leaves other advice usable.
    public static func load(using reader: CatalogueReader = .shared, language: String = "eng") async throws -> Self {
        async let routes = try? reader.referenceTable("islets", language: language)
        async let companions = try? reader.referenceTable("voyage-companions", language: language)
        let guide = await Self(islets: routes, skills: companions)
        try Task.checkCancellation()
        return guide
    }

    public init(islets: ReferenceTable?, skills: ReferenceTable?) {
        notices = [CatalogueReader.savedNotice("Islets", dates: [islets?.savedAt], check: "Check your chart."),
                   CatalogueReader.savedNotice("Companions", dates: [skills?.savedAt], check: "Check the crew picker.")]
            .compactMap { $0 }
        isletsAvailable = islets != nil
        skillsAvailable = skills != nil
        let rows = islets?.matches() ?? []
        let zoneNames = rows.filter { $0.section != "encounters" }.map {
            Zone(id: $0.section, title: $0.sectionTitle, translated: $0.translatedSection)
        }
        var seen = Set<String>()
        let zones = zoneNames.filter { seen.insert($0.id).inserted }
        self.zones = zones
        self.islets = rows.compactMap { row -> Islet? in
            guard let name = Self.text("islet", in: row) else { return nil }
            let listedZone = Self.text("zone", in: row)
            let zone = zones.first { $0.id == row.section || $0.title == listedZone }
                ?? Zone(id: listedZone ?? row.section, title: listedZone ?? row.sectionTitle)
            return Islet(id: row.id, name: name, translated: row.fields.first { $0.id == "islet" }?.translated,
                         zone: zone, kind: Self.text("kind", in: row),
                         unlock: Self.text("unlock", in: row), tiers: Self.text("tiers", in: row),
                         specialties: Self.items("specialties", in: row), creatures: Self.items("creatures", in: row),
                         encounters: Self.items("neighbor", in: row))
        }
        people = (skills?.matches(section: "skills") ?? []).compactMap { row in
            let neighbors = Self.items("neighbor", in: row)
            guard neighbors.count == 1, let entry = neighbors.first, let id = entry.ref else { return nil }
            let ratings = Skill.allCases.compactMap { skill in Self.text(skill.rawValue, in: row).map { (skill, $0) } }
            return CrewMember(id: id, name: entry.title, english: entry.english, ratings: Dictionary(uniqueKeysWithValues: ratings))
        }
    }

    /// The plan is conditional on the supplied chart and counts and does not change player data.
    public func plan(_ report: Report, at now: Date = .now) throws -> Plan {
        try plan(report, at: now, preferred: [], choosing: false)
    }

    private func plan(_ report: Report, at now: Date, preferred: [String], choosing: Bool,
                      prose: AdviceLanguage = .tool) throws -> Plan {
        let needed = report.plannedLandings ?? 1
        let names = [report.zone, report.destination, report.craft].compactMap { $0 }
            + (report.dockableIslets ?? []) + (report.companions ?? []) + (report.want ?? [])
        if let hour = report.planetHour, !(0...23).contains(hour) { throw InvalidReport.inputs }
        guard needed > 0, (report.anchors ?? 0) >= 0, (report.distinctLandings ?? 0) >= 0,
              names.allSatisfy({ (1...120).contains(Self.key($0).count) }) else { throw InvalidReport.inputs }
        if let observed = report.observedAt {
            guard let date = PlanetReading.instant(observed), date <= now else { throw InvalidReport.time }
        }
        let zone = report.zone.map(Self.key)
        let query = report.destination.map(Self.key)
        let dockable = Set((report.dockableIslets ?? []).map(Self.key))
        let options = islets.compactMap { islet -> Destination? in
            if let zone, zone != Self.key(islet.zone.id), zone != Self.key(islet.zone.title),
               zone != islet.zone.translated.map(Self.key) { return nil }
            let beforeOpen = islet.isSnowfallZone && now < Snowfall.start
            let encounterEnded = islet.isSnowfallEncounter && now >= Snowfall.end
            if beforeOpen || encounterEnded, zone == nil, query == nil { return nil }
            let access: Access
            if beforeOpen { access = .seasonUpcoming }
            else if encounterEnded { access = .seasonEnded }
            else if dockable.contains(Self.key(islet.name)) || dockable.contains(Self.key(islet.displayName)) { access = .reportedDockable }
            else if !islet.encounters.isEmpty { access = .checkEncounter }
            else if let seen = report.distinctLandings, zone != nil, islet.unlock == Self.later, seen < 8 {
                access = .moreDistinctLandings
            } else { access = .checkChart }
            return Destination(islet: islet, access: access)
        }
        let filtered: [Destination]
        if let query {
            let exact = options.filter { Self.key($0.islet.name) == query || Self.key($0.islet.displayName) == query }
            filtered = exact.isEmpty ? options.filter { Self.matches($0.islet, query: query) } : exact
        } else { filtered = options }
        let destinations = filtered.sorted {
            let a = preferred.firstIndex(of: $0.id) ?? preferred.count
            let b = preferred.firstIndex(of: $1.id) ?? preferred.count
            if a != b { return a < b }
            return sortKey($0, skill: report.skill) < sortKey($1, skill: report.skill)
        }
        let top = destinations.first
        let canChoose = choosing ? !preferred.isEmpty : top?.access == .reportedDockable
        let target = canChoose || (query != nil && top?.access != .reportedDockable) ? top : nil
        let skill = report.skill ?? target?.islet.kind.flatMap { Self.kindSkills[$0] }
        let (crew, unmatched) = crew(for: skill, reported: report.companions)
        let validCount = report.anchors.flatMap { $0 <= Self.anchorCapacity ? $0 : nil }
        let shortage = validCount.map { max(0, needed - $0) }
        let remaining = validCount.flatMap { $0 >= needed ? $0 - needed : nil }
        return Plan(checkedAt: now, observedAt: report.observedAt, anchors: report.anchors, shortage: shortage,
                    remaining: remaining, needed: needed, actions: actions(report, shortage: shortage, target: target, prose: prose),
                    destinations: destinations, skill: skill, crewFor: report.skill == nil ? target?.islet.displayName : nil,
                    crewIsReported: report.companions != nil, companions: crew, unmatchedCompanions: unmatched)
    }

    public enum InvalidReport: LocalizedError {
        case inputs, time

        public var errorDescription: String? {
            switch self {
            case .inputs: "Enter whole anchor and landing counts and named chart or crew entries."
            case .time: "Use a past voyage observation time with a UTC offset or leave it unknown."
            }
        }
    }

    private func actions(_ report: Report, shortage: Int?, target: Destination?, prose: AdviceLanguage) -> [String] {
        var lines: [String] = []
        if report.voyageUnlocked == false {
            lines.append(prose.core("Follow Travel Preparations with Elsasani and check the Starboat at the Planet Station. Check for the two free introductory anchors before buying any."))
        } else if report.voyageUnlocked == nil {
            lines.append(prose.core("Open the Starboat with Elsasani and check whether you can depart."))
        }
        if let anchors = report.anchors, anchors > Self.anchorCapacity {
            lines.append(prose.core("Recount your Star Anchors. The guide lists a bag limit of ten."))
        } else if (report.plannedLandings ?? 1) > Self.anchorCapacity {
            lines.append(prose.core("A bag holds ten Star Anchors. Plan another departure for the remaining landings and check the shop before sailing again."))
        } else if let shortage, shortage > 0 {
            let action: String
            if shortage <= 3 {
                action = prose.coreCount("Find %1$lld more Star Anchors or plan fewer landings. Check today’s remaining stock at Loomix Mart. The shop sells up to three per day at 300 Footprints each.", shortage, one: "Find %1$lld more Star Anchor or plan fewer landings. Check today’s remaining stock at Loomix Mart. The shop sells up to three per day at 300 Footprints each.")
            } else {
                action = prose.coreCount("Find %1$lld more Star Anchors or plan fewer landings. Check today’s remaining stock at Loomix Mart. If you’ve claimed the introductory anchors, this takes more than one day of purchases. The shop sells up to three per day at 300 Footprints each.",
                    shortage)
            }
            lines.append(action)
        } else if shortage == nil {
            lines.append(prose.core("Count your Star Anchors before setting out."))
        }
        if let target {
            let name = target.islet.displayName
            switch target.access {
            case .seasonEnded: lines.append(prose.core("This Snowfall Neighbor encounter has ended. Ordinary Hexia H84 voyages remain possible."))
            case .seasonUpcoming: lines.append(prose.core("Wait for the published Snowfall window or choose another zone."))
            case .moreDistinctLandings:
                lines.append(prose.core("Land on eight different islets for the published unlock, then recheck the chart."))
            case .checkEncounter:
                lines.append(prose.core("Look for %@ on this voyage’s chart. Encounters can change between trips.", name))
            case .checkChart:
                lines.append(prose.core("Check whether you can dock at %@ on the current voyage chart.", name))
            case .reportedDockable:
                if lines.isEmpty { lines.append(prose.core("Prepare to dock at %@. Recheck the chart before spending an anchor.", name)) }
            }
            if target.islet.isSnowfallZone, target.access != .seasonUpcoming {
                lines.append(prose.core("The Snow-Defying Explorer title requires all 48 Snowfall creatures before %@. Ordinary Hexia H84 voyages can continue after Snowfall.", prose.stamp(Snowfall.end)))
            }
        } else {
            lines.append(prose.core("Choose an islet from the current chart or enter a destination or resource to find in the catalogue."))
        }
        if (report.plannedLandings ?? 1) > 1 {
            lines.append(prose.core("Check the remaining stops on the chart before spending their anchors."))
        }
        return lines
    }

    private func crew(for skill: Skill?, reported: [String]?) -> ([Companion], [String]) {
        guard let skill, skillsAvailable else { return ([], []) }
        var confirmed = Set<String>()
        var unmatched: [String] = []
        for name in reported ?? [] {
            let key = Self.key(name)
            let matches = people.filter { Self.key($0.name) == key || $0.id == key || $0.english.map(Self.key) == key }
            if matches.count == 1, let match = matches.first { confirmed.insert(match.id) }
            else { unmatched.append(name) }
        }
        let rank = ["Expert": 0, "Enthusiast": 1, "Weak": 3]
        let matches = people.map { Companion(id: $0.id, name: $0.name, rating: $0.ratings[skill]) }
            .filter { confirmed.contains($0.id) || reported == nil && $0.canHelp }
            .sorted { (rank[$0.rating ?? ""] ?? 2, $0.name) < (rank[$1.rating ?? ""] ?? 2, $1.name) }
        return (matches, unmatched)
    }

    private func sortKey(_ target: Destination, skill: Skill?) -> (Int, Int, Int, String, String) {
        let mismatch = skill.map { $0 != Self.kindSkills[target.islet.kind ?? ""] } ?? false
        let order = min(target.access.rawValue, Access.seasonUpcoming.rawValue)
        return (order, mismatch ? 1 : 0, target.islet.unlock == Self.starter ? 0 : 1,
                target.islet.zone.title, target.islet.name)
    }

    private static func key(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "’", with: "'")
    }

    private static func matches(_ islet: Islet, query: String) -> Bool {
        let items = islet.specialties + islet.creatures + islet.encounters
        let own = [islet.displayName] + items.map(\.title)
        let other: [String?] = [islet.name, islet.kind] + items.flatMap { [$0.english, $0.ref] }
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { GameNames.finds(String($0), in: own, aliases: other) }
    }

    private static func text(_ key: String, in row: ReferenceTable.Match) -> String? {
        row.fields.first { $0.id == key }?.value
    }

    private static func items(_ key: String, in row: ReferenceTable.Match) -> [ReferenceTable.ItemReference] {
        row.fields.first { $0.id == key }?.items ?? []
    }
}
