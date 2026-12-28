import Foundation

/// Answer “what can I catch?” from the whole public creature table. The planet's own marks join on this device.
///
/// This mirrors `find_what_to_catch` on the servers. Catalogue descriptions and trivia can give away a sighting
/// mystery, so only the catch notes are kept, and the question takes no description of what the player saw.
public enum CatchGuide {
    public enum Kind: String, CaseIterable, Sendable { case fish, bug, shore }
    public enum Region: String, CaseIterable, Sendable { case hexia, tafa, starsea }
    /// Evidence strength of a creature's best listed window, best first.
    public enum Fit: String, Sendable { case listed, open, unconfirmed }
    public enum Status: String, CaseIterable, Sendable {
        case newToYou = "new to you", unknown, discovered, donated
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
                       "low lake": "Lowlake", "waterfall": "Falldown"]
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
        public var weather: CreatureGuide.Weather?
        public var language = "eng"
        public var bestPaidFirst = false

        public init(kind: Kind? = nil, habitat: String? = nil, region: Region? = nil,
                    season: CreatureGuide.Season? = nil, hour: Int? = nil, weather: CreatureGuide.Weather? = nil) {
            self.kind = kind
            self.habitat = habitat
            self.region = region
            self.season = season
            self.hour = hour
            self.weather = weather
        }

        var hasConditions: Bool { region != nil || season != nil || hour != nil || weather != nil }

