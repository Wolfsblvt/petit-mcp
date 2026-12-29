import Foundation

/// Answer “what can I catch?” from the whole public creature table. The planet's own marks join on this device.
///
/// This mirrors `find_what_to_catch` on the servers. Catalogue descriptions and trivia can give away a sighting
/// mystery, so only the catch notes are kept, and the question takes no description of what the player saw.
public enum CatchGuide {
    public enum Kind: String, CaseIterable, Sendable {
        case fish, bug, shore

        /// The plural a heading or a choice uses.
        func label(copy: AdviceLanguage) -> String {
            switch self {
            case .fish: copy.core("Fish")
            case .bug: copy.core("Bugs")
            case .shore: copy.core("Shore creatures")
            }
        }

        public var title: String {
            switch self {
            case .fish: return "Fish"
            case .bug: return "Bugs"
            case .shore: return "Shore creatures"
            }
        }
    }
    public enum Region: String, CaseIterable, Sendable {
        case hexia, tafa, starsea

        /// The galaxy as the game writes it.
        public var title: String { self == .tafa ? "Taffeh" : rawValue.capitalized }
        public func title(copy: AdviceLanguage) -> String { self == .starsea ? copy.core("Starsea") : title }
    }
    /// Evidence strength of a creature's best listed window, best first.
    public enum Fit: String, Sendable {
        case listed, open, unconfirmed

        func label(copy: AdviceLanguage) -> String {
            switch self {
            case .listed: copy.core("listed")
            case .open: copy.core("open")
            case .unconfirmed: copy.core("unconfirmed")
            }
        }
    }
    public enum Status: String, CaseIterable, Sendable {
        case newToYou = "new to you", unknown, discovered, donated

        func label(copy: AdviceLanguage) -> String {
            switch self {
            case .newToYou: copy.core("new to you")
            case .unknown: copy.core("unknown")
            case .discovered: copy.core("discovered")
            case .donated: copy.core("donated")
            }
        }
    }

    static let categoryKind: [String: Kind] = ["fish": .fish, "bug": .bug, "critter": .shore]

    /// The usual words for the three kinds, such as insects for bugs.
    public static let kindWords: [String: Kind] = [
        "fish": .fish, "fishes": .fish, "fishing": .fish, "bug": .bug, "bugs": .bug, "insect": .bug, "insects": .bug,
        "shore": .shore, "shoreline": .shore, "shore-dweller": .shore, "shore-dwellers": .shore, "shore dweller": .shore,
        "shore dwellers": .shore, "crab": .shore, "crabs": .shore, "shellfish": .shore, "seafood": .shore, "intertidal": .shore
    ]

    /// River, ocean or high lake as well as the catalogue's own habitat names.
    public static let habitatWords: [String: String] = {
        var words = Dictionary(uniqueKeysWithValues: CreatureGuide.knownHabitats.map { ($0.lowercased(), $0) })
        let aliases = ["river": "InlandRiver", "rivers": "InlandRiver", "inland river": "InlandRiver", "ocean": "Sea",
                       "sea": "Sea", "intertidal": "IntertidalZone", "shore": "IntertidalZone", "high lake": "Highlake",
                       "low lake": "Lowlake", "highland lake": "Highlake",
                       "mountain lake": "Highlake", "lowland lake": "Lowlake", "waterfall": "Falldown"]
        words.merge(aliases) { _, alias in alias }
        return words
    }()

    public static let pageSize = 20
    static let catchFields = ["Distribution", "Islets", "Shadow size", "Catch difficulty", "Exhibit"]
    private static let fitOrder: [Fit: Int] = [.listed: 0, .open: 1, .unconfirmed: 2]
    private static let statusOrder: [Status: Int] = [.newToYou: 0, .unknown: 1, .discovered: 2, .donated: 3]

    /// What the player asked. Leave out what they did not say.
    public struct Question: Sendable, Equatable {
        public var kind: Kind?
        public var habitat: String?
        public var region: Region?
        public var season: CreatureGuide.Season?
        public var hour: Int?
        /// The game clock behind “now”. Without an asked hour it marks what isn't out and leaves the list whole.
        public var clock: BeforeResetGuide.Clock?
        public var asksForNow: Bool { clock != nil && hour != nil }
        public var weather: CreatureGuide.Weather?
        public var language = "eng"
        public var bestPaidFirst = false
        public var sameSpot = false
        public var wholeYear = false
        /// Keep only what no part of the next season lists. It needs a season to compare with.
        public var goneNextSeason = false
        var seasonNotice: String?
        var home = HomeGalaxy()

        /// An explicit region, including a trip to an islet, wins over the home preference.
        public mutating func useHome(_ preference: HomeGalaxy) {
            if let region {
                home = HomeGalaxy(asked: region.title)
            } else {
                home = preference
                region = preference.region
            }
        }

        /// Use the same published day for catch lists and earnings. Future rotations cannot fill a calendar gap.
        public func resolvingSeason(using reader: CatalogueReader, sample: Bool = false) async -> Question {
            guard !asksForNow else { return self }
            var resolved = self
            if wholeYear {
                resolved.seasonNotice = "Whole year"
            } else if season == nil {
                // Match the server's UTC clock assumption against the published game wall times.
                let now = Date.now
                let today = ReminderOccasion.dayText(now, timeZone: .gmt)
                if !sample, let calendar = try? await reader.gameCalendar(starting: today, windows: 8),
                   let window = calendar.seasonWindow(at: now),
                   let label = window.season?.lowercased(),
                   let current = CreatureGuide.Season(rawValue: label == "fall" ? "autumn" : label) {
                    resolved.season = current
                    resolved.seasonNotice = "Assumed \(current.rawValue) from Miracle Parade’s current calendar (UTC)."
                } else {
                    resolved.seasonNotice = "Current season unavailable. Check it in game, then choose it."
                }
            }
            return resolved
        }

        public init(kind: Kind? = nil, habitat: String? = nil, region: Region? = nil,
                    season: CreatureGuide.Season? = nil, hour: Int? = nil, weather: CreatureGuide.Weather? = nil) {
            self.kind = kind
            self.habitat = habitat
            self.region = region
            if let region { home = HomeGalaxy(asked: region.title) }
            self.season = season
            self.hour = hour
            self.weather = weather
        }

        var onlyLeaving: Bool { goneNextSeason && season != nil }
        var hasConditions: Bool { region != nil || season != nil || hour != nil || weather != nil }

        var labels: [String] {
            [kind.map(\.title),
             habitat.map(CreatureGuide.habitatTitle), region.map(\.title),
             season.map { $0.rawValue.capitalized }, onlyLeaving ? "Gone after this season" : nil,
             hour.map { "\($0):00 in game" }, weather.map { $0.rawValue.capitalized }]
                .compactMap { $0 }
        }

