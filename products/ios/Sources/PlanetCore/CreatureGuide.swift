import Foundation

/// Compare the player's own names with two public tables without sending any journal text.
public struct CreatureGuide: Decodable, Sendable {
    private struct Reference: Decodable, Sendable { let id: String }
    private struct Unlock: Decodable, Sendable { let game, value: [String: String]? }
    private struct Islet: Decodable, Sendable {
        let id: String
        let name: [String: String]
        let unlock: Unlock?
        let creatures: [Reference]
    }
    private struct Field: Sendable { let label, value: [String: String] }

    public enum Season: String, Codable, Sendable, CaseIterable { case spring, summer, autumn, winter }
    public enum Weather: String, Codable, Sendable, CaseIterable { case rain, snow, dry }
    public enum Biome: String, Codable, Sendable, CaseIterable {
        case starsea = "planetoid.starsea"
        case hexia = "planetoid.hexia"
        case tafa = "planetoid.tafa"

        public var title: String {
            switch self {
            case .starsea: "Starsea islets"
            case .hexia: "Hexia"
            case .tafa: "Taffeh"
            }
        }

        public func title(copy: AdviceLanguage) -> String { copy.core(title) }
    }
    public enum Fit: String, Sendable { case possible = "Check here", unknown = "Check conditions", outside = "Outside your conditions" }

    public struct Conditions: Codable, Hashable, Sendable {
        public var season: Season?
        public var weather: Weather?
        public var hour: Int?
        public var biome: Biome?
        public var includesIslets: Bool { biome == nil || biome == .starsea }
        public var hasWindowFilters: Bool { season != nil || weather != nil || hour != nil }
        public var labels: [String] {
            [biome?.title, season?.rawValue.capitalized, weather?.rawValue.capitalized,
             hour.map { "\($0):00" }].compactMap { $0 }
        }

        public func labels(copy: AdviceLanguage) -> [String] {
            [biome?.title(copy: copy), season.map { copy.core($0.rawValue.capitalized) },
             weather.map { copy.core($0.rawValue.capitalized) }, hour.map { "\($0):00" }].compactMap { $0 }
        }
        public init(season: Season? = nil, weather: Weather? = nil, hour: Int? = nil, biome: Biome? = nil) {
            self.season = season
            self.weather = weather
            self.hour = hour
            self.biome = biome
        }
    }

    private struct Window: Sendable {
        let biomes, seasons, weather: [String]?
        let hours: [[Int]]?
        let raw: CatalogueValue

        init(_ raw: CatalogueValue) {
            self.raw = raw
            biomes = CatchGuide.biomeIDs(raw["biomes"])
            seasons = CatchGuide.seasonNames(raw["seasons"])
            weather = raw["weather"]?.array?.compactMap(\.string)
            hours = raw["hours"]?.array?.compactMap { range in
                guard let pair = range.array, pair.count == 2, case .integer(let start) = pair[0],
                      case .integer(let end) = pair[1] else { return nil }
                return [start, end]
            }
        }

        /// A season, hour or weather the window leaves out has no limit. One it lists but we can't read stays uncertain.
        func fit(_ conditions: Conditions) -> Fit {
            guard raw.object != nil, conditions.hasWindowFilters || conditions.biome != nil else { return .unknown }
            var checks: [Bool?] = []
            if let location = conditions.biome { checks.append(biomes?.contains(location.rawValue)) }
            if let season = conditions.season, raw["seasons"] != nil { checks.append(seasons?.contains(season.rawValue)) }
            if let sky = conditions.weather, let listed = raw["weather"] { checks.append(CatchGuide.weatherMatches(listed, weather: sky)) }
            if let hour = conditions.hour, let listed = raw["hours"] { checks.append(CatchGuide.hourMatches(listed, hour: hour)) }
            if checks.contains(false) { return .outside }
            return checks.contains(nil) ? .unknown : .possible
        }

        /// A plain region says nothing about when to go.
        var isLimited: Bool { hours?.isEmpty == false || seasons?.isEmpty == false || weather?.isEmpty == false }

        var label: String {
            var parts = (biomes ?? []).map { Biome(rawValue: $0)?.title ?? $0 }
            parts += (seasons ?? []).map { $0.capitalized }
            parts += (weather ?? []).map { $0.capitalized }
            for range in hours ?? [] where range.count == 2 { parts.append("\(range[0]):00–\(range[1]):00") }
            return parts.joined(separator: " · ")
        }
    }

