import Foundation
@testable import PlanetCore
import PlanetTools
import XCTest

private final class InvitationCatalogue: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let body: String
        switch url.path {
        case "/v1/neighbor":
            body = #"""
            [
              {"role":"npc","id":"neighbor.9","name":"Shopkeeper"},
              {"role":"npc","id":"neighbor.10","name":"Glenn"},
              {"role":"neighbor","id":"neighbor.1","name":{"eng":"Vale","deu":"Tal"},"galaxy":{"value":"hexia"},
               "unlock":{"value":{"eng":"Meet at the dock."}},"extra":[{"label":"Voyage skills","value":"Fishing"}],
               "houseRequest":{"value":{"category":{"prepare":"Small table"},"buy":{"entity":{"id":"furniture.1"}}}}},
              {"role":"neighbor","id":"neighbor.2","name":{"eng":"Fern","jpn":"シダ"},"unlock":{"value":"PuffPost letter"}},
              {"role":"neighbor","id":"neighbor.3","name":"Heyu"}
            ]
            """#
        case "/v1/datasets/friendship":
            body = #"""
            {"sections":[
              {"id":"perks","rows":[{"neighbor":[{"ref":"neighbor.1"}],"level":4,"perk":"Concert","effect":"Sing together"}]},
              {"id":"favor-levels","rows":[
                {"level":1,"stage":{"eng":"Hello","deu":"Hallo"},"unlocks":{"eng":"Exchange Contacts","deu":"Kontakte"}},
                {"level":3,"stage":"Friend","unlocks":"Invite to Move In"},{"level":4,"unlocks":"Photo Together"}]},
              {"id":"co-build","rows":[{"neighbor":[{"ref":"neighbor.1"}],"step":1,"action":"Furnish","cost":[{"qty":2,"name":"Wood"}]}]}
            ]}
            """#
        case "/v1/datasets/bond-levels":
            body = #"""
            {"sections":[
              {"id":"bond-memos","rows":[
                {"neighbor":[{"ref":"neighbor.1"}],"level":3,"memo":"First song"},
                {"neighbor":[{"ref":"neighbor.1"}],"level":4,"memo":"Second song"},
                {"neighbor":[{"ref":"neighbor.2"}],"level":8,"memo":"Final song"}]},
              {"id":"bff-gifts","rows":[
                {"neighbor":[{"ref":"neighbor.1"}],"outfit":[{"ref":"clothing.1","name":"Blue Coat"}],
                 "recipe":[{"ref":"recipe.1","name":"Secret Recipe: Plum Tart"}]},
                {"neighbor":[{"ref":"neighbor.2"}],"outfit":[{"ref":"clothing.2","name":"Green Coat"}],
                 "recipe":[{"ref":"recipe.2","name":"Secret Recipe: Apple Tart"}]}]}]}
            """#
        case "/v1/datasets/shops":
            body = #"{"sections":[{"id":"glenn-home","rows":[{"item":[{"ref":"furniture.1","name":"Tea table"}],"price":120,"currency":"Dough"}]}]}"#
        default:
            body = ""
        }
        let allLanguages = "langs=" + CatalogueReader.languageCodes.joined(separator: ",")
        let allowed = !body.isEmpty && url.host == "api.miracleparade.com" &&
            ["langs=eng", "langs=deu,eng", allLanguages].contains(url.query ?? "") && request.httpBody == nil
        guard allowed else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class OfflineInvitation: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
}

final class MoveInTests: XCTestCase {
    private func reader(offline: Bool = false) -> CatalogueReader {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = offline ? [OfflineInvitation.self] : [InvitationCatalogue.self]
        return CatalogueReader(session: URLSession(configuration: config))
    }

    func testNextFavorLevelNamesItsUnlockAndKeepsTheStaffCaveat() async throws {
        let card = PlanetReading(role: .init(uid: "42", server: "fixture"), source: "Fixture",
                                 observedAt: Date(timeIntervalSince1970: 1_700_000_000), counters: [:],
                                 roster: .init(names: ["Vale", "Fern", "Glenn"], unnamedCount: 0,
                                               favorLevels: ["vale": 2, "fern": 0, "glenn": 3]))
        func ask(_ name: String?, _ language: String = "eng") async throws -> NeighborBonds.Answer {
            try await NeighborBonds.compare(neighbor: name, language: language, readings: [card], plan: nil, reader: reader())
        }
        let glenn = try await ask("Glenn").text
        for expected in ["Next favor 4 · Photo Together", "Planet staff may differ", "follows the favor level on the Card", "one gift a day"] {
            XCTAssertTrue(glenn.contains(expected), glenn)
        }
        XCTAssertFalse(glenn.contains("Check in game for unlocks"), glenn)
        let vale = try await ask("Vale").text
        XCTAssertTrue(vale.contains("Next favor 3 · Friend · Invite to Move In"), vale)
        XCTAssertTrue(vale.contains("Own perk at 4 · Concert · Sing together"), vale)
        XCTAssertFalse(vale.contains("Planet staff"), vale)
        let fern = try await ask("Fern", "deu").text
        XCTAssertTrue(fern.contains("Next favor 1 · Hallo · Kontakte"), fern)
        let everyone = try await ask(nil)
        XCTAssertTrue(everyone.text.contains("Next favor 4 · Photo Together"), everyone.text)
        XCTAssertFalse(everyone.text.contains("Next favor 3"), "A comparison of several Neighbors stays short. " + everyone.text)
    }

    func testBondQuestionsCompareTheRosterAndKeepLaterMemosHidden() async throws {
        let role = PlanetReading.Role(uid: "42", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let card = PlanetReading(role: role, source: "Fixture", observedAt: date, counters: [:],
                                 roster: .init(names: ["Vale", "Fern", "Glenn", "Unmatched"], unnamedCount: 1,
                                               favorLevels: ["vale": 8, "fern": 0]))
        try await journal.recordMoveIn(.init(neighbor: "Vale", bond: 2, observedAt: date), galaxy: nil, in: scope)
        _ = try await journal.setVisited(true, name: "Vale", in: scope, now: date)
        _ = try await journal.recordCollection("Blue Coat", category: .clothing, state: .discovered,
                                               replacing: nil, in: scope, catalogueID: "clothing.1")
        let session = try await LocalPlanetSession.open(in: scope, readings: [card], goals: journal, gradeReader: reader())
        let tools = try await session.catalogue()
        XCTAssertTrue(tools.selectionIndex.contains("plan_neighbor_bonds · Whose friendship"))
        XCTAssertTrue(SproutVoice.gameplayInstructions(in: tools, selected: ["plan_neighbor_bonds"]).contains("Glenn"))
        let answer = try await tools.perform("plan_neighbor_bonds", argumentsJSON:
            #"{"language":"deu","progress":[{"neighbor":"シダ","bond_level":7}]}"#)
        let comparison = try await NeighborBonds.compare(
            progress: [.init(neighbor: "シダ", bond: 7)], language: "deu", readings: [card],
            plan: journal.read(scope), reader: reader())
        XCTAssertEqual(comparison.visitOrder.map(\.name), ["Fern", "Tal", "Glenn"])
        XCTAssertTrue(comparison.visitOrder[0].details.contains { $0.contains("Final song") })
        XCTAssertTrue(comparison.visitOrder[1].details.contains { $0.contains("First song") })
        XCTAssertFalse(comparison.text.contains("Second song"))
        XCTAssertTrue(comparison.unmatched.first?.contains("Unmatched") == true)
        let withoutReport = try await NeighborBonds.compare(language: "deu", readings: [card],
            plan: journal.read(scope), reader: reader())
        XCTAssertNil(withoutReport.residents.first(where: { $0.name == "Fern" })?.bond)
        for expected in ["Fern · Fewest levels", "Tal · Favor 8 · Bond 2", "Fern · Favor 0 · Bond 7",
                         "First song", "Final song", "Blue Coat · Bond 8 · 6 levels left · owned",
                         "ownership unknown", "Glenn", "No rows listed", "Unmatched", "Miracle Parade"] {
            XCTAssertTrue(answer.contains(expected), answer)
        }
        XCTAssertFalse(answer.contains("Second song"), answer)
        let later = try await tools.perform("plan_neighbor_bonds", argumentsJSON: #"{"neighbor":"Tal","later_memos":true}"#)
        XCTAssertTrue(later.contains("Second song"), later)
        XCTAssertFalse(later.contains("Final song"), later)
        let target = try await tools.perform("plan_neighbor_bonds", argumentsJSON: #"{"reward":"Plum Tart"}"#)
        XCTAssertTrue(target.contains("Vale · Secret Recipe: Plum Tart"), target)
        XCTAssertTrue(target.contains("Fern · Favor 0 · Bond unknown"), target)
        let neglected = try await tools.perform("plan_neighbor_bonds", argumentsJSON: #"{"aim":"neglected"}"#)
        XCTAssertTrue(neglected.contains("Fern · No saved visit"), neglected)
        let publicSession = try await LocalPlanetSession.openGuides(gradeReader: reader())
        let publicTools = try await publicSession.catalogue()
        let glenn = try await publicTools.perform("plan_neighbor_bonds", argumentsJSON: #"{"neighbor":"Glenn"}"#)
        XCTAssertTrue(glenn.contains("No rows listed"), glenn)
        XCTAssertFalse(glenn.contains("First song"), glenn)
        let everyone = try await publicTools.perform("plan_neighbor_bonds", argumentsJSON: "{}")
        XCTAssertTrue(everyone.contains("Vale · Blue Coat · Secret Recipe: Plum Tart"), everyone)
        XCTAssertTrue(everyone.contains("Fern · Green Coat · Secret Recipe: Apple Tart"), everyone)
        XCTAssertFalse(everyone.contains("Glenn"), everyone)
        let told = try await publicTools.perform("plan_neighbor_bonds", argumentsJSON:
            #"{"progress":[{"neighbor":"Vale","bond_level":2},{"neighbor":"Fern","bond_level":7},{"neighbor":"Misspelled","bond_level":1}]}"#)
        for expected in ["Fern · Fewest levels", "Vale · Favor unknown · Bond 2", "Misspelled · No matching catalogue name"] {
            XCTAssertTrue(told.contains(expected), told)
        }
        XCTAssertFalse(told.contains("Glenn"), told)
        await publicSession.close()
        await session.close()
    }

    func testBondEightOffersAnOptionalFlowerMemoryWithoutClaimingFlowerState() async throws {
        let role = PlanetReading.Role(uid: "42", server: "fixture")
        let card = PlanetReading(role: role, source: "Fixture", observedAt: Date(timeIntervalSince1970: 1_700_000_000),
                                 counters: [:], roster: .init(names: ["Vale"], unnamedCount: 0, favorLevels: [:]))
        let english = try await NeighborBonds.compare(neighbor: "Vale", progress: [.init(neighbor: "Vale", bond: 8)],
            language: "eng", readings: [card], plan: nil, reader: reader()).text
        XCTAssertTrue(english.contains("Friendship Flower"), english)
        XCTAssertTrue(english.contains("does not track flower progress"), english)
        XCTAssertTrue(english.contains("set reminders"), english)
        XCTAssertTrue(english.contains("journal memory"), english)
        XCTAssertFalse(english.contains("days in a row"), english)

        let german = try await NeighborBonds.compare(neighbor: "Vale", progress: [.init(neighbor: "Vale", bond: 8)],
            language: "deu", readings: [card], plan: nil, reader: reader()).text
        XCTAssertTrue(german.contains("Freundschaftsblume"), german)
        XCTAssertTrue(german.contains("Tagebuch"), german)
        XCTAssertFalse(german.contains("days in a row"), german)
    }

    func testFreshPhoneAndWholePublicTables() async throws {
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(),
            gradeReader: reader(), displayAdviceCards: true)
        let tools = try await session.catalogue()
        let first = try await tools.perform("plan_neighbor_invitation", argumentsJSON: "{}")
        XCTAssertTrue(first.hasPrefix(MoveIn.warning))
        XCTAssertTrue(first.contains("Fern · Check PuffPost"), first)
        XCTAssertTrue(first.contains("Residency unknown"), first)
        XCTAssertFalse(first.contains("Shopkeeper"))
        XCTAssertTrue(first.contains("Vale [neighbor.1] · Bond unknown · Hexia · "), first)
        XCTAssertFalse(first.contains("Meet at the dock."), first)
        let vale = try await tools.perform("plan_neighbor_invitation", argumentsJSON: #"{"favorite":"Vale"}"#)
        XCTAssertTrue(vale.contains("Meet at the dock."), vale)
        let answer = try await tools.perform("plan_neighbor_invitation",
            argumentsJSON: #"{"language":"deu","perk":"concert","galaxy":"Hexia","progress":[{"neighbor":"Vale","bond_level":2}]}"#)
        for word in ["Tal · Matches", "Bond 4 · Concert", "First song", "2 × Wood", "120 Moneten", "Fishing", "1 more Bond level"] {
            XCTAssertTrue(answer.contains(word), answer)
        }
        let native = try await tools.reply("plan_neighbor_invitation", argumentsJSON: #"{"favorite":"Vale"}"#)
        XCTAssertEqual(native.text, vale)
        XCTAssertTrue(native.displayText.contains("Meet at the dock."), native.displayText)
        XCTAssertFalse(native.displayText.contains("neighbor.1"), native.displayText)
        XCTAssertFalse(native.displayText.contains("Use favorite"), native.displayText)
        await session.close()
    }

    func testCardVisitAndDatedSeasonalReportStaySeparate() async throws {
        let role = PlanetReading.Role(uid: "42", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let date = Snowfall.start.addingTimeInterval(3600)
        let card = PlanetReading(role: role, source: "Fixture", observedAt: date, counters: [:],
                                 roster: .init(names: ["Vale"], unnamedCount: 1, favorLevels: ["vale": 5]), galaxyName: "Hexia")
        let plan = try await journal.setVisited(true, name: "Vale", in: scope, now: date)
        let report = MoveInProgress(neighbor: "Heyu", bond: 2, encounters: 2, observedAt: date)
        let result = try await MoveIn.load(using: reader(), readings: [card], plan: plan, progress: [report], at: Snowfall.end)
        let resident = try XCTUnwrap(result.choice("Vale"))
        XCTAssertTrue(resident.seen)
        XCTAssertNil(resident.gap)
        XCTAssertTrue(resident.details.contains("Last visit"))
        XCTAssertTrue(result.roster.contains("Favor 5"))
        XCTAssertTrue(result.galaxy.contains(date.ISO8601Format()))
        let seasonal = try XCTUnwrap(result.choice("Heyu"))
        XCTAssertEqual(seasonal.gap, 1)
        XCTAssertTrue(seasonal.details.contains("before the season ended"))
        XCTAssertTrue(seasonal.details.contains("Not seen on this Card"))
    }

    func testPartialOfflineGuideKeepsItsOwnDate() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OfflineInvitation.self]
        let cache = URLCache(memoryCapacity: 1_000_000, diskCapacity: 0, directory: nil)
        config.urlCache = cache
        let url = GiftFinder.neighborSource
        let headers = ["Cache-Control": "public, max-age=60", "Date": "Mon, 02 Mar 2026 10:00:00 GMT"]
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers))
        let data = Data(#"[{"role":"neighbor","id":"neighbor.1","name":"Vale","unlock":{"value":"Meet at the dock."}}]"#.utf8)
        cache.storeCachedResponse(CachedURLResponse(response: response, data: data), for: URLRequest(url: url))
        let reader = CatalogueReader(session: URLSession(configuration: config))
        let result = try await MoveIn.load(using: reader, readings: [], plan: PlayGoals())
        XCTAssertTrue(result.sources.contains("Saved reference · 2026-03-02T10:00:00Z"))
        XCTAssertTrue(result.sources.contains("Unavailable · https://api.miracleparade.com/v1/datasets/friendship"))
        let choice = try XCTUnwrap(result.choice("Vale"))
        XCTAssertTrue(choice.details.contains("Meet at the dock."))
        XCTAssertTrue(choice.details.contains("Perks and skills unknown."))
        XCTAssertNil(choice.gap)
    }

    func testRememberBondThroughSproutAndMoveBetweenPlans() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "7", server: "fixture"))
        let source = PlayGoalJournal()
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: source, gradeReader: reader())
        let tools = try await session.catalogue()
        let id = UUID()
        let record = #"{"neighbor":"Maple","bond_level":4,"source":"screenshot","observed_at":"2026-03-07T08:00:00Z"}"#
        _ = try await tools.perform("record_neighbor_bond", argumentsJSON:
            #"{"report_id":"\#(id)","report":\#(record)}"#)
        let answer = try await tools.perform("plan_neighbor_bonds", argumentsJSON: #"{}"#)
        XCTAssertTrue(answer.contains("Maple"), answer)
        XCTAssertTrue(answer.contains("Bond 4"), answer)
        let correction = record.replacingOccurrences(of: #""bond_level":4"#, with: #""bond_level":3"#)
        _ = try await tools.perform("record_neighbor_bond", argumentsJSON:
            #"{"report_id":"\#(id)","report":\#(correction),"replacing":\#(record)}"#)

        let portable = try await source.exportPortablePlayer(in: scope)
        XCTAssertTrue(String(decoding: portable.data, as: UTF8.self).contains("petit-player-v33"))
        let destination = PlayGoalJournal()
        let preview = try await destination.previewPortablePlayer(portable.data, in: scope)
        let transferred = try await destination.restore(preview.plan)
        XCTAssertEqual(transferred.bondReports.first?.bondLevel, 3)
        XCTAssertEqual(transferred.bondReports.first?.source, .screenshot)
        XCTAssertEqual(transferred.bondReports.first?.id, id)

        let native = try await source.exportPlan(in: scope)
        XCTAssertTrue(String(decoding: native, as: UTF8.self).contains("petit-play-plan-v10"))
        let nativePreview = try await destination.previewPlan(native, in: scope)
        XCTAssertEqual(nativePreview.incoming.bondReports, transferred.bondReports)
        _ = try await tools.perform("forget_neighbor_bond", argumentsJSON: #"{"report_id":"\#(id)"}"#)
        let remaining = try await source.read(scope)
        XCTAssertTrue(remaining.bondReports.isEmpty)
        let compatible = try await source.exportPlan(in: scope)
        XCTAssertFalse(String(decoding: compatible, as: UTF8.self).contains("petit-play-plan-v10"))
        await session.close()
    }

    func testSaveReopenAndCheckOfflineWithoutDisclosingChoiceToCloud() async throws {
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope.personal
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, gradeReader: reader())
        let tools = try await session.catalogue()
        let save = #"{"neighbor_id":"neighbor.1"}"#
        _ = try await tools.perform("save_move_in_goal", argumentsJSON: save)
        _ = try await tools.perform("save_move_in_goal", argumentsJSON: save)
        _ = try await tools.perform("record_move_in_progress", argumentsJSON: #"{"neighbor":"Vale","bond_level":2,"galaxy":"Hexia"}"#)
        let data = try await journal.exportPlan(in: scope)
        let restored = PlayGoalJournal()
        let preview = try await restored.previewPlan(data, in: scope)
        let plan = try await restored.restore(preview)
        XCTAssertEqual(plan.goals.count, 1)
        let goal = try XCTUnwrap(plan.goals.first)
        let reply = try await tools.perform("plan_neighbor_invitation", argumentsJSON: #"{"goal_id":"\#(goal.id.uuidString)"}"#)
        XCTAssertTrue(reply.contains("1 more Bond level"), reply)
        let offline = try await MoveIn.load(using: reader(offline: true), readings: [], plan: plan)
        let fallback = offline.report(goalID: goal.id)
        XCTAssertTrue(fallback.hasPrefix(MoveIn.warning))
        XCTAssertTrue(fallback.contains("Vale"))
        XCTAssertTrue(fallback.contains("1 more Bond level"))
        XCTAssertTrue(fallback.contains("Hexia"))
        let cloud = try await LocalPlanetSession.open(in: scope, readings: [], goals: restored, deviceMoveIn: false)
        let external = try await cloud.catalogue()
        XCTAssertFalse(external.contains("plan_neighbor_invitation"))
        XCTAssertFalse(external.contains("record_move_in_progress"))
        XCTAssertFalse(external.contains("save_move_in_goal"))
        let list = try await external.perform("list_play_goals", argumentsJSON: "{}")
        XCTAssertFalse(list.contains("Vale"))
        await cloud.close()
        await session.close()
    }
}