        func labels(copy: AdviceLanguage) -> [String] {
            guard copy.usesLocalizedProse else { return labels }
            return [kind?.label(copy: copy), habitat.map { CreatureGuide.habitatTitle($0, copy: copy) }, region?.title(copy: copy), season?.cardLabel,
                    onlyLeaving ? copy.core("Gone after this season") : nil,
                    hour.map { copy.core("%@:00 in game", $0) }, weather?.cardLabel].compactMap { $0 }
        }

        public func seasonNotice(copy: AdviceLanguage) -> String? {
            guard copy.usesLocalizedProse, seasonNotice != nil else { return seasonNotice }
            if wholeYear { return copy.core("Whole year") }
            if season != nil { return copy.core("Season inferred from the published calendar. Check it in game.") }
            return copy.core("Current season unavailable. Check it in game.")
        }
    }

    /// One saved mark joined to a creature: a collection note's state or a gallery mark.
    public struct Mark: Sendable, Equatable {
        public let kind: String
        public let observedAt: String

        func line(copy: AdviceLanguage) -> String {
            guard copy.usesLocalizedProse else { return "\(kind.replacingOccurrences(of: "_", with: " ")) \(observedAt)" }
            let label: String = switch kind {
            case "wanted": copy.core("Wanted")
            case "discovered": copy.core("Discovered")
            case "donated": copy.core("Donated")
            case "not_donated": copy.core("Not donated")
            default: copy.core("Unknown mark")
            }
            return copy.core("%@ on %@", label, PlanetReading.instant(observedAt).map(copy.stamp) ?? observedAt)
        }
    }

    public struct Row: Sendable, Identifiable {
        public let id: String
        public let name: String
        public let kind: Kind?
        public let habitat: String?
        /// The habitat in the player's game language.
        public let place: String?
        public let sellPrice: Double?
        public let sellPriceByStars: String?
        public let windows: [String]
        let spawnRules: [CatalogueValue]
        public let clues: [(label: String, value: String)]
        public let fit: Fit?
        public let unconfirmed: [String]
        public let onlyInAskedSeason: Bool
        public let onlyAtAskedTime: Bool
        public let onlyInAskedWeather: Bool
        /// The creature's own tier. The stars on one catch show its size instead.
        public let rarity: String?

        /// Weather is a player's rarest chance, then the hour.
        var fleeting: Int {
            func every(_ limit: String) -> Bool { !spawnRules.isEmpty && spawnRules.allSatisfy { $0[limit]?.array?.isEmpty == false } }
            return (every("weather") ? 2 : 0) + (every("hours") ? 1 : 0)
        }

        var specialCount: Int {
            [onlyInAskedSeason, onlyAtAskedTime, onlyInAskedWeather].filter { $0 }.count
        }
        public let status: Status?
        public let marks: [Mark]
        var displayClues: [(label: String, value: String)] = []
        var outNow = true

        public func clues(copy: AdviceLanguage) -> [(label: String, value: String)] {
            copy.usesLocalizedProse ? displayClues : clues
        }

        public func windows(copy: AdviceLanguage) -> [String] {
            copy.usesLocalizedProse ? CatchGuide.listedWindows(spawnRules, localized: true) : windows
        }

        func line(currency: String, copy: AdviceLanguage, names: GameNames?) -> String {
            var head = [names?.playerName(id, fallback: name) ?? name]
            if let kind { head.append(copy.usesLocalizedProse ? kind.label(copy: copy) : (kind == .shore ? "shore creature" : kind.rawValue)) }
            if let place { head.append(place) }
            if let rarity { head.append(rarity) }
            if let fit { head.append(unconfirmed.isEmpty ? fit.label(copy: copy) : copy.core("unconfirmed (%@)", copy.names(unconfirmed))) }
            if onlyInAskedSeason { head.append(copy.core("only in the asked season")) }
            if onlyAtAskedTime { head.append(copy.core("only at the asked time")) }
            if onlyInAskedWeather { head.append(copy.core("only in the asked weather")) }
            if !outNow { head.append(copy.core("not out right now")) }
            if let status { head.append(copy.core("you: %@", status.label(copy: copy))) }
            var lines = [head.joined(separator: " · ")]
            // The list by stars starts with the one-star price.
            if let sellPriceByStars { lines.append(copy.core("Sell price by stars · %@", sellPriceByStars)) }
            else if let sellPrice { lines.append(copy.core("Sells for · %@ %@ at one star", sellPrice.formatted(), currency)) }
            lines += windows(copy: copy).map { copy.core("Listed window · %@", $0) }
            let notes = clues(copy: copy)
            if !notes.isEmpty { lines.append(notes.map { "\($0.label) · \($0.value)" }.joined(separator: " · ")) }
            if !marks.isEmpty {
                lines.append(copy.core("Saved marks · %@", copy.names(marks.map { $0.line(copy: copy) })))
            }
            return lines.joined(separator: "\n")
        }
    }

    public struct Answer: Sendable {
        public let question: Question
        public let rows: [Row]
        public let matching: Int
        public let byKind: [Kind: Int]
        public let byFit: [Fit: Int]
        public let onlyInAskedSeason: Int?
        public let onlyAtAskedTime: Int?
        public let onlyInAskedWeather: Int?
        public let youHave: [Status: Int]?
        public let unmatchedNotes: Int
        public let shownWithoutOnesYouHave: Int?
        public let skipNeedsPlanet: Bool
        public let nextOffset: Int?
        public let notice: String?
        var savedReference: Date? = nil
        let spotReport: String?
        var displaySpotReport: String? = nil
        let elsewhere: [String]
        var displayElsewhere: [String] = []

        public func notice(copy: AdviceLanguage) -> String? {
            guard copy.usesLocalizedProse else { return notice }
            return savedReference.map {
                copy.core("Creatures · Saved reference from %@. Check catches in game.", copy.stamp($0))
            } ?? notice.map { copy.core($0) }
        }

        public var text: String { text(copy: .tool) }

