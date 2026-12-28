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
              {"role":"neighbor","id":"neighbor.1","name":{"eng":"Vale","deu":"Tal"},"galaxy":{"value":"hexia"},
               "unlock":{"value":{"eng":"Meet at the dock."}},"extra":[{"label":"Voyage skills","value":"Fishing"}],
               "houseRequest":{"value":{"category":{"prepare":"Small table"},"buy":{"entity":{"id":"furniture.1"}}}}},
              {"role":"neighbor","id":"neighbor.2","name":"Fern","unlock":{"value":"PuffPost letter"}},
              {"role":"neighbor","id":"neighbor.3","name":"Heyu"}
            ]
            """#
        case "/v1/datasets/friendship":
            body = #"""
            {"sections":[
              {"id":"perks","rows":[{"neighbor":[{"ref":"neighbor.1"}],"level":4,"perk":"Concert","effect":"Sing together"}]},
              {"id":"co-build","rows":[{"neighbor":[{"ref":"neighbor.1"}],"step":1,"action":"Furnish","cost":[{"qty":2,"name":"Wood"}]}]}
            ]}
            """#
        case "/v1/datasets/bond-levels":
            body = #"{"sections":[{"id":"bond-memos","rows":[{"neighbor":[{"ref":"neighbor.1"}],"level":3,"memo":"First song"}]}]}"#
        case "/v1/datasets/shops":
            body = #"{"sections":[{"id":"glenn-home","rows":[{"item":[{"ref":"furniture.1","name":"Tea table"}],"price":120,"currency":"Dough"}]}]}"#
        default:
            body = ""
        }
        let allowed = !body.isEmpty && url.host == "api.miracleparade.com" &&
            ["langs=eng", "langs=deu,eng"].contains(url.query ?? "") && request.httpBody == nil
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

    func testFreshPhoneAndWholePublicTables() async throws {
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), gradeReader: reader())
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
