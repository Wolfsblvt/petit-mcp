import Foundation
import MCP
@testable import PlanetCore
@testable import PlanetTools
import XCTest

/// The synthetic catalogue of the servers' catch-and-give tests (petit-mcp#317). It records every request, and any request it does not
/// serve fails, so a name the player typed or a roster name can never reach the source unnoticed.
private final class CatchCatalogue: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var seen: [String] = []

    static func reset() { lock.withLock { seen = [] } }
    static var requests: [String] { lock.withLock { seen } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    static let secret = "SECRET descriptive answer"

    private static func creature(_ number: Int, _ name: String, _ category: String, _ habitat: String, _ window: String?) -> String {
        let slug = name.lowercased().replacingOccurrences(of: " ", with: "-")
        let spawn = window.map { "[\($0)]" } ?? "[]"
        let price = [1: "20", 2: #"{"value":40}"#, 3: "60", 7: "100"][number] ?? "null"
        let place = habitat == "Lowlake" ? #"{"label":{"eng":"Habitat"},"value":{"eng":"Lowland lake","deu":"Tieflandsee"}},"# : ""
        return #"{"sellPrice":\#(price),"id":"critter.\#(number)","slug":"\#(slug)","kind":"critter","name":{"eng":"\#(name)"},"category":"\#(category)","#
            + #""habitat":"\#(habitat)","description":{"eng":"\#(secret)"},"spawn":\#(spawn),"extra":[\#(place)"#
            + #"{"label":{"eng":"Shadow size"},"value":{"eng":"Medium"}},{"label":{"eng":"Islets"},"value":{"eng":"Fixture Islet"}},"#
            + #"{"label":{"eng":"Sell price by stars"},"value":{"eng":"1 star 20, 2 stars 30"}},"#
            + #"{"label":{"eng":"Exhibit"},"value":{"eng":"Fixture Gallery"}}]}"#
    }

    private static func biome(_ regions: String...) -> String {
        "[" + regions.map { #"{"id":"planetoid.\#($0)","kind":"planetoid"}"# }.joined(separator: ",") + "]"
    }

    static let creatures = "[" + [
        #"{"id":42,"name":false}"#,
        creature(1, "Frost Trout", "fish", "InlandRiver", #"{"biomes":\#(biome("tafa")),"seasons":["winter"]}"#),
        creature(2, "Winter Eel", "fish", "Sea", #"{"biomes":\#(biome("hexia", "tafa")),"seasons":["winter","spring"],"hours":[[20,24]]}"#),
        creature(3, "River Minnow", "fish", "InlandRiver", #"{"biomes":\#(biome("hexia"))}"#),
        creature(4, "Summer Carp", "fish", "InlandRiver", #"{"biomes":\#(biome("hexia")),"seasons":["summer"]}"#),
        creature(5, "Snow Beetle", "bug", "Trees", #"{"biomes":\#(biome("hexia")),"seasons":["winter"],"weather":["snow"]}"#),
        creature(6, "Tide Crab", "critter", "IntertidalZone", #"{"biomes":\#(biome("starsea")),"seasons":["winter"],"weather":["rain"]}"#),
        creature(7, "Odd Carp", "fish", "Sea", #"{"biomes":\#(biome("hexia")),"seasons":"winter"}"#)
    ].joined(separator: ",") + "]"

    static let neighbors = #"""
    [{"id":"neighbor.1","slug":"aster","kind":"neighbor","name":{"eng":"Aster"},
      "lovedGifts":[{"id":"crop.10"}],"likedGifts":[],"dislikedGifts":[],
      "likedTags":{"value":["color:red"]},"dislikedTags":{"value":["plant:pepper"]}},
     {"id":"neighbor.2","slug":"brook","kind":"neighbor","name":{"eng":"Brook"},"lovedGifts":[],"likedGifts":[],
      "dislikedGifts":[],"likedTags":{"value":["plant:berry"]},"dislikedTags":{"value":["color:red"]}},
     {"id":"neighbor.3","slug":"cove","kind":"neighbor","name":{"eng":"Cove"},"lovedGifts":[],"likedGifts":[],
      "dislikedGifts":[{"id":"crop.10"}],"likedTags":{"value":null},"dislikedTags":{"value":null}},
     {"id":"neighbor.4","slug":"dawn","kind":"neighbor","name":{"eng":"Dawn"},"lovedGifts":[],"likedGifts":[],
      "dislikedGifts":[],"likedTags":{"value":null},"dislikedTags":{"value":null}},
     {"id":"neighbor.5","slug":"elm","kind":"neighbor","name":{"eng":"Elm"},"lovedGifts":[],"likedGifts":[],
      "dislikedGifts":[],"likedTags":{"value":["color:blue"]},"dislikedTags":{"value":null}},
     {"id":"neighbor.6","slug":"fern","kind":"neighbor","role":"npc","name":{"eng":"Fern the shopkeeper"},
      "lovedGifts":[],"likedGifts":[],"dislikedGifts":[],"likedTags":{"value":null},"dislikedTags":{"value":null}}]
    """#

    static let crops = #"""
    [{"id":"crop.10","slug":"sample-berry","kind":"crop","name":{"eng":"Sample Berry"},
      "countsAs":[{"key":"berry","name":{"eng":"Berry"}},{"key":"red-fruit","name":{"eng":"Red Fruit"}},
                  {"key":"fruit","name":{"eng":"Fruit"}}],"extra":[]}]
    """#

    static let index = #"""
    [{"id":"crop.10","kind":"crop","slug":"sample-berry","name":"Sample Berry"},
     {"id":"crop.11","kind":"crop","slug":"sample-berry-seeds","name":"Sample Berry Seeds"},
     {"id":"critter.1","kind":"critter","slug":"frost-trout","name":"Frost Trout"}]
    """#

    override func startLoading() {
        guard let url = request.url, url.host == "api.miracleparade.com" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let route = url.path + "?" + query.map { "\($0.name)=\($0.value ?? "")" }.sorted().joined(separator: "&")
        Self.lock.withLock { Self.seen.append(route) }
        var body: String
        switch route {
        case "/v1/datasets/calendar?langs=eng":
            body = #"{"seasons":[{"start":"2000-01-01T06:00:00","end":"2100-01-01T05:59:59","season":"winter"}],"market":[]}"#
        case "/v1/critter?langs=deu,eng":
            let night = #"{"biomes":\#(Self.biome("hexia","tafa")),"seasons":["winter"],"hours":[[18,6]],"weather":["rain"]}"#
            let late = #"{"biomes":\#(Self.biome("tafa")),"seasons":["winter"],"hours":[[20,3]],"weather":["rain","snow"]}"#
            body = "[" + [
                Self.creature(1, "Frost Trout", "fish", "Sea", night),
                Self.creature(2, "Winter Eel", "fish", "Sea", late),
                Self.creature(3, "River Minnow", "fish", "InlandRiver", night),
                Self.creature(4, "No sky", "fish", "Sea", #"{"biomes":\#(Self.biome("tafa")),"seasons":["winter"],"hours":[[20,3]],"weather":["fog"]}"#),
                Self.creature(5, "Boundary", "fish", "Sea", #"{"biomes":\#(Self.biome("tafa")),"seasons":["winter"],"hours":[[22,6]],"weather":["rain"]}"#),
                Self.creature(6, "Always", "fish", "Lowlake", #"{"biomes":\#(Self.biome("hexia","tafa","starsea"))}"#),
                Self.creature(7, "Drizzle", "fish", "Lowlake", #"{"biomes":\#(Self.biome("hexia","tafa")),"weather":["rain"]}"#),
                Self.creature(8, "Faraway", "fish", "Sea", #"{"biomes":\#(Self.biome("starsea"))}"#)
            ].joined(separator: ",") + "]"
            body = body.replacingOccurrences(of: #""eng":"Frost Trout""#, with: #""eng":"Frost Trout","deu":"Frostforelle""#)
        case "/v1/critter?langs=fra,eng":
            body = Self.creatures.replacingOccurrences(of: #""eng":"Frost Trout""#, with: #""eng":"Frost Trout","fra":"Truite givrée""#)
        case "/v1/neighbor?langs=fra,eng":
            body = Self.neighbors.replacingOccurrences(of: #""eng":"Aster""#, with: #""eng":"Aster","fra":"Astre""#)
        case "/v1/search-index?lang=fra&langs=fra,eng":
            body = #"[{"id":"crop.10","kind":"crop","name":"Baie bleue"}]"#
        case "/v1/crop?langs=fra,eng":
            body = Self.crops.replacingOccurrences(of: #""eng":"Sample Berry""#, with: #""eng":"Sample Berry","fra":"Baie bleue""#)
        case "/v1/critter?langs=eng": body = Self.creatures
        case "/v1/neighbor?langs=eng": body = Self.neighbors
        case "/v1/crop?langs=eng": body = Self.crops
        case "/v1/search-index?lang=eng&langs=eng": body = Self.index
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class CatchAndGiveTests: XCTestCase {
    func testNowUsesTheServerHourAndSaysWhenCreaturesChange() throws {
        let europe = PlanetReading.Role(uid: "7", server: "os_euro")
        func ask(_ instant: String, _ more: [String: Value] = [:], role: PlanetReading.Role?) throws -> CatchGuide.Question {
            try CatchAndGiveLookup.question(["planet_hour": .string("now")].merging(more) { _, new in new }, role: role,
                                            at: XCTUnwrap(PlanetReading.instant(instant)))
        }
        let day = try ask("2026-12-27T11:15:00Z", role: europe)
        XCTAssertEqual(day.hour, 12)
        XCTAssertEqual(day.clock?.line(copy: .tool), "It’s 12:15 on the Europe server. The creatures change at 18:00.")
        let night = try ask("2026-12-27T23:15:00Z", role: europe)
        XCTAssertEqual(night.hour, 0)
        XCTAssertEqual(night.clock?.holdsUntil, PlanetReading.instant("2026-12-28T05:00:00Z"))
        let evening = try ask("2026-12-27T21:15:00Z", role: europe)
        XCTAssertEqual(evening.clock?.holdsUntil, PlanetReading.instant("2026-12-28T05:00:00Z"))
        let change = try ask("2026-12-27T17:59:30Z", role: europe)
        XCTAssertEqual(change.hour, 18)
        XCTAssertTrue(try XCTUnwrap(change.clock).line(copy: .tool).contains("change during this hour"))
        XCTAssertEqual(try ask("2026-12-27T11:15:00Z", ["game_server": .string("america")], role: nil).hour, 6)
        XCTAssertThrowsError(try ask("2026-12-27T11:15:00Z", role: nil))
        XCTAssertThrowsError(try ask("2026-12-27T11:15:00Z", ["game_server": .string("moon")], role: europe))
    }

    func testAListWithoutAnHourStaysWholeAndMarksWhatIsNotOut() throws {
        let table = try JSONDecoder().decode([CatalogueValue].self, from: Data(#"""
            [{"kind":"critter","id":"critter.1","category":"fish","name":{"eng":"Day Dace"},"spawn":[{"hours":[[6,18]]}]},
             {"kind":"critter","id":"critter.2","category":"fish","name":{"eng":"Night Eel"},"spawn":[{"hours":[[18,6]]}]},
             {"kind":"critter","id":"critter.3","category":"fish","name":{"eng":"Any Minnow"},"spawn":[{}]}]
            """#.utf8))
        var question = CatchGuide.Question()
        func away() -> [String] {
            CatchGuide.answer(question, table: table, plan: nil, skipOnesIHave: false, limit: 20, offset: 0, notice: nil)
                .rows.filter { !$0.outNow }.map(\.name)
        }
        XCTAssertEqual(away(), [])
        question.clock = .init(.europe, at: try XCTUnwrap(PlanetReading.instant("2026-12-27T23:15:00Z")))
        XCTAssertEqual(away(), ["Day Dace"])
        question.clock = .init(.asia, at: try XCTUnwrap(PlanetReading.instant("2026-12-27T23:15:00Z")))
        XCTAssertEqual(away(), ["Night Eel"])
        question.hour = 22
        XCTAssertEqual(away(), [])
    }

    func testNowDoesNotAssumeSeasonOrTreatAnUnlistedHourAsConfirmed() async throws {
        let reader = reader()
        let date = try XCTUnwrap(PlanetReading.instant("2026-12-27T21:15:00Z"))
        let role = PlanetReading.Role(uid: "7", server: "os_euro")
        let report = try await CatchAndGiveLookup.catchReport(
            ["planet_hour": .string("now"), "habitat": .string("sea")],
            plan: nil, hasPlanet: true, reader: reader, sample: false, role: role, at: date)
        XCTAssertTrue(report.text.contains("22:15 on the Europe server"), report.text)
        XCTAssertTrue(report.text.contains("Your season is unknown."), report.text)
        XCTAssertTrue(report.text.contains("Your weather is unknown."), report.text)
        let table = try JSONDecoder().decode([CatalogueValue].self, from: Data(#"""
            [{"kind":"critter","id":"critter.1","category":"fish","name":{"eng":"Open-time fish"},
              "spawn":[{"biomes":[{"id":"planetoid.hexia"}]}]}]
            """#.utf8))
        var question = CatchGuide.Question(region: .hexia, hour: 22)
        question.clock = .init(.europe, at: date)
        let answer = CatchGuide.answer(question, table: table, plan: nil, skipOnesIHave: false, limit: 20, offset: 0, notice: nil)
        XCTAssertEqual(answer.rows.first?.fit, .open)
    }

    private let role = PlanetReading.Role(uid: "77", server: "fixture")

    override func setUp() {
        super.setUp()
        CatchCatalogue.reset()
    }

    private func reader() -> CatalogueReader {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CatchCatalogue.self]
        config.urlCache = nil
        return CatalogueReader(session: URLSession(configuration: config))
    }

    private func personal() async throws -> (LocalPlanetSession, LocalPlanetSession.Catalogue) {
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), gradeReader: reader())
        return (session, try await session.catalogue())
    }

    private func planet(_ readings: [PlanetReading] = [], journal: PlayGoalJournal = PlayGoalJournal(),
                        scope: PlayGoalScope? = nil) async throws -> (LocalPlanetSession, LocalPlanetSession.Catalogue) {
        let scope = scope ?? PlayGoalScope(journalID: UUID(), role: role)
        let session = try await LocalPlanetSession.open(in: scope, readings: readings, goals: journal, gradeReader: reader())
        return (session, try await session.catalogue())
    }

    /// Seed saved marks directly. The phone's sighting and gallery tools read the creature table with a strict schema,
    /// which the fixture's unreadable Odd Carp window deliberately breaks.
    private func markedJournal(_ scope: PlayGoalScope) async throws -> PlayGoalJournal {
        let journal = PlayGoalJournal()
        _ = try await journal.recordCollection("Frost Trout", category: .creatures, state: .discovered, replacing: nil, in: scope)
        _ = try await journal.recordCollection("winter eel", category: .creatures, state: .wanted, replacing: nil, in: scope)
        _ = try await journal.recordCollection("Unlisted Fin", category: .creatures, state: .wanted, replacing: nil, in: scope)
        let minnow = try JSONDecoder().decode(CreatureGuide.Creature.self, from: Data(#"{"id":"critter.3","name":{"eng":"River Minnow"}}"#.utf8))
        _ = try await journal.recordMuseumDonations([MuseumDonation(role: role, creature: minnow, mark: .donated, source: .screenshot,
                                                                    at: .now.addingTimeInterval(-3_600))], in: scope)
        return journal
    }

    private func names(_ text: String, among names: [String]) -> [String] {
        names.compactMap { name in text.range(of: "\n" + name + " · ").map { (name, $0.lowerBound) } }
            .sorted { $0.1 < $1.1 }.map(\.0)
    }

    private let fish = ["Frost Trout", "Winter Eel", "River Minnow", "Summer Carp", "Snow Beetle", "Tide Crab", "Odd Carp"]

    // MARK: What can I catch?

    func testHomeUsesOnlyVisibleReadingsAndKeepsAReportedGalaxyAcrossQuestions() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let card = PlanetReading(role: role, source: "Fixture", observedAt: .now.addingTimeInterval(-3600),
                                 counters: [:], galaxyName: "禾夏")
        let ask = #"{"kind":"fish","season":"winter"}"#
        let (device, tools) = try await planet([card], journal: journal, scope: scope)
        let answer = try await tools.perform("find_what_to_catch", argumentsJSON: ask)
        XCTAssertTrue(answer.contains("Hexia · latest reading"), answer)
        XCTAssertTrue(answer.contains("River Minnow · fish"), answer)
        XCTAssertFalse(answer.contains("Frost Trout · fish"), answer)
        XCTAssertTrue(answer.contains("friends’ planets"), answer)
        let cloud = try await LocalPlanetSession.open(in: scope, readings: [card.withoutProfileNames],
                                                      goals: journal, gradeReader: reader(), deviceMoveIn: false)
        let cloudTools = try await cloud.catalogue()
        let redacted = try await cloudTools.perform("find_what_to_catch", argumentsJSON: ask)
        XCTAssertTrue(redacted.contains("Galaxy unknown"), redacted)
        XCTAssertTrue(redacted.contains("Frost Trout · fish"), redacted)
        XCTAssertFalse(redacted.contains("latest reading"), redacted)
        _ = try await tools.perform("record_move_in_progress", argumentsJSON: #"{"galaxy":"Taffeh"}"#)
        let saved = try await cloudTools.perform("find_what_to_catch", argumentsJSON: ask)
        XCTAssertTrue(saved.contains("Taffeh · saved from you"), saved)
        let visit = try await tools.perform("find_what_to_catch", argumentsJSON: #"{"region":"starsea","season":"winter"}"#)
        XCTAssertTrue(visit.contains("Tide Crab"), visit)
        XCTAssertFalse(visit.contains("saved from you"), visit)
        let unknown = PlanetReading(role: role, source: "Fixture", observedAt: .now, counters: [:], galaxyName: "Hexia Garden")
        XCTAssertNil(HomeGalaxy(readings: [card, unknown]).region)
        await cloud.close()
        await device.close()
    }

    func testOddRowAndUnreadableWindowKeepTheCreatureDirectoryUsable() async throws {
        let directory = try await CreatureGuide.loadDirectory(using: reader())
        XCTAssertEqual(directory.creatures.count, 7)
        let odd = try XCTUnwrap(directory.creatures.first { $0.title == "Odd Carp" })
        XCTAssertEqual(odd.fit(.init(season: .winter)), .unknown)
        let trout = try XCTUnwrap(directory.creatures.first { $0.title == "Frost Trout" })
        XCTAssertEqual(trout.fit(.init(season: .winter)), .possible)
        XCTAssertEqual(trout.exhibit("eng"), "Fixture Gallery")
    }

    func testBestPaidFishKeepUnconfirmedWindowsLastAndSortBeforePaging() async throws {
        let (session, tools) = try await personal()
        let answer = try await tools.perform("find_what_to_catch", argumentsJSON:
            #"{"kind":"fish","planet_hour":"tonight","season":"winter","best_paid_first":true,"limit":2}"#)
        XCTAssertEqual(names(answer, among: fish), ["River Minnow", "Winter Eel"], answer)
        XCTAssertTrue(answer.contains("Sell price by stars"), answer)
        let next = try await tools.perform("find_what_to_catch", argumentsJSON:
            #"{"kind":"fish","planet_hour":"tonight","season":"winter","best_paid_first":true,"offset":2}"#)
        XCTAssertEqual(names(next, among: fish), ["Frost Trout", "Odd Carp"], next)
        XCTAssertTrue(next.contains("unconfirmed"), next)
        XCTAssertFalse(next.contains(CatchCatalogue.secret), next)
        await session.close()
    }

    func testOneSpotUsesTheCalendarAndKeepsUnknownsApart() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = try await markedJournal(scope)
        let trout = try JSONDecoder().decode(CreatureGuide.Creature.self,
            from: Data(#"{"id":"critter.1","name":{"eng":"Frost Trout"}}"#.utf8))
        _ = try await journal.recordMuseumDonations([MuseumDonation(role: role, creature: trout, mark: .notDonated,
            source: .screenshot, at: .now)], in: scope)
        let (session, tools) = try await planet(journal: journal, scope: scope)
        let answer = try await tools.perform("find_what_to_catch", argumentsJSON:
            #"{"kind":"fish","same_spot":true,"planet_hour":"tonight","language":"deu"}"#)
        XCTAssertTrue(answer.contains("Assumed winter"), answer)
        XCTAssertTrue(answer.contains("Sea · Taffeh · Winter · Rain · 21:00–2:00 · 2 needed · 0 unknown"), answer)
        XCTAssertTrue(answer.contains("Frostforelle") && answer.contains("Winter Eel"), answer)
        XCTAssertTrue(answer.contains("leaves when weather/hours/season changes"), answer)
        XCTAssertTrue(answer.contains("Check only · 0 needed · 2 unknown"), answer)
        XCTAssertFalse(answer.contains("River Minnow"), answer)
        XCTAssertTrue(tools.selectionIndex.contains("find_what_to_catch · Missing fish together"))
        XCTAssertEqual(CatchCatalogue.requests, ["/v1/datasets/calendar?langs=eng", "/v1/critter?langs=deu,eng"])
        await session.close()

        let (guides, publicTools) = try await personal()
        let year = try await publicTools.perform("find_what_to_catch", argumentsJSON:
            #"{"kind":"fish","same_spot":true,"season":"year","language":"deu"}"#)
        XCTAssertTrue(year.contains("Whole year") && year.contains("Frostforelle"), year)
        // An unlisted condition is no limit, and weather is an extra when something appears in any weather.
        XCTAssertTrue(year.contains("Tieflandsee · Hexia or Taffeh") && year.contains("Any weather · all day · 0 needed · 1 unknown"), year)
        XCTAssertTrue(year.contains("Also in rain · Drizzle"), year)
        XCTAssertTrue(year.contains("Only on Starsea islets · 0 needed · 1 unknown · Faraway"), year)
        XCTAssertEqual(CatchCatalogue.requests.filter { $0.contains("calendar") }.count, 1)
        await guides.close()
    }

    func testWhatLeavesWithTheSeasonStartsWithWeatherBoundCatches() async throws {
        let (session, tools) = try await personal()
        let answer = try await tools.perform("find_what_to_catch", argumentsJSON: #"{"season":"winter","gone_next_season":true}"#)
        XCTAssertEqual(names(answer, among: fish), ["Snow Beetle", "Tide Crab", "Frost Trout"], answer)
        XCTAssertTrue(answer.contains("What can I catch · Winter · Gone after this season"), answer)
        XCTAssertTrue(answer.contains("Matching 3"), answer)
        await session.close()
    }

    func testWinterFishShowWhereAndWhatOnlyComesInWinter() async throws {
        let (session, tools) = try await personal()
        let answer = try await tools.perform("find_what_to_catch", argumentsJSON: #"{"kind":"fish","season":"winter"}"#)
        XCTAssertEqual(names(answer, among: fish), ["Frost Trout", "Winter Eel", "River Minnow", "Odd Carp"], answer)
        XCTAssertTrue(answer.contains("Frost Trout · fish · Inland river · listed · only in the asked season\nSell price by stars · 1 star 20, 2 stars 30\nListed window · Taffeh · Winter"), answer)
        XCTAssertTrue(answer.contains("Winter Eel · fish · Sea · listed\nSell price by stars · 1 star 20, 2 stars 30\nListed window · Hexia, Taffeh · Winter, Spring · 20:00–24:00"), answer)
        XCTAssertTrue(answer.contains("River Minnow · fish · Inland river · open"), answer)
        XCTAssertTrue(answer.contains("Odd Carp · fish · Sea · unconfirmed (season)"), answer)
        XCTAssertTrue(answer.contains("Shadow size · Medium · Islets · Fixture Islet · Exhibit · Fixture Gallery"), answer)
        XCTAssertTrue(answer.contains("Matching 4 · fish 4 · listed 2 · open 1 · unconfirmed 1 · only in the asked season 1"), answer)
        XCTAssertFalse(answer.contains("you:"), answer)
        XCTAssertTrue(answer.contains("Without a planet nothing is known"), answer)
        let hiding = try await tools.perform("find_what_to_catch", argumentsJSON: #"{"kind":"fish","skip_ones_i_have":true}"#)
        XCTAssertTrue(hiding.contains("Open a planet to hide what the player already has. Nothing was hidden."), hiding)
        await session.close()
    }

    func testHourWeatherRegionAndKindNarrowTheList() async throws {
        let (session, tools) = try await personal()
        let night = try await tools.perform("find_what_to_catch", argumentsJSON: #"{"season":"winter","planet_hour":22,"region":"hexia"}"#)
        XCTAssertEqual(names(night, among: fish), ["Snow Beetle", "Winter Eel", "River Minnow", "Odd Carp"], night)
        let tonight = try await tools.perform("find_what_to_catch", argumentsJSON: #"{"season":"winter","planet_hour":"tonight","region":"hexia"}"#)
        XCTAssertEqual(tonight, night)
        XCTAssertTrue(tonight.contains("Winter Eel · fish · Sea · listed · only at the asked time"), tonight)
        let late = try await tools.perform("find_what_to_catch", argumentsJSON: #"{"kind":"fish","season":"winter","planet_hour":12}"#)
        let day = try await tools.perform("find_what_to_catch", argumentsJSON: #"{"kind":"fish","season":"winter","planet_hour":"by day"}"#)
        XCTAssertEqual(day, late)
        XCTAssertEqual(names(late, among: fish), ["Frost Trout", "River Minnow", "Odd Carp"], late)
        let snowing = try await tools.perform("find_what_to_catch", argumentsJSON: #"{"kind":"insects","weather":"snow"}"#)
        XCTAssertEqual(names(snowing, among: fish), ["Snow Beetle"], snowing)
        XCTAssertTrue(snowing.contains("only in the asked weather 1"), snowing)
        let shore = try await tools.perform("find_what_to_catch", argumentsJSON: #"{"kind":"shore","weather":"dry"}"#)
        XCTAssertEqual(names(shore, among: fish), [], shore)
        XCTAssertTrue(shore.contains("Nothing listed matches."), shore)
        let river = try await tools.perform("find_what_to_catch", argumentsJSON: #"{"habitat":"river","season":"summer"}"#)
        XCTAssertEqual(names(river, among: fish).first, "Summer Carp", river)
        for invalid in [#"{"kind":"whales"}"#, #"{"planet_hour":24}"#, #"{"shadow_size":"Small"}"#, #"{"biome":"planetoid.tafa"}"#] {
            do {
                _ = try await tools.perform("find_what_to_catch", argumentsJSON: invalid)
                XCTFail("Accepted \(invalid)")
            } catch {}
        }
        await session.close()
    }

    func testAPlanetTellsWhatIsTheirsFromWhatIsNewAndLeavesTheRestUnknown() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let (session, tools) = try await planet(journal: try await markedJournal(scope), scope: scope)
        let reply = try await tools.reply("find_what_to_catch", argumentsJSON: #"{"kind":"fish","season":"winter"}"#)
        let answer = reply.text
        let card = try XCTUnwrap(reply.cards.first)
        XCTAssertEqual(card.kind, .catchNow)
        XCTAssertEqual(card.sections.map { Set($0.rows.map(\.title)) }, [["Winter Eel"], ["Odd Carp"], ["Frost Trout", "River Minnow"]])
        XCTAssertEqual(card.sections.map { Set($0.rows.map(\.mark)) }, [[.short], [.check], [.ready]])
        XCTAssertEqual(card.actions, [.openCatchGuide])
        XCTAssertFalse(answer.contains("Already discovered or donated"))
        XCTAssertTrue(answer.contains("Winter Eel · fish · Sea · listed · you: new to you"), answer)
        XCTAssertTrue(answer.contains("Frost Trout · fish · Inland river · listed · only in the asked season · you: discovered"), answer)
        XCTAssertTrue(answer.contains("River Minnow · fish · Inland river · open · you: donated"), answer)
        XCTAssertTrue(answer.contains("Odd Carp · fish · Sea · unconfirmed (season) · you: unknown"), answer)
        XCTAssertEqual(Array(names(answer, among: fish).prefix(2)), ["Winter Eel", "Frost Trout"], answer)
        XCTAssertTrue(answer.contains("On this planet · new to you 1 · unknown 1 · discovered 1 · donated 1"), answer)
        XCTAssertTrue(answer.contains("Creature notes the catalogue cannot name · 1"), answer)
        let fresh = try await tools.perform("find_what_to_catch", argumentsJSON: #"{"kind":"fish","season":"winter","skip_ones_i_have":true}"#)
        XCTAssertEqual(names(fresh, among: fish), ["Winter Eel", "Odd Carp"], fresh)
        XCTAssertTrue(fresh.contains("Hidden what you already discovered or donated · 2 left"), fresh)
        await session.close()

        let (other, otherTools) = try await planet()
        let elsewhere = try await otherTools.perform("find_what_to_catch", argumentsJSON: #"{"kind":"fish","season":"year"}"#)
        XCTAssertTrue(elsewhere.contains("On this planet · unknown 5"), elsewhere)
        await other.close()
    }

    func testRainWithoutWantedCreaturesUsesOnlyTheReportedConditions() async throws {
        let (session, tools) = try await planet()
        let rain = try await tools.perform("plan_creature_outing", argumentsJSON: #"{"weather":"rain"}"#)
        XCTAssertTrue(rain.contains("Tide Crab") && rain.contains("Rain"), rain)
        XCTAssertFalse(rain.contains("Snow Beetle"), rain)
        let summer = try await tools.perform("find_what_to_catch", argumentsJSON: #"{"weather":"rain","season":"summer"}"#)
        XCTAssertFalse(summer.contains("Tide Crab"), summer)
        XCTAssertTrue(summer.contains("Summer Carp"), summer)
        XCTAssertTrue(CatchCatalogue.requests.allSatisfy { $0 == "/v1/critter?langs=eng" })
        await session.close()
    }

    func testNothingPrivateReachesTheSourceAndNoAnswerIsGivenAway() async throws {
        let (session, tools) = try await planet()
        _ = try await tools.perform("record_collection_entry", argumentsJSON:
            #"{"category":"creatures","state":"wanted","name":"Private Nickname","note":"PRIVATE-CLUE river small rain"}"#)
        CatchCatalogue.reset()
        let answer = try await tools.perform("find_what_to_catch", argumentsJSON: #"{"season":"winter"}"#)
        XCTAssertEqual(CatchCatalogue.requests, ["/v1/critter?langs=eng"])
        for hidden in ["Private Nickname", "PRIVATE-CLUE", CatchCatalogue.secret, "description"] {
            XCTAssertFalse(answer.contains(hidden), hidden)
        }
        XCTAssertTrue(answer.contains("narrow_creature_sighting"), answer)
        await session.close()
    }

    func testASightingIsNotACatchQuestion() async throws {
        let (session, tools) = try await personal()
        let catching = CatchAndGiveLookup.catchTool
        guard case .object(let schema) = catching.inputSchema, case .object(let properties) = schema["properties"] else {
            return XCTFail("No catch schema")
        }
        XCTAssertTrue(Set(properties.keys).isDisjoint(with: ["shadow_size", "query", "reveal_names", "biome"]))
        XCTAssertTrue(catching.description?.contains("narrow_creature_sighting") == true)
        XCTAssertTrue(tools.contains("narrow_creature_sighting"))
        await session.close()
    }

    func testNotesAreUnknownWhenTheCatalogueCannotNameACreature() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        _ = try await journal.recordCollection("Twin", category: .creatures, state: .discovered, replacing: nil, in: scope)
        let plan = try await journal.read(scope)
        let twins = #"[{"id":"critter.9","kind":"critter","name":{"eng":"Twin"},"category":"fish","habitat":"Sea","spawn":[]},"#
            + #"{"id":"critter.10","kind":"critter","name":{"eng":"Twin"},"category":"fish","habitat":"Sea","spawn":[]}]"#
        let table = try JSONDecoder().decode([CatalogueValue].self, from: Data(twins.utf8))
        let answer = CatchGuide.answer(.init(), table: table, plan: plan, skipOnesIHave: false, limit: 20, offset: 0, notice: nil)
        XCTAssertEqual(answer.unmatchedNotes, 1)
        XCTAssertEqual(Set(answer.rows.compactMap(\.status)), [.unknown])
    }

    // MARK: Who would like this?

    private func roster(_ names: [(String, Int)]) -> PlanetReading {
        PlanetReading(role: role, source: "Fixture Planet Card", observedAt: .now.addingTimeInterval(-86_400), counters: [:],
                      roster: .init(names: names.map(\.0), unnamedCount: 0,
                                    favorLevels: Dictionary(uniqueKeysWithValues: names.map { (ReportedVisit.nameKey($0.0), $0.1) })))
    }

    func testCatchAndGiveUsesPrivateReportsBeforePaging() async throws {
        let neighbors = #"""
        [{"id":"neighbor.1","kind":"neighbor","name":{"eng":"Aster","deu":"Astra"},"lovedGifts":[{"id":"critter.5"}]},
         {"id":"neighbor.2","kind":"neighbor","name":{"eng":"Brook"},"likedTags":{"value":["creature:beetle"]}},
         {"id":"neighbor.3","kind":"neighbor","name":{"eng":"Cove"},"likedTags":{"value":["creature:aquatic-creature"]}}]
        """#
        let creatures = CatchCatalogue.creatures.replacingOccurrences(of: #""eng":"Snow Beetle""#, with: #""eng":"Snow Beetle","deu":"Schneekäfer""#)
        let reader = CatalogueReader(sampleTables: ["critter": Data(creatures.utf8), "neighbor": Data(neighbors.utf8)])
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let now = Date.now
        try await journal.recordGift(.init(name: "Cove", gift: "A gift", timing: .instant(now.addingTimeInterval(-3600))), in: scope)
        let session = try await LocalPlanetSession.open(in: scope, readings: [roster([("Astra", 4), ("Cove", 2)])],
                                                        goals: journal, gradeReader: reader, displayAdviceCards: true)
        let questions = try await session.questions()
        XCTAssertTrue(questions.contains { $0.id == "plan_catch_and_give" })
        let direct = try await session.reply("plan_catch_and_give")
        XCTAssertTrue(direct.displayText.contains("22:00"), direct.displayText)
        XCTAssertEqual(direct.displayCards.first?.kind, .catchNow)
        let tools = try await session.catalogue()
        let reset = now.addingTimeInterval(6 * 3600).ISO8601Format()
        let first = try await tools.reply("plan_catch_and_give", argumentsJSON:
            #"{"season":"winter","region":"hexia","language":"deu","limit":1,"clock":{"next_reset_at":"\#(reset)"}}"#)
        XCTAssertEqual(first.displayCards.first?.kind, .catchNow)
        XCTAssertEqual(first.displayCards.first?.sections.first?.rows.first?.title, "Schneekäfer")
        XCTAssertEqual(first.nextOffset, 1)
        XCTAssertTrue(first.text.contains("Astra · loved"), first.text)
        XCTAssertTrue(first.text.contains("Exact gift listing · loved"), first.text)
        XCTAssertTrue(first.text.contains("Brook · liked"), first.text)
        XCTAssertTrue(first.text.contains("Liked trait · beetle"), first.text)
        XCTAssertFalse(first.displayText.contains("Next offset"), first.displayText)
        let second = try await tools.reply("plan_catch_and_give", argumentsJSON:
            #"{"season":"winter","region":"hexia","language":"eng","limit":1,"offset":1,"clock":{"next_reset_at":"\#(reset)"}}"#)
        XCTAssertTrue(second.text.contains("gift already reported this game day"), second.text)
        XCTAssertFalse(second.displayText.contains("critter."), second.displayText)
        await session.close()
    }

    func testCatchAndGiveKeepsCatchWindowsWhenGiftPreferencesAreUnavailable() async throws {
        let reader = CatalogueReader(sampleTables: ["critter": Data(CatchCatalogue.creatures.utf8)])
        let session = try await LocalPlanetSession.openGuides(gradeReader: reader)
        let tools = try await session.catalogue()
        let report = try await tools.reply("plan_catch_and_give", argumentsJSON: #"{"season":"winter","region":"hexia"}"#)
        XCTAssertTrue(report.text.contains("Winter Eel"), report.text)
        XCTAssertTrue(report.text.contains("Couldn’t open public gift preferences"), report.text)
        await session.close()
    }

    func testFrenchCatchesAndGiftNamesStayOnDevice() async throws {
        let (session, tools) = try await personal()
        let catches = try await tools.perform("find_what_to_catch", argumentsJSON: #"{"language":"fra","kind":"fish"}"#)
        XCTAssertTrue(catches.contains("Truite givrée") && catches.contains("Winter Eel"), catches)
        for name in ["Baie bleue", "Sample Berry"] {
            let gift = try await tools.perform("find_who_likes_item", argumentsJSON: #"{"language":"fra","item":"\#(name)"}"#)
            XCTAssertTrue(gift.contains("Baie bleue [crop.10]") && gift.contains("Astre · loved"), gift)
        }
        XCTAssertFalse(CatchCatalogue.requests.contains { $0.contains("Baie") || $0.contains("Sample") })
        await session.close()
    }

    func testAnItemShowsWhoLovesLikesOrDislikesItAndWhy() async throws {
        let (session, tools) = try await personal()
        let answer = try await tools.perform("find_who_likes_item", argumentsJSON: #"{"item":"sample berries"}"#)
        XCTAssertTrue(answer.hasPrefix("Who would like Sample Berry [crop.10] · crop"), answer)
        XCTAssertEqual(names(answer, among: ["Aster", "Brook", "Cove", "Dawn", "Elm"]), ["Aster", "Brook", "Cove"], answer)
        XCTAssertTrue(answer.contains("Aster · loved\n  Exact gift listing · loved\n  Liked trait · red · item counts as Red Fruit"), answer)
        XCTAssertTrue(answer.contains("Brook · mixed\n  Liked trait · berry · item counts as Berry\n  Disliked trait · red · item counts as Red Fruit"), answer)
        XCTAssertTrue(answer.contains("Cove · disliked\n  Exact gift listing · disliked"), answer)
        XCTAssertTrue(answer.contains("No listed reaction · Elm"), answer)
        XCTAssertTrue(answer.contains("No gift preferences published · Dawn"), answer)
        XCTAssertFalse(answer.contains("Fern the shopkeeper"), answer)
        XCTAssertTrue(answer.contains("Traits compared · berry (counts as Berry), red (counts as Red Fruit), red fruit (counts as Red Fruit), fruit (counts as Fruit)"), answer)
        XCTAssertTrue(answer.contains("Open a planet to put its Neighbors first"), answer)
        XCTAssertFalse(answer.contains("On your planet"), answer)
        let page = try await GiftFinder.lookup("sample berries", using: reader(), planet: nil)
        XCTAssertEqual(page.text, answer)
        guard case .matches(let result) = page.outcome else { return XCTFail(page.text) }
        XCTAssertEqual(result.others.map(\.reaction), [.loved, .mixed, .disliked])
        XCTAssertEqual(result.others[1].reasons.map(\.basis), [.likedTrait, .dislikedTrait])
        XCTAssertEqual(result.noReaction, ["Elm"])
        XCTAssertEqual(result.noPreferences, ["Dawn"])
        await session.close()
    }

    func testGiftPageUsesTheCountedItemAndThePlanetsRosterLocally() async throws {
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let plan = try await journal.read(scope).forThisCheck(["crop.10": 3, "crop.11": 0])
        let card = roster([("Elm", 2), ("Cove", 7)])
        let planet = GiftFinder.Planet(card: card, plan: plan, giftCutoff: nil)
        XCTAssertEqual(planet.bag.map(\.item), ["crop.10"])
        let item = try XCTUnwrap(planet.bag.first)
        let page = try await GiftFinder.lookup(item.item, using: reader(), planet: planet)
        guard case .matches(let result) = page.outcome else { return XCTFail(page.text) }
        XCTAssertEqual(result.local.map(\.name), ["Cove", "Elm"])
        XCTAssertEqual(result.local.map(\.reaction), [.disliked, .unknown])
        XCTAssertEqual(result.local.map(\.favorLevel), [7, 2])
        XCTAssertEqual(result.others.map(\.name), ["Aster", "Brook"])
        XCTAssertTrue(result.noReaction.isEmpty)
        XCTAssertEqual(Set(CatchCatalogue.requests), ["/v1/neighbor?langs=eng", "/v1/crop?langs=eng"])
    }

    func testThePlanetsNeighborsComeFirstWithFavorAndTodaysReportedGifts() async throws {
        let (session, tools) = try await planet([roster([("Elm", 2), ("Cove", 7), ("Aster", 4), ("Visitor", 1)])])
        let now = Date.now
        _ = try await tools.perform("record_neighbor_gift", argumentsJSON:
            #"{"name":"Cove","gift":"crop.10","visited_at":"\#(now.addingTimeInterval(-3_600).ISO8601Format())"}"#)
        let clock = #"{"next_reset_at":"\#(now.addingTimeInterval(6 * 3_600).ISO8601Format())"}"#
        let answer = try await tools.perform("find_who_likes_item", argumentsJSON: #"{"item":"Sample Berry","clock":\#(clock)}"#)
        let here = try XCTUnwrap(answer.range(of: "On your planet"))
        let others = try XCTUnwrap(answer.range(of: "Other Neighbors"))
        let planetPart = String(answer[here.lowerBound..<others.lowerBound])
        XCTAssertEqual(names(planetPart, among: ["Aster", "Cove", "Elm"]), ["Aster", "Cove", "Elm"], answer)
        XCTAssertTrue(planetPart.contains("Aster · loved · Card favor 4 · no gift reported this game day"), answer)
        XCTAssertTrue(planetPart.contains("Cove · disliked · Card favor 7 · gift already reported this game day"), answer)
        XCTAssertTrue(planetPart.contains("Elm · unknown · Card favor 2 · no gift reported this game day · no listed reaction to this item"), answer)
        XCTAssertTrue(planetPart.contains("Roster names the catalogue could not match · Visitor"), answer)
        XCTAssertEqual(names(String(answer[others.lowerBound...]), among: ["Aster", "Brook", "Cove"]), ["Brook"], answer)
        XCTAssertTrue(answer.hasPrefix("Game day started"), answer)

        let unclocked = try await tools.perform("find_who_likes_item", argumentsJSON: #"{"item":"Sample Berry"}"#)
        XCTAssertFalse(unclocked.contains("reported this game day"), unclocked)
        XCTAssertTrue(unclocked.contains("Give the game server or the next reset in clock"), unclocked)
        await session.close()
    }

    func testAPlanetWithoutARosterStillAnswersAndSaysWhatIsMissing() async throws {
        let (session, tools) = try await planet()
        let answer = try await tools.perform("find_who_likes_item", argumentsJSON: #"{"item":"Sample Berry"}"#)
        XCTAssertTrue(answer.contains("No dated roster is saved for this planet."), answer)
        XCTAssertEqual(names(answer, among: ["Aster", "Brook", "Cove"]), ["Aster", "Brook", "Cove"], answer)
        await session.close()
    }

    func testThePlayersWordsAndRosterStayOffTheSource() async throws {
        let (session, tools) = try await planet([roster([("Aster", 3)])])
        _ = try await tools.perform("find_who_likes_item", argumentsJSON: #"{"item":"sample berries"}"#)
        let sent = CatchCatalogue.requests.joined(separator: "\n")
        for hidden in ["berries", "Aster", "aster", role.uid] { XCTAssertFalse(sent.contains(hidden), sent) }
        XCTAssertEqual(Set(CatchCatalogue.requests), ["/v1/neighbor?langs=eng", "/v1/search-index?lang=eng&langs=eng", "/v1/crop?langs=eng"])
        await session.close()
    }

    func testAnUnclearItemIsAskedAboutNotGuessed() async throws {
        let (session, tools) = try await personal()
        let unclear = try await tools.perform("find_who_likes_item", argumentsJSON: #"{"item":"berry"}"#)
        let page = try await GiftFinder.lookup("berry", using: reader(), planet: nil)
        XCTAssertEqual(page.text, unclear)
        guard case .choose(let choices) = page.outcome else { return XCTFail(page.text) }
        XCTAssertEqual(Set(choices.map(\.id)), ["crop.10", "crop.11"])
        XCTAssertTrue(unclear.hasPrefix("Which item do you mean?"), unclear)
        XCTAssertTrue(unclear.contains("catalogue ID crop.10") && unclear.contains("catalogue ID crop.11"), unclear)
        let gone = try await tools.perform("find_who_likes_item", argumentsJSON: #"{"item":"Unheard Gadget"}"#)
        XCTAssertTrue(gone.hasPrefix("No item in the public catalogue has that name."), gone)
        await session.close()
    }

    func testSingularFormsLabelsAndPublishedTraits() throws {
        XCTAssertEqual(GiftFinder.singularForms("strawberries").first, "strawberry")
        XCTAssertTrue(GiftFinder.singularForms("tomatoes").contains("tomato"))
        XCTAssertEqual(GiftFinder.label("ingredient:contains-fruit"), "contains fruit")
        func tags(_ json: String) throws -> Set<String> {
            Set(GiftFinder.itemTags(try JSONDecoder().decode(CatalogueValue.self, from: Data(json.utf8))).map(\.tag))
        }
        XCTAssertEqual(try tags(#"{"id":"furniture.1","kind":"furniture","colors":{"value":["color:red","color:white"]},"materials":{"value":["material:wood"]},"subType":{"value":"furniture:seating"},"leafType":{"value":"furniture:desk"}}"#),
                       ["color:red", "color:white", "material:wood", "furniture:seating", "furniture:desk"])
        XCTAssertEqual(try tags(#"{"id":"recipe.1","kind":"recipe","extra":[{"label":{"eng":"Dish type"},"value":{"eng":"Grilled Dish · Simple"}},{"label":{"eng":"Ingredients"},"value":{"eng":"Fruit + Fish (Rare) + Tomato"}}]}"#),
                       ["dish:grilled-dish", "ingredient:contains-fruit", "ingredient:contains-tomato"])
        XCTAssertEqual(try tags(#"{"id":"recipe.2","kind":"recipe","extra":[{"label":{"eng":"Ingredients"},"value":{"eng":"Milk + Wheat + Strawberry"}}]}"#), [])
        XCTAssertEqual(try tags(#"{"id":"critter.1","kind":"critter","category":"fish"}"#), ["creature:aquatic-creature"])
        let combined = try JSONDecoder().decode(CatalogueValue.self, from: Data(
            #"{"countsAs":[{"key":"red-fruit","name":{"eng":"Red Fruit","deu":"Rotes Obst"}}]}"#.utf8))
        let traits = GiftFinder.itemTags(combined, language: "deu")
        XCTAssertEqual(traits.map(\.tag), ["color:red", "plant:red-fruit"])
        XCTAssertTrue(traits.allSatisfy { $0.via == "counts as Red Fruit" })
        XCTAssertTrue(traits.allSatisfy { $0.displayEvidence.contains("Rotes Obst") })
    }

    // MARK: Finding them from the player's words

    func testSproutIsPointedAtBothQuestionsInEverySession() async throws {
        let guides = try await LocalPlanetSession.openGuides(gradeReader: reader())
        let catalogue = try await guides.catalogue()
        for tool in ["find_what_to_catch", "find_who_likes_item", "narrow_creature_sighting"] {
            XCTAssertTrue(catalogue.contains(tool), tool)
        }
        let instructions = SproutVoice.gameplayInstructions(in: catalogue)
        XCTAssertTrue(instructions.contains("What can I fish in winter, and where?"), instructions)
        XCTAssertTrue(instructions.contains("same_spot true"), instructions)
        XCTAssertTrue(catalogue.index.contains("fehlenden Fische"))
        XCTAssertTrue(instructions.contains("Who should I give my strawberries to?"), instructions)
        XCTAssertTrue(catalogue.index.contains("Was kann ich nachts im Fluss angeln?"))
        XCTAssertTrue(catalogue.index.contains("Wem schenke ich diese Erdbeeren?"))
        for tool in [CatchAndGiveLookup.catchTool, CatchAndGiveLookup.giftTool] {
            XCTAssertEqual(tool.annotations.readOnlyHint, true, tool.name)
        }
        await guides.close()
    }
}