        public func text(copy: AdviceLanguage, names: GameNames? = nil) -> String {
            let basis = question.region == .starsea ? [] : [question.home.note(copy: copy)]
            let otherPlaces = copy.usesLocalizedProse ? displayElsewhere : elsewhere
            if let spotReport {
                let report = copy.usesLocalizedProse ? displaySpotReport ?? spotReport : spotReport
                return (basis + [report] + otherPlaces).joined(separator: "\n")
            }
            let labels = question.labels(copy: copy)
            var lines = [copy.core("What can I catch · %@", labels.isEmpty ? copy.core("Any creature") : labels.joined(separator: " · "))]
            lines += basis + otherPlaces
            if let seasonNotice = question.seasonNotice(copy: copy) { lines.append(seasonNotice) }
            lines += currentConditionNotes(copy: copy)
            var counts = [copy.core("Matching %@", matching)]
            counts += Kind.allCases.compactMap { kind in byKind[kind].map { "\(copy.usesLocalizedProse ? kind.label(copy: copy) : kind.rawValue) \($0)" } }
            counts += [Fit.listed, .open, .unconfirmed].compactMap { fit in byFit[fit].map { "\(fit.label(copy: copy)) \($0)" } }
            if question.bestPaidFirst {
                lines.append(copy.core("Highest listed one-star prices first. Unconfirmed windows follow. ") + copy.core(RecipeGuide.normalPriceCaveat))
            }
            if let onlyInAskedSeason { counts.append(copy.core("only in the asked season %@", onlyInAskedSeason)) }
            if let onlyAtAskedTime { counts.append(copy.core("only at the asked time %@", onlyAtAskedTime)) }
            if let onlyInAskedWeather { counts.append(copy.core("only in the asked weather %@", onlyInAskedWeather)) }
            lines.append(counts.joined(separator: " · "))
            if let youHave {
                lines.append(copy.core("On this planet · %@", Status.allCases.compactMap { status in
                    youHave[status].map { "\(status.label(copy: copy)) \($0)" }
                }.joined(separator: " · ")))
            }
            if unmatchedNotes > 0 { lines.append(copy.core("Creature notes the catalogue cannot name · %@", unmatchedNotes)) }
            if let shownWithoutOnesYouHave {
                lines.append(copy.core("Hidden what you already discovered or donated · %@ left", shownWithoutOnesYouHave))
            }
            if skipNeedsPlanet { lines.append(copy.core("Open a planet to hide what the player already has. Nothing was hidden.")) }
            if rows.isEmpty { lines.append(copy.core("Nothing listed matches. Clear a condition to see more.")) }
            let currency = GameMoney.name("Dough", language: question.language)
            lines += rows.map { $0.line(currency: currency, copy: copy, names: names) }
            if let nextOffset { lines.append(copy.core("Next offset · %@", nextOffset)) }
            lines.append(copy.usesLocalizedProse
                ? (youHave != nil
                    ? copy.core("Collection marks come from this planet’s journal. An unmarked creature has unknown status. Omnidex totals cannot identify it.")
                    : copy.core("Without an open planet, your collection status is unknown."))
                : Self.coverage(withMarks: youHave != nil))
            if let notice {
                if copy.usesLocalizedProse, let savedReference {
                    lines.append(copy.core("Creatures · Saved reference from %@. Check catches in game.", copy.stamp(savedReference)))
                } else {
                    lines.append(copy.core(notice))
                }
            }
            lines.append("Miracle Parade · " + CreatureGuide.creatureSource.absoluteString)
            return lines.joined(separator: "\n")
        }

        func currentConditionNotes(copy: AdviceLanguage) -> [String] {
            guard question.asksForNow else { return [] }
            return [
                question.season == nil ? copy.core("Your season is unknown.") : nil,
                question.weather == nil ? copy.core("Your weather is unknown.") : nil
            ].compactMap { $0 }
        }

        static func coverage(withMarks: Bool) -> String {
            "Public catalogue listings of where and when each creature can appear. 'listed' means a listed window includes "
                + "what you asked, 'open' means the catalogue lists no limit on it, 'unconfirmed' means the listing could not be "
                + "compared. A condition a window does not mention has no listed limit. Changeover hours stay unconfirmed. "
                + "Confirm local conditions and access in game. "
                + (withMarks ? "Marks come from this planet's saved collection notes and gallery marks; a creature without a mark "
                    + "is unknown, and Omnidex totals cannot identify one. "
                    : "Without a planet nothing is known about what the player already has. ")
                + "This answers what can be caught. To name one from its looks use identify_what_i_found. "
                + "For a hint before any names use narrow_creature_sighting."
        }
    }

    /// Count named discoveries by exact catalogue ID. These are lower bounds, never a complete Omnidex reading.
    public static func namedCounts(in plan: PlayGoals, using reader: CatalogueReader, sample: Bool = false) async throws -> [String] {
        try await namedCountLines(in: plan, using: reader, sample: sample)(.tool)
    }

    public static func namedCountLines(in plan: PlayGoals, using reader: CatalogueReader, sample: Bool)
        async throws -> @Sendable (AdviceLanguage) -> [String] {
        let ids = Set(plan.collectionNotes.compactMap { note in
            note.category == .creatures && note.state == .discovered ? note.catalogueID : nil
        })
        guard !ids.isEmpty else { return { _ in [] } }
        let rows = sample ? try sampleTable() : try await loadTable(using: reader).rows
        var groups: [String: Set<String>] = [:]
        for row in rows {
            guard let id = row["id"]?.string, ids.contains(id),
                  let kind = row["category"]?.string.flatMap({ categoryKind[$0] }) else { continue }
            let track = switch kind {
            case .fish: "Fish"
            case .bug: "Insects"
            case .shore: "Shore-dwellers"
            }
            groups[track, default: []].insert(id)
        }
        return { [groups] copy in
            groups.keys.sorted().map {
                copy.coreCount("%2$@ · %1$lld named discoveries",
                    groups[$0]?.count ?? 0, copy.isTool ? $0 : CollectionVisit.playerCategory($0, copy: copy))
            }
        }
    }

    /// Read the whole public creature table. Nothing from the question or the journal is sent with it.
    static func loadTable(using reader: CatalogueReader, language: String = "eng") async throws
        -> (rows: [CatalogueValue], notice: String?, date: Date?) {
        let (rows, date) = try await CreatureGuide.creatureRows(using: reader, language: language)
        return (rows, date.map { "Creatures · Saved reference from \($0.ISO8601Format()). Check catches in game." }, date)
    }

    /// Whether every readable window names its seasons, this one among them and never the next.
    /// A window that names no season is open all year. One that cannot be read never counts as leaving.
    static func goneAfter(_ season: CreatureGuide.Season, rules: [CatalogueValue]) -> Bool {
        let order = CreatureGuide.Season.allCases
        guard !rules.isEmpty, let place = order.firstIndex(of: season) else { return false }
        let listed = rules.compactMap { seasonNames($0["seasons"]) }
        let seasons = Set(listed.joined())
        return listed.count == rules.count && seasons.contains(season.rawValue)
            && !seasons.contains(order[(place + 1) % order.count].rawValue)
    }

    /// Creatures listed in this season and in no window of the next one, by kind.
    static func leaving(after season: CreatureGuide.Season, rows: [CatalogueValue], names displayNames: GameNames? = nil,
                        language: GameLanguage = .eng) -> [Kind: [String]] {
        var names: [Kind: [String]] = [:]
        for row in rows {
            guard goneAfter(season, rules: row["spawn"]?.array ?? []), let kind = row["category"]?.string.flatMap({ categoryKind[$0] }),
                  let name = row["name"]?["eng"]?.string else { continue }
            let label = displayNames?.playerName(row["id"]?.string, fallback: name)
                ?? row["name"]?[language.rawValue]?.string ?? name
            names[kind, default: []].append(label)
        }
        return names.mapValues { $0.sorted() }
    }