    public struct Creature: Decodable, Identifiable, Sendable {
        public let id: String
        private let name: [String: String]
        public let habitat: String?
        private let category: String?
        private let spawn: [Window]?
        private let extra: [Field]?
        fileprivate var language = "eng"
        public var title: String { name.gameName(language) ?? id }
        public var english: String { name["eng"] ?? id }
        public func containsName(_ query: String) -> Bool {
            GameNames.finds(query, in: [title], aliases: [english])
        }

        public func matchesName(_ query: String) -> Bool {
            [title, english].map(RecipeGuide.catalogueNameKey).contains(RecipeGuide.catalogueNameKey(query))
        }

        public init(from decoder: Decoder) throws {
            let row = try CatalogueValue(from: decoder)
            guard let creature = Creature(row) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Missing creature ID"))
            }
            self = creature
        }

        fileprivate init?(_ row: CatalogueValue) {
            guard let id = row["id"]?.string, !id.isEmpty else { return nil }
            self.id = id
            name = row["name"]?.object?.compactMapValues(\.string) ?? [:]
            habitat = row["habitat"]?.string
            category = row["category"]?.string
            spawn = row["spawn"]?.array?.map(Window.init)
            extra = row["extra"]?.array?.compactMap { field in
                guard let label = field["label"]?.object, let value = field["value"]?.object else { return nil }
                return Field(label: label.compactMapValues(\.string), value: value.compactMapValues(\.string))
            }
        }

        func galleryName(_ language: String) -> String { name.gameName(language) ?? title }
        func exhibit(_ language: String) -> String? {
            guard let field = extra?.first(where: { $0.label["eng"] == "Exhibit" }) else { return nil }
            return field.value[language] ?? field.value["eng"]
        }

        /// Only what swims shows a shadow.
        fileprivate var castsShadow: Bool { category != "bug" }

        fileprivate func trait(_ label: String) -> String? {
            extra?.first { $0.label["eng"] == label }?.value["eng"]
        }

        public var clues: String {
            var parts: [String] = []
            if let habitat { parts.append(CreatureGuide.habitatTitle(habitat)) }
            parts += (spawn ?? []).map(\.label).filter { !$0.isEmpty }
            for field in extra ?? [] {
                if let label = field.label["eng"], ["Distribution", "Shadow size", "Catch difficulty"].contains(label),
                   let text = field.value["eng"] { parts.append(label + " · " + text) }
            }
            return parts.joined(separator: "\n")
        }

        public func clues(copy: AdviceLanguage) -> String {
            guard copy.usesLocalizedProse else { return clues }
            var parts = habitat.map { [CreatureGuide.habitatTitle($0, copy: copy)] } ?? []
            parts += CatchGuide.listedWindows((spawn ?? []).map(\.raw), localized: true)
            for field in extra ?? [] {
                guard let label = field.label["eng"], ["Habitat", "Distribution", "Shadow size", "Catch difficulty"].contains(label),
                      let value = field.value.gameName(language) else { continue }
                parts.append("\(copy.core(label)) · \(value)")
            }
            return parts.joined(separator: "\n")
        }

        public func fit(_ conditions: Conditions) -> Fit {
            let results = (spawn ?? []).map { $0.fit(conditions) }
            if results.contains(.possible) { return .possible }
            if results.isEmpty || results.contains(.unknown) { return .unknown }
            return .outside
        }

        public func onlyIn(_ region: CatchGuide.Region) -> Bool {
            guard let spawn, !spawn.isEmpty else { return false }
            return spawn.allSatisfy { $0.biomes == ["planetoid." + region.rawValue] }
        }