        var labels: [String] {
            [kind.map { $0 == .shore ? "Shore creatures" : $0.rawValue.capitalized + ($0 == .bug ? "s" : "") },
             habitat.map(CreatureGuide.habitatTitle), region.map { $0.rawValue.capitalized },
             season.map { $0.rawValue.capitalized }, hour.map { "\($0):00 in game" }, weather.map { $0.rawValue.capitalized }]
                .compactMap { $0 }
        }
    }

    /// One saved mark joined to a creature: a collection note's state or a gallery mark.
    public struct Mark: Sendable, Equatable {
        public let kind: String
        public let observedAt: String
    }

    public struct Row: Sendable {
        public let id: String
        public let name: String
        public let kind: Kind?
        public let habitat: String?
        public let sellPrice: Double?
        public let sellPriceByStars: String?
        public let windows: [String]
        public let clues: [(label: String, value: String)]
        public let fit: Fit?
        public let unconfirmed: [String]
        public let onlyInAskedSeason: Bool
        public let onlyAtAskedTime: Bool
        public let onlyInAskedWeather: Bool

        var specialCount: Int {
            [onlyInAskedSeason, onlyAtAskedTime, onlyInAskedWeather].filter { $0 }.count
        }
        public let status: Status?
        public let marks: [Mark]

        func line(currency: String) -> String {
            var head = [name]
            if let kind { head.append(kind == .shore ? "shore creature" : kind.rawValue) }
            if let habitat { head.append(CreatureGuide.habitatTitle(habitat)) }
            if let fit { head.append(unconfirmed.isEmpty ? fit.rawValue : "unconfirmed (" + unconfirmed.joined(separator: ", ") + ")") }
            if onlyInAskedSeason { head.append("only in the asked season") }
            if onlyAtAskedTime { head.append("only at the asked time") }
            if onlyInAskedWeather { head.append("only in the asked weather") }
            if let status { head.append("you: " + status.rawValue) }
            var lines = [head.joined(separator: " · ")]
            // The list by stars starts with the one-star price.
            if let sellPriceByStars { lines.append("Sell price by stars · " + sellPriceByStars) }
            else if let sellPrice { lines.append("Sells for · \(sellPrice.formatted()) \(currency) at one star") }
            lines += windows.map { "Listed window · " + $0 }
            if !clues.isEmpty { lines.append(clues.map { "\($0.label) · \($0.value)" }.joined(separator: " · ")) }
            if !marks.isEmpty {
                lines.append("Saved marks · " + marks.map { "\($0.kind.replacingOccurrences(of: "_", with: " ")) \($0.observedAt)" }
                    .joined(separator: ", "))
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

        public var text: String {
            var lines = ["What can I catch · " + (question.labels.isEmpty ? "Any creature" : question.labels.joined(separator: " · "))]
            var counts = ["Matching \(matching)"]
            counts += Kind.allCases.compactMap { kind in byKind[kind].map { "\(kind.rawValue) \($0)" } }
            counts += [Fit.listed, .open, .unconfirmed].compactMap { fit in byFit[fit].map { "\(fit.rawValue) \($0)" } }
            if question.bestPaidFirst {
                lines.append("Highest listed one-star prices first. Unconfirmed windows follow. " + RecipeGuide.normalPriceCaveat)
            }
            if let onlyInAskedSeason { counts.append("only in the asked season \(onlyInAskedSeason)") }
            if let onlyAtAskedTime { counts.append("only at the asked time \(onlyAtAskedTime)") }
            if let onlyInAskedWeather { counts.append("only in the asked weather \(onlyInAskedWeather)") }
            lines.append(counts.joined(separator: " · "))
            if let youHave {
                lines.append("On this planet · " + Status.allCases.compactMap { status in
                    youHave[status].map { "\(status.rawValue) \($0)" }
                }.joined(separator: " · "))
            }
            if unmatchedNotes > 0 { lines.append("Creature notes the catalogue cannot name · \(unmatchedNotes)") }
            if let shownWithoutOnesYouHave {
                lines.append("Hidden what you already discovered or donated · \(shownWithoutOnesYouHave) left")
            }
            if skipNeedsPlanet { lines.append("Open a planet to hide what the player already has. Nothing was hidden.") }
            if rows.isEmpty { lines.append("Nothing listed matches. Clear a condition to see more.") }
            let currency = GameMoney.name("Dough", language: question.language)
            lines += rows.map { $0.line(currency: currency) }
            if let nextOffset { lines.append("Next offset · \(nextOffset)") }
            lines.append(Self.coverage(withMarks: youHave != nil))
            if let notice { lines.append(notice) }
            lines.append("Miracle Parade · " + CreatureGuide.creatureSource.absoluteString)
            return lines.joined(separator: "\n")
        }

        static func coverage(withMarks: Bool) -> String {
            "Public catalogue listings of where and when each creature can appear. 'listed' means a listed window includes "
                + "what you asked, 'open' means the catalogue lists no limit on it, 'unconfirmed' means the listing could not be "
                + "compared. A condition a window does not mention has no listed limit. Changeover hours stay unconfirmed. "
                + "Confirm local conditions and access in game. "
                + (withMarks ? "Marks come from this planet's saved collection notes and gallery marks; a creature without a mark "
                    + "is unknown, and Omnidex totals cannot identify one. "
                    : "Without a planet nothing is known about what the player already has. ")
                + "This answers what can be caught. To identify a creature the player saw and wants a hint about, use "
                + "narrow_creature_sighting, which gives hints before any names."
        }
    }

    /// Count named discoveries by exact catalogue ID. These are lower bounds, never a complete Omnidex reading.
    public static func namedCounts(in plan: PlayGoals, using reader: CatalogueReader, sample: Bool = false) async throws -> [String] {
        let ids = Set(plan.collectionNotes.compactMap { note in
            note.category == .creatures && note.state == .discovered ? note.catalogueID : nil
        })
        guard !ids.isEmpty else { return [] }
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
        return groups.keys.sorted().map { "\($0) · \(groups[$0]?.count ?? 0) named discoveries" }
    }

    /// Read the whole public creature table. Nothing from the question or the journal is sent with it.
    static func loadTable(using reader: CatalogueReader, language: String = "eng") async throws -> (rows: [CatalogueValue], notice: String?) {
        let (rows, date) = try await CreatureGuide.creatureRows(using: reader, language: language)
        return (rows, date.map { "Creatures · Saved reference from \($0.ISO8601Format()). Check catches in game." })
    }

    /// The practice planet's fictional creatures, from the same bundled file as the sample outing.
    static func sampleTable() throws -> [CatalogueValue] {
        struct Sample: Decodable { let creatures: [CatalogueValue] }
        guard let file = Bundle.main.url(forResource: "sample-outing", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try JSONDecoder().decode(Sample.self, from: Data(contentsOf: file)).creatures
    }

    public static func answer(_ question: Question, using reader: CatalogueReader, sample: Bool = false,
                              plan: PlayGoals? = nil, skipOnesIHave: Bool = false,
                              limit: Int = pageSize, offset: Int = 0) async throws -> Answer {
        let rows: [CatalogueValue]
        let notice: String?
        if sample {
            rows = try sampleTable()
            notice = "Sample creatures"
        } else {
            let table = try await loadTable(using: reader, language: question.language)
            rows = table.rows
            notice = table.notice
        }
        return answer(question, table: rows, plan: plan, skipOnesIHave: skipOnesIHave, limit: limit, offset: offset, notice: notice)
    }

    static func answer(_ question: Question, table: [CatalogueValue], plan: PlayGoals?, skipOnesIHave: Bool,
                       limit: Int, offset: Int, notice: String?) -> Answer {
        let creatures = table.filter { row in
            row["kind"]?.string == "critter" &&
                row["id"]?.string.map { $0.range(of: #"^critter\.[0-9]{1,20}\z"#, options: .regularExpression) != nil } == true
        }
        let joined = plan.map { marks(for: creatures, plan: $0, language: question.language) }
        var found: [Row] = []
        for creature in creatures {
            let kind = creature["category"]?.string.flatMap { categoryKind[$0] }
            if let asked = question.kind, kind != asked { continue }
            if let asked = question.habitat, creature["habitat"]?.string != asked { continue }
            let rules = creature["spawn"]?.array ?? []
            let fit = question.hasConditions ? creatureFit(rules, question) : nil
            if question.hasConditions && fit == nil { continue }
            let id = creature["id"]?.string ?? ""
            let evidence = joined?.evidence[id] ?? []
            let price = creature["sellPrice"]?.listedPrice
            let stars = creature["extra"]?.array?.first { $0["label"]?.english == "Sell price by stars" }?["value"]?.english
            found.append(Row(id: id, name: creature["name"]?.localized(question.language) ?? id, kind: kind, habitat: creature["habitat"]?.string,
                             sellPrice: price, sellPriceByStars: price == nil ? nil : stars,
                             windows: listedWindows(rules), clues: clues(creature), fit: fit?.fit, unconfirmed: fit?.unclear ?? [],
                             onlyInAskedSeason: onlyIn(question.season, rules: rules),
                             onlyAtAskedTime: question.hour.map { hour in
                                 !rules.isEmpty && rules.allSatisfy { rule in
                                     rule["hours"].flatMap { hourMatches($0, hour: hour) } == true
                                 }
                             } ?? false,
                             onlyInAskedWeather: question.weather.map { weather in
                                 !rules.isEmpty && rules.allSatisfy { rule in
                                     rule["weather"].flatMap { weatherMatches($0, weather: weather) } == true
                                 }
                             } ?? false,
                             status: joined.map { _ in status(evidence) }, marks: evidence))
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
            let a = (left.fit.flatMap { fitOrder[$0] } ?? 0, left.status.flatMap { statusOrder[$0] } ?? 0, -left.specialCount)
            let b = (right.fit.flatMap { fitOrder[$0] } ?? 0, right.status.flatMap { statusOrder[$0] } ?? 0, -right.specialCount)
            return a != b ? a < b : (left.name, left.id) < (right.name, right.id)
        }
        let page = Array(found.dropFirst(offset).prefix(limit))
        let end = offset + page.count
        return Answer(question: question, rows: page, matching: matching, byKind: byKind, byFit: byFit,
                      onlyInAskedSeason: onlyCount, onlyAtAskedTime: timeCount, onlyInAskedWeather: weatherCount,
                      youHave: youHave, unmatchedNotes: joined?.unmatched ?? 0,
                      shownWithoutOnesYouHave: shownWithout, skipNeedsPlanet: skipOnesIHave && joined == nil,
                      nextOffset: end < found.count ? end : nil, notice: notice)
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

    /// Show each window as listed. A condition the window does not mention has no listed limit.
    static func listedWindows(_ rules: [CatalogueValue]) -> [String] {
        rules.compactMap(\.object).map { rule in
            var parts: [String] = []
            if let regions = biomeIDs(rule["biomes"]) {
                parts.append(regions.map { $0.replacingOccurrences(of: "planetoid.", with: "").capitalized }.joined(separator: ", "))
            }
            if let seasons = seasonNames(rule["seasons"]) { parts.append(seasons.map(\.capitalized).joined(separator: ", ")) }
            if let hours = rule["hours"]?.array, !hours.isEmpty {
                parts.append(hours.map { range -> String in
                    guard let pair = range.array, pair.count == 2, case .integer(let start) = pair[0],
                          case .integer(let end) = pair[1] else { return "hours unreadable" }
                    return "\(start):00–\(end):00"
                }.joined(separator: ", "))
            }
            if let weather = rule["weather"]?.array, !weather.isEmpty {
                parts.append(weather.map { $0.string?.capitalized ?? "weather unreadable" }.joined(separator: ", "))
            }
            return parts.isEmpty ? "no listed limits" : parts.joined(separator: " · ")
        }
    }

    /// True when every listed window names exactly the asked season and no other.
    static func onlyIn(_ season: CreatureGuide.Season?, rules: [CatalogueValue]) -> Bool {
        guard let season, !rules.isEmpty else { return false }
        return rules.allSatisfy { rule in rule.object.map { seasonNames($0["seasons"]) == [season.rawValue] } ?? false }
    }

    /// The catalogue's notes for finding a catch and locating its exhibit. Descriptions and trivia stay out.
    static func clues(_ creature: CatalogueValue) -> [(label: String, value: String)] {
        (creature["extra"]?.array ?? []).compactMap { row in
            guard let label = row["label"]?.english, catchFields.contains(label),
                  let value = row["value"]?.english, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return (label, value)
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

    /// Donated outranks discovered, and either outranks a mark that only says it is still missing. No mark is unknown.
    static func status(_ marks: [Mark]) -> Status {
        let kinds = Set(marks.map(\.kind))
        if kinds.contains("donated") { return .donated }
        if kinds.contains("discovered") { return .discovered }
        if kinds.contains("not_donated") || kinds.contains("wanted") { return .newToYou }
        return .unknown
    }
}