    /// One line for the season calendar. An unreadable table stays unknown.
    public static func leavingReport(after season: String, using reader: CatalogueReader,
                                     copy: AdviceLanguage = .tool, names displayNames: GameNames? = nil) async throws -> [String] {
        let word = season.lowercased() == "fall" ? "autumn" : season.lowercased()
        guard let season = CreatureGuide.Season(rawValue: word) else { return [] }
        do {
            let table = try await loadTable(using: reader)
            if copy.usesLocalizedProse {
                let gameNames: GameNames
                if let displayNames { gameNames = displayNames }
                else { gameNames = await reader.displayNames() }
                let names = leaving(after: season, rows: table.rows, names: gameNames)
                guard !names.isEmpty else { return [copy.core("No listed creatures leave at the end of this season.")] }
                let count = names.values.reduce(0) { $0 + $1.count }
                let headline = copy.coreCount("%1$lld listed creatures leave at the end of this season.", count, one: "One listed creature leaves at the end of this season.")
                let groups = Kind.allCases.compactMap { kind in names[kind].map { "\(kind.label(copy: copy)) · \(copy.names($0))" } }
                let source = table.date.map { copy.core("Creatures · Saved reference from %@. Check catches in game.", copy.stamp($0)) }
                return [headline] + groups + [source].compactMap { $0 }
            }
            let names = leaving(after: season, rows: table.rows)
            guard !names.isEmpty else { return ["No listed creature leaves when \(word) ends."] }
            let count = names.values.reduce(0) { $0 + $1.count }
            let lines = Kind.allCases.compactMap { kind in names[kind].map { "\(kind.rawValue.capitalized) · " + $0.joined(separator: ", ") } }
            let headline = copy.coreCount("%1$lld creatures leave when %2$@ ends", count, word,
                                          one: "%1$lld creature leaves when %2$@ ends")
            return [headline] + lines + [table.notice].compactMap { $0 }
        } catch {
            try Task.checkCancellation()
            if copy.usesLocalizedProse { return [copy.core("Couldn’t read the creature table. Which creatures leave after this season is unknown.")] }
            return ["The creature table could not be read, so which creatures leave after \(word) is unknown."]
        }
    }