        /// Explain what could change a Starsea decision, ignoring mainland-only windows.
        func voyageWindow(_ question: CatchGuide.Question, copy: AdviceLanguage = .tool) -> (fit: CatchGuide.Fit?, notes: [String], leaving: Bool) {
            let rules = (spawn ?? []).filter { $0.biomes?.contains(Biome.starsea.rawValue) != false }
            let fit = CatchGuide.creatureFit((spawn ?? []).map(\.raw), question)?.fit
            let leaving = CatchGuide.onlyIn(question.season, rules: rules.map(\.raw))
            var notes: [String] = []
            if question.hour == nil && rules.contains(where: { $0.hours?.isEmpty == false }) { notes.append(copy.core("in-game hour")) }
            if question.season == nil && rules.contains(where: { $0.seasons?.isEmpty == false }) { notes.append(copy.core("season")) }
            if question.weather == nil && rules.contains(where: { $0.weather?.isEmpty == false }) { notes.append(copy.core("weather")) }
            if !notes.isEmpty { notes = [copy.core("Check %@", copy.names(notes))] }
            if fit == .unconfirmed { notes.append(copy.core("Window uncertain")) }
            if leaving, let season = question.season {
                notes.append(copy.core("Leaving after %@", copy.isTool ? season.rawValue : copy.core(season.rawValue.capitalized)))
            }
            let limited = rules.filter(\.isLimited)
            notes += copy.usesLocalizedProse ? CatchGuide.listedWindows(limited.map(\.raw), localized: true) : limited.map(\.label)
            return (fit, notes, leaving)
        }
    }

    /// Places a player can report before the first directory download.
    public static let knownHabitats = ["InlandRiver", "Sea", "IntertidalZone", "Highlake", "Lowlake", "Falldown",
                                       "Air", "Trees", "Meadow", "Flowers", "Bushland", "Ore", "Crop", "Cliff"]

    public static func habitatTitle(_ value: String) -> String {
        switch value {
        case "InlandRiver": "Inland river"
        case "IntertidalZone": "Intertidal zone"
        case "Highlake": "Highland lake"
        case "Lowlake": "Lowland lake"
        case "Falldown": "Waterfall"
        default: value
        }
    }

    public static func habitatTitle(_ value: String, copy: AdviceLanguage) -> String {
        copy.core(habitatTitle(value))
    }

    /// Where a creature lives in the game's own words. A guessed translation can send a player to the wrong water.
    static func habitatTitle(of creature: CatalogueValue, language: String) -> String? {
        let field = creature["extra"]?.array?.first { $0["label"]?.english == "Habitat" }
        if language != "eng", let named = field?["value"]?.localized(language) { return named }
        return creature["habitat"]?.string.map(habitatTitle)
    }

    public enum Shadow: String, Codable, CaseIterable, Sendable {
        case small = "Small", medium = "Medium", large = "Large"

        public func title(copy: AdviceLanguage) -> String { copy.core(rawValue) }
    }

    /// What a player noticed. Neither a name nor a saved collection entry is required.
    public struct Sighting: Codable, Hashable, Sendable {
        public var habitat: String
        public var shadow: Shadow?
        public var conditions: Conditions

        public init(habitat: String, shadow: Shadow? = nil, conditions: Conditions = .init()) {
            self.habitat = habitat
            self.shadow = shadow
            self.conditions = conditions
        }

        var valid: Bool {
            !habitat.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                conditions.hour.map { (0...23).contains($0) } != false
        }

        public var clues: String {
            var parts = [CreatureGuide.habitatTitle(habitat)]
            if let shadow { parts.append(shadow.rawValue + " shadow") }
            return (parts + conditions.labels).joined(separator: " · ")
        }

        public var linkTitle: String { "Check clues · " + clues }

        public func clues(copy: AdviceLanguage) -> String {
            guard copy.usesLocalizedProse else { return clues }
            var parts = [CreatureGuide.habitatTitle(habitat, copy: copy)]
            if let shadow { parts.append(copy.core("%@ shadow", copy.core(shadow.rawValue))) }
            return (parts + conditions.labels(copy: copy)).joined(separator: " · ")
        }

        public func linkTitle(copy: AdviceLanguage) -> String { copy.core("Check clues · %@", clues(copy: copy)) }

        /// Preserve only the player's observations, even after revealing catalogue names.
        public func goal() -> PlayGoal {
            var draft = PlayGoal(title: "Revisit a sighting · " + CreatureGuide.habitatTitle(habitat))
            draft.sighting = self
            draft.setBookmark(clues)
            return draft
        }

        public struct Lead: Identifiable, Sendable {
            public let creature: Creature
            fileprivate enum Missing: String, Sendable { case conditions, shadow = "shadow size" }
            fileprivate let uncertain: [Missing]
            public var id: String { creature.id }
            public var confidence: String {
                uncertain.isEmpty ? "Fits your clues" : "Unconfirmed · " + uncertain.map(\.rawValue).joined(separator: ", ")
            }

            public func confidence(copy: AdviceLanguage) -> String {
                guard copy.usesLocalizedProse else { return confidence }
                return uncertain.isEmpty ? copy.core("Fits your clues")
                    : copy.core("Unconfirmed · %@", copy.names(uncertain.map { copy.core($0.rawValue) }))
            }
        }

        public func candidates(in creatures: [Creature]) -> [Lead] {
            var leads: [Lead] = []
            for creature in creatures where creature.habitat == habitat && (shadow == nil || creature.castsShadow) {
                var uncertain: [Lead.Missing] = []
                if conditions.hasWindowFilters || conditions.biome != nil {
                    switch creature.fit(conditions) {
                    case .outside: continue
                    case .unknown: uncertain.append(.conditions)
                    case .possible: break
                    }
                }
                if let shadow {
                    if let size = creature.trait("Shadow size").flatMap(Shadow.init(rawValue:)) {
                        if size != shadow { continue }
                    } else { uncertain.append(.shadow) }
                }
                leads.append(Lead(creature: creature, uncertain: uncertain))
            }
            return leads.sorted { left, right in
                if left.uncertain.count != right.uncertain.count { return left.uncertain.count < right.uncertain.count }
                // Prefer a matching visible shadow over a missing size when a window is uncertain.
                if left.uncertain != right.uncertain { return left.uncertain.first == .conditions }
                return left.id < right.id
            }
        }

        /// Aggregate only the reported traits. Descriptions and even slugs can give away a name.
        public func hint(for leads: [Lead], copy: AdviceLanguage = .tool) -> String {
            guard !leads.isEmpty else { return copy.core("No listed possibilities. Check the habitat or clear a filter.") }
            let matching = leads.filter { $0.uncertain.isEmpty }.count
            var lines = [copy.core("Fits your clues · %@ · Unconfirmed · %@", matching, leads.count - matching)]
            for trait in [Lead.Missing.conditions, .shadow] {
                let count = leads.filter { $0.uncertain.contains(trait) }.count
                if count > 0 { lines.append(copy.core("Unconfirmed %@ · %@", copy.core(trait.rawValue), count)) }
            }
            for (field, options) in [("Shadow size", Shadow.allCases.map(\.rawValue)),
                                     ("Catch difficulty", ["Easy", "Normal", "Hard"])] {
                let values = leads.compactMap { $0.creature.trait(field) }
                let counts = options.compactMap { option -> String? in
                    let count = values.filter { $0 == option }.count
                    return count > 0 ? "\(copy.core(option)) \(count)" : nil
                }
                if !counts.isEmpty { lines.append(copy.core(field) + " · " + copy.names(counts)) }
            }
            if conditions.biome == nil {
                let regions = Biome.allCases.compactMap { biome -> String? in
                    let count = leads.filter { $0.creature.fit(.init(biome: biome)) == .possible }.count
                    return count > 0 ? "\(biome.title(copy: copy)) \(count)" : nil
                }
                if !regions.isEmpty { lines.append(copy.core("Listed locations · %@", copy.names(regions))) }
            }
            return lines.joined(separator: "\n")
        }
    }

    public struct Stop: Identifiable, Sendable {
        public let id, title: String
        public let unlock: String?
        public let matching, uncertain: [String]
        public var names: [String] { matching + uncertain }

        public func title(copy: AdviceLanguage) -> String {
            Biome(rawValue: id)?.title(copy: copy) ?? title
        }

        /// A location alone says where a creature is listed, not when it appears.
        public func summary(for conditions: Conditions, copy: AdviceLanguage = .tool) -> String {
            var lines: [String] = []
            if !matching.isEmpty {
                lines.append(conditions.hasWindowFilters ? copy.core("Fits your report · %@", copy.names(matching))
                    : copy.core("Listed here · %@", copy.names(matching)))
            }
            if !uncertain.isEmpty {
                lines.append(copy.core("Check conditions · %@", copy.names(uncertain)))
            }
            return lines.joined(separator: "\n")
        }
    }

    /// A time to check on the planet clock, assuming the other reported conditions still hold.
    public struct LaterStop: Sendable {
        public let hour: Int
        public let nextDay: Bool
        public let stop: Stop

        public var suggestion: String {
            let day = nextDay ? "tomorrow" : "today"
            return "Try \(stop.title) at \(hour):00 \(day) in game for " + stop.names.joined(separator: ", ") + "."
        }

        public func suggestion(copy: AdviceLanguage) -> String {
            guard copy.usesLocalizedProse else { return suggestion }
            return nextDay
                ? copy.core("Try %@ at %@:00 tomorrow in game for %@.", stop.title(copy: copy), hour, copy.names(stop.names))
                : copy.core("Try %@ at %@:00 today in game for %@.", stop.title(copy: copy), hour, copy.names(stop.names))
        }
    }

    public struct Outing: Sendable {
        public let targets: [Creature]
        public let unmatched: [String]
        public let stops: [Stop]
        public let later: LaterStop?
    }

    /// A sighting needs the creature directory alone. Islet routes have a separate source and date.
    public struct Directory: Sendable {
        public let creatures: [Creature]
        public let offlineNotice: String?
        fileprivate let savedAt: Date?

        public func notice(copy: AdviceLanguage) -> String? {
            guard !copy.isTool, let savedAt else { return offlineNotice }
            return copy.core("Creatures · Saved reference from %@. Check sightings in game.", copy.stamp(savedAt))
        }
    }

    public static let creatureSource = URL(string: "https://api.miracleparade.com/v1/critter?langs=eng")!
    public static let isletSource = URL(string: "https://api.miracleparade.com/v1/islet?langs=eng")!
    public let creatures: [Creature]
    private let islets: [Islet]
    private var creatureNotice: String?
    private var creatureSavedAt: Date?
    private var isletSavedAt: Date?
    public private(set) var isletNotice: String?
    public private(set) var missingIslets = false
    private enum CodingKeys: CodingKey { case creatures, islets }

    public var directory: Directory { Directory(creatures: creatures, offlineNotice: creatureNotice, savedAt: creatureSavedAt) }

    public func isletNotice(copy: AdviceLanguage) -> String? {
        guard !copy.isTool else { return isletNotice }
        if missingIslets { return copy.core("Islet routes unavailable. Check access in game.") }
        return isletSavedAt.map { copy.core("Islets · Saved reference from %@. Check access in game.", copy.stamp($0)) }
    }

    /// Only join a map row to the separate directory when its place name is unique.
    func voyageCreatures(named name: String) -> [Creature] {
        let matches = islets.filter { $0.name.values.contains { RecipeGuide.catalogueNameKey($0) == RecipeGuide.catalogueNameKey(name) } }
        guard matches.count == 1, let place = matches.first else { return [] }
        let ids = Set(place.creatures.map(\.id))
        return creatures.filter { ids.contains($0.id) }
    }

    private init(directory: Directory, islets: [Islet]) {
        self.creatures = directory.creatures
        self.creatureNotice = directory.offlineNotice
        self.creatureSavedAt = directory.savedAt
        self.islets = islets
    }

    public static func loadDirectory(using reader: CatalogueReader = .shared, language: String = "eng",
                                     copy: AdviceLanguage = .tool) async throws -> Directory {
        let (rows, date) = try await creatureRows(using: reader, language: language)
        let creatures = rows.compactMap { row -> Creature? in
            var creature = Creature(row)
            creature?.language = language
            return creature
        }
        return Directory(creatures: creatures, offlineNotice: date.map {
            copy.core("Creatures · Saved reference from %@. Check sightings in game.", copy.stamp($0))
        }, savedAt: date)
    }

    static func creatureRows(using reader: CatalogueReader, language: String) async throws -> ([CatalogueValue], Date?) {
        guard CatalogueReader.languageCodes.contains(language) else { throw CatalogueReader.Failure.invalidQuery }
        var address = URLComponents(url: creatureSource, resolvingAgainstBaseURL: false)!
        if language != "eng" { address.queryItems = [.init(name: "langs", value: language + ",eng")] }
        guard let url = address.url else { throw CatalogueReader.Failure.invalidQuery }
        return try await reader.guide([CatalogueValue].self, from: url, route: "critter")
    }

    public static func sample() throws -> Self {
        guard let file = Bundle.main.url(forResource: "sample-outing", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
    }

    public static func load(using reader: CatalogueReader = .shared, language: String = "eng",
                            copy: AdviceLanguage = .tool) async throws -> Self {
        let directory = try await loadDirectory(using: reader, language: language, copy: copy)
        do {
            let (islets, date) = try await reader.guide([Islet].self, from: isletSource, route: "islet")
            var guide = Self(directory: directory, islets: islets)
            guide.isletSavedAt = date
            guide.isletNotice = date.map { copy.core("Islets · Saved reference from %@. Check access in game.", copy.stamp($0)) }
            return guide
        } catch {
            try Task.checkCancellation()
            var guide = Self(directory: directory, islets: [])
            guide.missingIslets = true
            guide.isletNotice = copy.usesLocalizedProse ? copy.core("Islet routes unavailable. Check access in game.")
                : "Islet routes unavailable. " + error.localizedDescription
            return guide
        }
    }

    /// A legacy note can be matched only when its spelling singles out this creature.
    public func entry(for creature: Creature, in plan: PlayGoals) -> CollectionNote? {
        let notes = plan.collectionNotes.filter { $0.category == .creatures }
        if let linked = notes.first(where: { $0.catalogueID == creature.id }) { return linked }
        let legacy = notes.filter { $0.linkedID == nil && creature.matchesName($0.name) }
        guard legacy.count == 1, let note = legacy.first,
              creatures.filter({ $0.matchesName(note.name) }).count == 1 else { return nil }
        return note
    }

    /// Only unique catalogue matches can join a route. Keep uncertain windows and unmatched names visible.
    public func outing(for notes: [CollectionNote], conditions: Conditions) -> Outing {
        var matched: [Creature] = []
        var unmatched: [String] = []
        for note in notes where note.category == .creatures && note.state == .wanted {
            if let id = note.catalogueID, id.hasPrefix("critter.") {
                let found = creatures.filter { $0.id == id }
                if found.count == 1 { matched.append(found[0]) } else { unmatched.append(note.name) }
            } else {
                let found = creatures.filter { $0.matchesName(note.name) }
                if found.count == 1 { matched.append(found[0]) } else { unmatched.append(note.name) }
            }
        }
        return outing(targets: matched, conditions: conditions, unmatched: unmatched)
    }

    /// Plan only from resolved targets. A temporary mark need not have an observation time.
    public func outing(targets matched: [Creature], conditions: Conditions, unmatched: [String] = []) -> Outing {
        // With no location selected, the route still ranks islets. Each target's own clues cover all locations.
        var route = conditions
        let location = conditions.biome ?? .starsea
        route.biome = location
        let groups = Dictionary(grouping: matched) { $0.fit(route) }
        let ranked = stops(for: groups[.possible] ?? [], uncertain: groups[.unknown] ?? [], in: location)
        return Outing(targets: matched, unmatched: unmatched, stops: ranked,
                      later: laterStop(for: matched, conditions: route, in: location))
    }

    private func stops(for matching: [Creature], uncertain: [Creature] = [], in location: Biome) -> [Stop] {
        guard !matching.isEmpty || !uncertain.isEmpty else { return [] }
        if location != .starsea {
            return [Stop(id: location.rawValue, title: location.title, unlock: nil,
                         matching: matching.map(\.title), uncertain: uncertain.map(\.title))]
        }
        return islets.compactMap { place -> Stop? in
            let links = Set(place.creatures.map(\.id))
            let fits = matching.filter { links.contains($0.id) }.map(\.title)
            let possible = uncertain.filter { links.contains($0.id) }.map(\.title)
            guard !fits.isEmpty || !possible.isEmpty else { return nil }
            return Stop(id: place.id, title: place.name["eng"] ?? place.id,
                        unlock: place.unlock?.game?["eng"] ?? place.unlock?.value?["eng"],
                        matching: fits, uncertain: possible)
        }.sorted { a, b in
            if a.matching.count != b.matching.count { return a.matching.count > b.matching.count }
            if a.uncertain.count != b.uncertain.count { return a.uncertain.count > b.uncertain.count }
            return a.title < b.title
        }
    }

    private func laterStop(for targets: [Creature], conditions: Conditions, in location: Biome) -> LaterStop? {
        guard let hour = conditions.hour, (0..<24).contains(hour) else { return nil }
        let waiting = targets.filter { $0.fit(conditions) != .possible }
        guard !waiting.isEmpty else { return nil }
        var later = conditions
        for time in (hour + 1)..<(hour + 24) {
            later.hour = time % 24
            let matching = waiting.filter { $0.fit(later) == .possible }
            if let stop = stops(for: matching, in: location).first {
                return LaterStop(hour: time % 24, nextDay: time >= 24, stop: stop)
            }
        }
        return nil
    }
}