    /// The practice planet's fictional creatures, from the same bundled file as the sample outing.
    ///
    /// The bundled rows name no kind. They are all creatures, so they are marked as such here.
    /// Without this the practice planet's list stayed empty.
    static func sampleTable() throws -> [CatalogueValue] {
        struct Sample: Decodable { let creatures: [CatalogueValue] }
        guard let file = Bundle.main.url(forResource: "sample-outing", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try JSONDecoder().decode(Sample.self, from: Data(contentsOf: file)).creatures.map(asCreature)
    }

    static func asCreature(_ row: CatalogueValue) -> CatalogueValue {
        guard case .fields(var fields) = row, fields["kind"] == nil else { return row }
        fields["kind"] = .text("critter")
        return .fields(fields)
    }

    public static func answer(_ question: Question, using reader: CatalogueReader, sample: Bool = false,
                              plan: PlayGoals? = nil, skipOnesIHave: Bool = false,
                              limit: Int = pageSize, offset: Int = 0, displayNames: GameNames? = nil) async throws -> Answer {
        if sample {
            return answer(question, table: try sampleTable(), plan: plan, skipOnesIHave: skipOnesIHave,
                          limit: limit, offset: offset, notice: "Sample creatures", displayNames: displayNames)
        }
        let table = try await loadTable(using: reader, language: question.language)
        var result = answer(question, table: table.rows, plan: plan, skipOnesIHave: skipOnesIHave,
                            limit: limit, offset: offset, notice: table.notice, displayNames: displayNames, savedAt: table.date)
        result.savedReference = table.date
        return result
    }

    /// A short answer can use exactly the same fit and ranking with a dated local reference.
    public static func savedAnswer(_ question: Question, plan: PlayGoals, limit: Int) async throws
        -> (answer: Answer, referenceDate: Date?) {
        let reader = CatalogueReader.saved
        let resolved = await question.resolvingSeason(using: reader)
        let (rows, date): ([CatalogueValue], Date?)
        do {
            (rows, date) = try await CreatureGuide.creatureRows(using: reader, language: resolved.language)
        } catch {
            try Task.checkCancellation()
            guard resolved.language != "eng" else { throw error }
            (rows, date) = try await CreatureGuide.creatureRows(using: reader, language: "eng")
        }
        return (answer(resolved, table: rows, plan: plan, skipOnesIHave: false,
                       limit: limit, offset: 0, notice: nil), date)
    }

    static func answer(_ question: Question, table: [CatalogueValue], plan: PlayGoals?, skipOnesIHave: Bool,
                       limit: Int, offset: Int, notice: String?, displayNames: GameNames? = nil, savedAt: Date? = nil) -> Answer {
        let creatures = table.filter { row in
            row["kind"]?.string == "critter" &&
                row["id"]?.string.map { $0.range(of: #"^critter\.[0-9]{1,20}\z"#, options: .regularExpression) != nil } == true
        }
        let joined = plan.map { marks(for: creatures, plan: $0, language: question.language) }
        var found: [Row] = []
        var candidates: [CatalogueValue] = []
        var away: [String] = []
        var islets = 0
        let present = question.hour == nil ? question.clock.map { clock in
            var present = question
            present.hour = clock.hour
            return present
        } : nil
        for creature in creatures {
            let kind = creature["category"]?.string.flatMap { categoryKind[$0] }
            if let asked = question.kind, kind != asked { continue }
            if let asked = question.habitat, creature["habitat"]?.string != asked { continue }
            let rules = creature["spawn"]?.array ?? []
            if question.onlyLeaving, let season = question.season, !goneAfter(season, rules: rules) { continue }
            let fit = question.hasConditions ? creatureFit(rules, question) : nil
            let id = creature["id"]?.string ?? ""
            let evidence = joined?.evidence[id] ?? []
            if question.hasConditions && fit == nil {
                if let other = question.home.other,
                   !(skipOnesIHave && [.discovered, .donated].contains(status(evidence))),
                   !question.sameSpot || needsCatch(evidence) || status(evidence) == .unknown {
                    let biomes = rules.compactMap { biomeIDs($0["biomes"]) }
                    let places = Set(biomes.flatMap { $0 })
                    if biomes.count == rules.count && places == ["planetoid." + other.rawValue] {
                        var visit = question
                        visit.region = other
                        if creatureFit(rules, visit) != nil { away.append(creature["name"]?.localized(question.language) ?? id) }
                    } else if biomes.count == rules.count && places == ["planetoid.starsea"] {
                        var visit = question
                        visit.region = .starsea
                        if creatureFit(rules, visit) != nil { islets += 1 }
                    }
                }
                continue
            }
            if question.sameSpot {
                if needsCatch(evidence) || status(evidence) == .unknown { candidates.append(creature) }
                continue
            }
            let price = creature["sellPrice"]?.listedPrice
            let stars = creature["extra"]?.array?.first { $0["label"]?.english == "Sell price by stars" }?["value"]?.english
            found.append(Row(id: id, name: creature["name"]?.localized(question.language) ?? id, kind: kind, habitat: creature["habitat"]?.string,
                             place: CreatureGuide.habitatTitle(of: creature, language: question.language), sellPrice: price, sellPriceByStars: price == nil ? nil : stars,
                             windows: listedWindows(rules), spawnRules: rules, clues: clues(creature),
                             fit: fit?.fit, unconfirmed: fit?.unclear ?? [],
                             onlyInAskedSeason: onlyIn(question.season, rules: rules),
                             onlyAtAskedTime: question.hour.map { hour in
                                 !rules.isEmpty && rules.allSatisfy { rule in
                                     onlyTime(rule, hour: hour)
                                 }
                             } ?? false,
                             onlyInAskedWeather: question.weather.map { weather in
                                 !rules.isEmpty && rules.allSatisfy { rule in
                                     onlyWeather(rule, weather: weather)
                                 }
                             } ?? false,
                             rarity: rarity(of: creature), status: joined.map { _ in status(evidence) }, marks: evidence,
                             displayClues: clues(creature, language: question.language, copy: .player),
                             outNow: present.map { creatureFit(rules, $0) != nil } ?? true))
        }
        let byKind = Dictionary(grouping: found.compactMap(\.kind), by: { $0 }).mapValues(\.count)
        let byFit = question.hasConditions ? Dictionary(grouping: found.compactMap(\.fit), by: { $0 }).mapValues(\.count) : [:]
        let onlyCount = question.season != nil ? found.filter(\.onlyInAskedSeason).count : nil
        let timeCount = question.hour != nil ? found.filter(\.onlyAtAskedTime).count : nil
        let weatherCount = question.weather != nil ? found.filter(\.onlyInAskedWeather).count : nil
        let youHave = joined != nil ? Dictionary(grouping: found.compactMap(\.status), by: { $0 }).mapValues(\.count) : nil
        let matching = found.count
        var shownWithout: Int?
        if joined != nil && skipOnesIHave {
            found = found.filter { $0.status != .discovered && $0.status != .donated }
            shownWithout = found.count
        }
        found.sort { left, right in
            if question.bestPaidFirst {
                if (left.fit == .unconfirmed) != (right.fit == .unconfirmed) { return left.fit != .unconfirmed }
                if left.sellPrice != right.sellPrice { return (left.sellPrice ?? -1) > (right.sellPrice ?? -1) }
            }
            let leaving = question.onlyLeaving
            let a = (left.fit.flatMap { fitOrder[$0] } ?? 0, left.status.flatMap { statusOrder[$0] } ?? 0,
                     leaving ? -left.fleeting : 0, -left.specialCount)
            let b = (right.fit.flatMap { fitOrder[$0] } ?? 0, right.status.flatMap { statusOrder[$0] } ?? 0,
                     leaving ? -right.fleeting : 0, -right.specialCount)
            return a != b ? a < b : (left.name, left.id) < (right.name, right.id)
        }
        let page = Array(found.dropFirst(offset).prefix(limit))
        let end = offset + page.count
        var elsewhere = [question.home.elsewhere(away)].compactMap { $0 }
        if islets > 0 { elsewhere.append("\(islets) only on Starsea islets. Use plan_starsea_voyage to choose one.") }
        let player = AdviceLanguage.player
        var displayElsewhere = [question.home.elsewhere(away, copy: player)].compactMap { $0 }
        if islets > 0 { displayElsewhere.append(player.core("%@ only on Starsea islets. Use plan_starsea_voyage to choose one.", islets)) }
        let displayNotice = savedAt.map {
            player.core("Creatures · Saved reference from %@. Check catches in game.", player.stamp($0))
        } ?? notice.map { player.core($0) }
        return Answer(question: question, rows: page, matching: matching, byKind: byKind, byFit: byFit,
                      onlyInAskedSeason: onlyCount, onlyAtAskedTime: timeCount, onlyInAskedWeather: weatherCount,
                      youHave: youHave, unmatchedNotes: joined?.unmatched ?? 0,
                      shownWithoutOnesYouHave: shownWithout, skipNeedsPlanet: skipOnesIHave && joined == nil,
                      nextOffset: end < found.count ? end : nil, notice: notice,
                      spotReport: question.sameSpot ? sharedSpots(candidates, question: question, marks: joined?.evidence ?? [:],
                                                                  limit: limit, offset: offset, notice: notice) : nil,
                      displaySpotReport: question.sameSpot && displayNames != nil
                        ? sharedSpots(candidates, question: question, marks: joined?.evidence ?? [:], limit: limit,
                                      offset: offset, notice: displayNotice, copy: .player, displayNames: displayNames) : nil,
                      elsewhere: elsewhere, displayElsewhere: displayElsewhere)
    }

    // MARK: One place and time

    private struct Place: Hashable {
        let habitat: String
        let region: Region
        let season: CreatureGuide.Season
    }

    private typealias Hours = [Int: Set<String>]

    private struct Stop: Hashable {
        let habitat: String
        let season: CreatureGuide.Season
        /// Nil when everything counted here appears in any weather.
        let weather: CreatureGuide.Weather?
        let start: Int
        let length: Int
        let ids: Set<String>

        var hours: [Int] { (0..<length).map { (start + $0) % 24 } }
    }

    /// Expand each rule separately, so two rules never combine. The catalogue leaves out a condition it does not
    /// limit. One that is listed but cannot be read gives no place.
    private static func places(_ creature: CatalogueValue, question: Question)
        -> [(place: Place, weather: CreatureGuide.Weather?, hours: [Int])] {
        guard let habitat = creature["habitat"]?.string, CreatureGuide.knownHabitats.contains(habitat) else { return [] }
        var found: [(place: Place, weather: CreatureGuide.Weather?, hours: [Int])] = []
        for rule in (creature["spawn"]?.array ?? []).compactMap(\.object) {
            let biomes = rule["biomes"].map { biomeIDs($0) ?? [] }
            let listedSeasons = rule["seasons"].map { seasonNames($0) ?? [] }
            let hours = (0..<24).filter { hour in rule["hours"].map { hourMatches($0, hour: hour) == true } ?? true }
            var skies: [CreatureGuide.Weather?] = [nil]
            if let listed = rule["weather"] {
                skies = CreatureGuide.Weather.allCases.filter { sky in
                    (question.weather == nil || question.weather == sky) && weatherMatches(listed, weather: sky) == true
                }
            }
            guard !hours.isEmpty else { continue }
            for season in CreatureGuide.Season.allCases
            where (question.season == nil || question.season == season) && listedSeasons?.contains(season.rawValue) != false {
                for region in Region.allCases
                where (question.region == nil || question.region == region)
                    && biomes?.contains("planetoid." + region.rawValue) != false {
                    for sky in skies {
                        found.append((Place(habitat: habitat, region: region, season: season), sky, hours))
                    }
                }
            }
        }
        return found
    }

    /// Consecutive clock hours with identical catches, including across midnight.
    private static func runs(_ hours: Hours, requested: Int?) -> [(start: Int, length: Int, ids: Set<String>)] {
        // A creature that arrives later must not shorten the window for those here now.
        var eligible = hours
        if let requested {
            let here = hours[requested] ?? []
            eligible = hours.mapValues { $0.intersection(here) }
        }
        eligible = eligible.filter { !$0.value.isEmpty }
        if eligible.count == 24, let ids = eligible[0], eligible.values.allSatisfy({ $0 == ids }) { return [(0, 24, ids)] }
        var result: [(start: Int, length: Int, ids: Set<String>)] = []
        for (start, ids) in eligible where eligible[(start + 23) % 24] != ids {
            var length = 1
            while length < 24 && eligible[(start + length) % 24] == ids { length += 1 }
            if let requested, (requested + 24 - start) % 24 >= length { continue }
            result.append((start, length, ids))
        }
        return result
    }

    private static func at(_ skies: [CreatureGuide.Weather?: Hours], _ weathers: Set<CreatureGuide.Weather?>,
                           only pool: Set<String>) -> Hours {
        var found: Hours = [:]
        for weather in weathers {
            for (hour, ids) in skies[weather] ?? [:] {
                let kept = ids.intersection(pool)
                if !kept.isEmpty { found[hour, default: []].formUnion(kept) }
            }
        }
        return found
    }

    private static func sharedSpots(_ creatures: [CatalogueValue], question: Question, marks: [String: [Mark]],
                                    limit: Int, offset: Int, notice: String?, copy: AdviceLanguage = .tool,
                                    displayNames: GameNames? = nil) -> String {
        var table: [Place: [CreatureGuide.Weather?: Hours]] = [:]
        var names: [String: String] = [:]
        var waters: [String: String] = [:]
        var rules: [String: [CatalogueValue]] = [:]
        var needed: Set<String> = []
        var checks: Set<String> = []
        var isletsOnly: Set<String> = []
        for creature in creatures {
            guard let id = creature["id"]?.string else { continue }
            names[id] = creature["name"]?.localized(question.language) ?? id
            rules[id] = creature["spawn"]?.array ?? []
            if let habitat = creature["habitat"]?.string, waters[habitat] == nil {
                waters[habitat] = CreatureGuide.habitatTitle(of: creature, language: question.language)
            }
            if needsCatch(marks[id] ?? []) { needed.insert(id) }
            var regions: Set<Region> = []
            for (place, weather, hours) in places(creature, question: question) {
                if question.hour.map({ hours.contains($0) }) ?? true { regions.insert(place.region) }
                // Starsea is many islets with their own lists, so it is no single spot unless the player asks for it.
                guard place.region != .starsea || question.region == .starsea else { continue }
                for hour in hours { table[place, default: [:]][weather, default: [:]][hour, default: []].insert(id) }
            }
            if regions.isEmpty { checks.insert(id) }
            else if regions == [.starsea] && question.region == nil { isletsOnly.insert(id) }
        }

        // A known need always outranks a crowd of unmarked species.
        let personal = !needed.subtracting(checks).subtracting(isletsOnly).isEmpty
        let pool = personal ? needed : Set(names.keys)
        // The same catches in several regions are one choice for the player.
        var stops: [Stop: [Region]] = [:]
        for (place, skies) in table {
            let steady = at(skies, [nil, question.weather], only: pool)
            // Weather is not the player's to choose. Lead with what appears in any weather when something does.
            let usable = question.hour.map { steady[$0] != nil } ?? !steady.isEmpty
            var options: [(CreatureGuide.Weather?, Hours)] = [(question.weather, steady)]
            if !usable && question.weather == nil {
                options = CreatureGuide.Weather.allCases.map { ($0, at(skies, [$0], only: pool)) }
            }
            for (weather, hours) in options {
                for run in runs(hours, requested: question.hour) {
                    let stop = Stop(habitat: place.habitat, season: place.season, weather: weather,
                                    start: run.start, length: run.length, ids: run.ids)
                    stops[stop, default: []].append(place.region)
                }
            }
        }

        var lines = [([copy.core("One spot")] + question.labels(copy: copy)).joined(separator: " · ")]
        if let seasonNotice = question.seasonNotice(copy: copy) { lines.append(seasonNotice) }
        func order(_ region: Region) -> Int { Region.allCases.firstIndex(of: region) ?? 0 }
        var covered: Set<String> = []
        var shownRegions: Set<Region> = []
        var shown = 0
        while shown < 3 {
            // Reserve a stop for the other galaxy if it adds a catch.
            func rank(_ entry: (key: Stop, value: [Region])) -> [Int] {
                let added = entry.key.ids.subtracting(covered).count
                let newRegion = added > 0 && !shownRegions.isSuperset(of: entry.value)
                return [newRegion ? 0 : 1, -added, -entry.key.ids.count, -entry.key.length,
                        entry.value.map(order).min() ?? 0]
            }
            func title(_ stop: Stop) -> String {
                [stop.habitat, stop.season.rawValue, stop.weather?.rawValue ?? ""].joined(separator: " ") + " \(100 + stop.start)"
            }
            let best = stops.min { left, right in
                let a = rank(left), b = rank(right)
                return a == b ? title(left.key) < title(right.key) : a.lexicographicallyPrecedes(b)
            }
            guard let best, !best.key.ids.isSubset(of: covered) else { break }
            let stop = best.key
            let regions = best.value.sorted { order($0) < order($1) }
            stops[stop] = nil
            covered.formUnion(stop.ids)
            shownRegions.formUnion(regions)
            shown += 1
            let hour = question.hour ?? stop.start
            let skies = regions.first.flatMap { table[Place(habitat: stop.habitat, region: $0, season: stop.season)] } ?? [:]
            var leaving: [String: [String]] = [:]
            var urgency: [String: Int] = [:]
            for id in stop.ids {
                let windows = rules[id] ?? []
                guard !windows.isEmpty else { continue }
                var labels: [String] = []
                var score = 0
                if let sky = stop.weather, windows.allSatisfy({ onlyWeather($0, weather: sky) }) { labels.append(copy.core("weather")); score += 4 }
                if windows.allSatisfy({ onlyTime($0, hour: hour) }) { labels.append(copy.core("hours")); score += 2 }
                if onlyIn(stop.season, rules: windows) { labels.append(copy.core("season")); score += 1 }
                if !labels.isEmpty { leaving[id] = labels }
                urgency[id] = score
            }
            let others = at(skies, [nil, stop.weather], only: Set(names.keys).subtracting(needed))
            var unmarked = others[stop.start] ?? []
            for hour in stop.hours { unmarked.formIntersection(others[hour] ?? []) }
            let place = [waters[stop.habitat] ?? CreatureGuide.habitatTitle(stop.habitat, copy: copy), regions.map { $0.title(copy: copy) }.joined(separator: copy.core(" or ")),
                         copy.usesLocalizedProse ? stop.season.cardLabel : stop.season.rawValue.capitalized,
                         stop.weather.map { copy.usesLocalizedProse ? $0.cardLabel : $0.rawValue.capitalized } ?? copy.core("Any weather")]
            let time = stop.length == 24 ? copy.core("all day") : "\(stop.start):00–\((stop.start + stop.length - 1) % 24):00"
            let count = stop.ids.intersection(needed).count
            lines.append(([shown == 1 ? copy.core("Best") : copy.core("Alternative")] + place
                          + [time, copy.core("%@ needed", count), copy.core("%@ unknown", unmarked.count)]).joined(separator: " · "))
            // What will not wait comes first.
            let ordered = stop.ids.sorted { left, right in
                let a = urgency[left] ?? 0, b = urgency[right] ?? 0
                return a == b ? (names[left] ?? left, left) < (names[right] ?? right, right) : a > b
            }
            let page = ordered.dropFirst(offset).prefix(min(limit, 20))
            let labels = page.map { id -> String in
                let suffix = leaving[id].map { copy.core(" (leaves when %@ changes)", $0.joined(separator: "/")) } ?? ""
                let name = names[id] ?? id
                return (displayNames?.playerName(id, fallback: name) ?? name) + suffix
            }
            lines.append((personal ? copy.core("Needed · ") : copy.core("Unknown · ")) + labels.joined(separator: ", "))
            if stop.weather == nil {
                for sky in CreatureGuide.Weather.allCases {
                    let extra = (at(skies, [sky], only: pool)[hour] ?? []).subtracting(stop.ids).compactMap { names[$0] }.sorted()
                    if !extra.isEmpty { lines.append(copy.core("Also in %@ · %@", copy.usesLocalizedProse ? sky.cardLabel : sky.rawValue, extra.prefix(5).joined(separator: ", "))) }
                }
            }
            if offset + page.count < ordered.count { lines.append(copy.core("Next offset · %@", offset + page.count)) }
        }
        if shown == 0 { lines.append(copy.core("No shared spot fits. Check conditions or ask for individual windows.")) }
        if !isletsOnly.isEmpty {
            let wanted = isletsOnly.intersection(needed)
            let examples = (wanted.isEmpty ? isletsOnly : wanted).compactMap { names[$0] }.sorted().prefix(5).joined(separator: ", ")
            lines.append(copy.core("Only on Starsea islets · %@ needed · %@ unknown · %@", wanted.count, isletsOnly.count - wanted.count, examples))
        }
        if question.region == .starsea { lines.append(copy.core("Each islet has its own list. Use plan_starsea_voyage to choose one.")) }
        if !checks.isEmpty {
            let count = checks.intersection(needed).count
            let examples = checks.compactMap { names[$0] }.sorted().prefix(5).joined(separator: ", ")
            lines.append(copy.core("Check only · %@ needed · %@ unknown · %@", count, checks.count - count, examples))
        }
        lines.append(copy.core("Distinct kinds, not sighting odds. Game hours inclusive. An unlisted condition counts as no limit. Unknown means unmarked. Check access."))
        if let notice { lines.append(notice) }
        lines.append("Miracle Parade · " + CreatureGuide.creatureSource.absoluteString)
        return lines.joined(separator: "\n")
    }

    // MARK: Listed windows

    private enum Check { case skip, open, yes, no, unclear }

    /// One asked condition against one listed window: yes, no, open (nothing listed) or unclear (not readable).
    private static func dimension(_ rule: [String: CatalogueValue], _ key: String, asked: Bool,
                                  _ matches: (CatalogueValue) -> Bool?) -> Check {
        guard asked else { return .skip }
        guard let listed = rule[key] else { return .open }
        switch matches(listed) {
        case true?: return .yes
        case false?: return .no
        case nil: return .unclear
        }
    }

    static func seasonNames(_ raw: CatalogueValue?) -> [String]? {
        guard let list = raw?.array, !list.isEmpty else { return nil }
        let names = list.compactMap(\.string)
        guard names.count == list.count else { return nil }
        return names.map { $0.lowercased() == "fall" ? "autumn" : $0.lowercased() }
    }

    static func biomeIDs(_ raw: CatalogueValue?) -> [String]? {
        guard let list = raw?.array, !list.isEmpty else { return nil }
        let ids = list.compactMap { $0["id"]?.string }
        return ids.count == list.count ? ids : nil
    }

    /// Clock-hour ranges, keeping uncertainty at a changeover hour or an unreadable range.
    static func hourMatches(_ raw: CatalogueValue, hour: Int) -> Bool? {
        guard let ranges = raw.array, !ranges.isEmpty else { return nil }
        var uncertain = false
        for range in ranges {
            guard let pair = range.array, pair.count == 2,
                  case .integer(let start) = pair[0], case .integer(let end) = pair[1],
                  (0...24).contains(start), (0...24).contains(end) else { uncertain = true; continue }
            if start == end || hour == start % 24 || hour == end % 24 { uncertain = true }
            else if (start < hour && hour < end) || (start > end && (hour > start || hour < end)) { return true }
        }
        return uncertain ? nil : false
    }

    /// Only rule a creature out when the whole weather list is understood.
    static func weatherMatches(_ raw: CatalogueValue, weather: CreatureGuide.Weather) -> Bool? {
        guard let listed = raw.array, !listed.isEmpty else { return nil }
        let labels = listed.compactMap(\.string).map { $0.lowercased() }
        if labels.contains(weather.rawValue) { return true }
        if labels.count != listed.count || labels.contains(where: { CreatureGuide.Weather(rawValue: $0) == nil }) { return nil }
        return false
    }

    /// Compare one listed window with the asked conditions, or nil when it rules the creature out.
    static func ruleFit(_ rule: [String: CatalogueValue], _ question: Question) -> (fit: Fit, unclear: [String])? {
        let region = question.region.map { "planetoid." + $0.rawValue }
        let checks: [(String, Check)] = [
            ("region", dimension(rule, "biomes", asked: region != nil) { raw in biomeIDs(raw).map { $0.contains(region ?? "") } }),
            ("season", dimension(rule, "seasons", asked: question.season != nil) { raw in
                seasonNames(raw).map { $0.contains(question.season?.rawValue ?? "") } }),
            ("hour", dimension(rule, "hours", asked: question.hour != nil) { raw in hourMatches(raw, hour: question.hour ?? 0) }),
            ("weather", dimension(rule, "weather", asked: question.weather != nil) { raw in
                question.weather.flatMap { weatherMatches(raw, weather: $0) } })
        ]
        if checks.contains(where: { $0.1 == .no }) { return nil }
        let unclear = checks.filter { $0.1 == .unclear }.map(\.0)
        if !unclear.isEmpty { return (.unconfirmed, unclear) }
        // A listed match for the region or weather alone does not establish a match for now.
        if question.asksForNow, rule["hours"] == nil { return (.open, []) }
        return (checks.contains { $0.1 == .yes } ? .listed : .open, [])
    }

    /// The best fit across a creature's listed windows, or nil when every window excludes it.
    static func creatureFit(_ rules: [CatalogueValue], _ question: Question) -> (fit: Fit, unclear: [String])? {
        guard !rules.isEmpty else { return (.unconfirmed, ["spawn_conditions"]) }
        var best: (fit: Fit, unclear: [String])?
        for rule in rules {
            // An unreadable window stays unconfirmed; a readable one that rules the creature out is skipped.
            let fit: (fit: Fit, unclear: [String])?
            if let object = rule.object { fit = ruleFit(object, question) } else { fit = (.unconfirmed, ["spawn_conditions"]) }
            if let fit,best == nil || fitOrder[fit.fit, default: 2] < fitOrder[best!.fit, default: 2] { best = fit }
        }
        return best
    }

    /// The game calls a tier 3 creature rare when it is first caught, and uses the same tier names for furniture.
    static func rarity(of creature: CatalogueValue) -> String? {
        switch creature["rarity"]?.listedPrice {
        case 2: return "uncommon"
        case 3: return "rare"
        default: return nil
        }
    }

    /// Show each window as listed. A condition the window does not mention has no listed limit.
    static func listedWindows(_ rules: [CatalogueValue], localized: Bool = false) -> [String] {
        rules.compactMap(\.object).map { rule in
            var parts: [String] = []
            if let regions = biomeIDs(rule["biomes"]) {
                parts.append(regions.map { id in
                    let name = id.replacingOccurrences(of: "planetoid.", with: "")
                    if localized, let biome = CreatureGuide.Biome(rawValue: id) { return biome.title(copy: .player) }
                    return Region(rawValue: name)?.title ?? name.capitalized
                }.joined(separator: ", "))
            }
            if let seasons = seasonNames(rule["seasons"]) {
                parts.append(seasons.map { season in
                    (localized ? CreatureGuide.Season(rawValue: season)?.cardLabel : nil) ?? season.capitalized
                }.joined(separator: ", "))
            }
            if let hours = rule["hours"]?.array, !hours.isEmpty {
                parts.append(hours.map { range -> String in
                    guard let pair = range.array, pair.count == 2, case .integer(let start) = pair[0],
                          case .integer(let end) = pair[1] else {
                        return localized ? String(localized: "Hours unreadable", bundle: .module) : "hours unreadable"
                    }
                    return "\(start):00–\(end):00"
                }.joined(separator: ", "))
            }
            if let weather = rule["weather"]?.array, !weather.isEmpty {
                parts.append(weather.map { entry in
                    guard let name = entry.string else {
                        return localized ? String(localized: "Weather unreadable", bundle: .module) : "weather unreadable"
                    }
                    return (localized ? CreatureGuide.Weather(rawValue: name.lowercased())?.cardLabel : nil) ?? name.capitalized
                }.joined(separator: ", "))
            }
            guard parts.isEmpty else { return parts.joined(separator: " · ") }
            return localized ? String(localized: "No listed limits", bundle: .module) : "no listed limits"
        }
    }

    /// True when every listed window names exactly the asked season and no other.
    static func onlyIn(_ season: CreatureGuide.Season?, rules: [CatalogueValue]) -> Bool {
        guard let season, !rules.isEmpty else { return false }
        return rules.allSatisfy { Set(seasonNames($0["seasons"]) ?? []) == [season.rawValue] }
    }

    static func onlyWeather(_ rule: CatalogueValue, weather: CreatureGuide.Weather) -> Bool {
        guard let listed = rule["weather"]?.array, !listed.isEmpty else { return false }
        return listed.allSatisfy { $0.string?.lowercased() == weather.rawValue }
    }

    static func onlyTime(_ rule: CatalogueValue, hour: Int) -> Bool {
        guard let ranges = rule["hours"], hourMatches(ranges, hour: hour) == true else { return false }
        return (0..<24).contains { hourMatches(ranges, hour: $0) == false }
    }

    /// The catalogue's notes for finding a catch and locating its exhibit. Descriptions and trivia stay out.
    static func clues(_ creature: CatalogueValue, language: String = "eng", copy: AdviceLanguage = .tool) -> [(label: String, value: String)] {
        (creature["extra"]?.array ?? []).compactMap { row in
            guard let label = row["label"]?.english, catchFields.contains(label),
                  let value = row["value"]?.english, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            guard copy.usesLocalizedProse else { return (label, value) }
            let words = row["value"]?[language]?.string ?? value
            return (copy.core(label), words)
        }
    }

    // MARK: The player's marks

    /// Join saved creature notes and gallery marks to catalogue creatures, on this device.
    ///
    /// A note without a catalogue ID is matched by its exact name, and only when one creature has that name.
    static func marks(for creatures: [CatalogueValue], plan: PlayGoals, language: String = "eng") -> (evidence: [String: [Mark]], unmatched: Int) {
        let ids = Set(creatures.compactMap { $0["id"]?.string })
        var byName: [String: Set<String>] = [:]
        for creature in creatures {
            guard let id = creature["id"]?.string, let name = creature["name"] else { continue }
            for label in [name.english, name.localized(language)].compactMap({ $0 }) {
                byName[RecipeGuide.catalogueNameKey(label), default: []].insert(id)
            }
        }
        var evidence: [String: [Mark]] = [:]
        var unmatched = 0
        for note in plan.collectionNotes where note.category == .creatures {
            var key = note.catalogueID.flatMap { ids.contains($0) ? $0 : nil }
            if key == nil, let options = byName[RecipeGuide.catalogueNameKey(note.name)], options.count == 1 { key = options.first }
            guard let key else { unmatched += 1; continue }
            evidence[key, default: []].append(Mark(kind: note.state.rawValue, observedAt: note.reportedAt.ISO8601Format()))
        }
        for mark in plan.museumDonations where ids.contains(mark.creatureID) {
            evidence[mark.creatureID, default: []].append(Mark(kind: mark.mark.rawValue, observedAt: mark.observedAt))
        }
        return (evidence, unmatched)
    }

    /// A discovery can still need a gallery donation. Keep that need distinct from discovery status.
    private static func needsCatch(_ marks: [Mark]) -> Bool {
        let kinds = Set(marks.map(\.kind))
        return !kinds.contains("donated") && (kinds.contains("wanted") || kinds.contains("not_donated"))
    }

    /// The ordinary list describes what the player has already seen.
    static func status(_ marks: [Mark]) -> Status {
        let kinds = Set(marks.map(\.kind))
        if kinds.contains("donated") { return .donated }
        if kinds.contains("discovered") { return .discovered }
        if kinds.contains("not_donated") || kinds.contains("wanted") { return .newToYou }
        return .unknown
    }
}
