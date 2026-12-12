import Foundation
import PlanetCore
import PlanetTools
import XCTest

private final class GiftCatalogue: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems ?? []
        let query = Dictionary(uniqueKeysWithValues: fields.map { ($0.name, $0.value ?? "") })
        let identity = #"{"id":"neighbor.1","slug":"orchard-friend","name":{"eng":"Orchard Friend"}}"#
        let body: String
        let code: Int
        switch (url.path, query) {
        case ("/v1/neighbor", ["q": "Orchard Friend", "locale": "eng", "limit": "12", "langs": "eng"]):
            body = "[" + identity + "]"; code = 200
        case ("/v1/neighbor/orchard-friend", ["langs": "eng"]):
            body = #"{"id":"neighbor.1","kind":"neighbor","slug":"orchard-friend","name":{"eng":"Orchard Friend"},"birthday":{"value":{"day":22,"month":2}},"lovedGifts":[{"id":"sample.1"},{"id":"sample.2"}],"likedGifts":[{"id":"sample.3"}],"dislikedGifts":[{"id":"sample.2"}]}"#
            code = 200
        case ("/v1/entities", ["langs": "eng", "ids": "sample.1,sample.2,sample.3"]):
            body = #"[{"id":"sample.1","name":{"eng":"Pear Lantern"}},{"id":"sample.2","name":{"eng":"Wooden Bench"}}]"#
            code = 200
        case ("/v1/neighbor/quiet", ["langs": "eng"]):
            body = #"{"id":"neighbor.2","kind":"neighbor","slug":"quiet","lovedGifts":[]}"#
            code = 200
        default:
            body = ""; code = 404
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class NeighborGuideTests: XCTestCase {
    func testPlanGiftOverMCPAndReadItOfflineFromTheSamePlanet() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GiftCatalogue.self]
        let guide = NeighborGuide(session: URLSession(configuration: config))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("plans.json")
        let journal = PlayGoalJournal(file: file)
        let role = PlanetReading.Role(uid: "123", server: "sample")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, neighbors: guide)
        let answer = try await session.planGiftVisit(neighborSlug: "orchard-friend", giftID: "sample.1")
        XCTAssertTrue(answer.contains("Bring Pear Lantern to Orchard Friend."))
        var goals = try await journal.read(scope).goals
        let first = try XCTUnwrap(goals.first)
        _ = try await journal.change(.save, title: "Afternoon round", id: first.id, priority: 5, minutes: 8, in: scope)
        _ = try await session.planGiftVisit(neighborSlug: "orchard-friend", giftID: "sample.1")
        let repeated = try await journal.read(scope).goals
        XCTAssertEqual(repeated.first?.giftVisit, first.giftVisit)
        _ = try await session.planGiftVisit(neighborSlug: "orchard-friend", giftID: "sample.3")
        do {
            _ = try await session.planGiftVisit(neighborSlug: "orchard-friend", giftID: "unlisted")
            XCTFail("An unlisted gift cannot be saved from the catalogue.")
        } catch { }
        await session.close()
        let reopened = PlayGoalJournal(file: file)
        goals = try await reopened.read(scope).goals
        XCTAssertEqual(goals.count, 1)
        XCTAssertEqual(goals.first?.id, first.id)
        XCTAssertEqual(goals.first?.giftVisit?.reaction, .liked)
        let personal = try await reopened.read(.personal)
        XCTAssertTrue(personal.goals.isEmpty)
        let offline = try await LocalPlanetSession.open(in: scope, readings: [], goals: reopened)
        let advice = try await offline.answer("plan_play_session", availableMinutes: 8)
        for expected in ["Afternoon round", "priority 5/5", "8 min", "Bring sample.3 to Orchard Friend"] {
            XCTAssertTrue(advice.contains(expected), expected)
        }
        let list = try await offline.answer("list_play_goals")
        XCTAssertTrue(list.contains("https://miracleparade.com/neighbors/orchard-friend"))
        _ = try await reopened.setCompleted(true, id: first.id, in: scope)
        let visit = try await guide.visit("orchard-friend")
        let next = try await reopened.planGiftVisit(visit, giftID: "sample.1", in: scope)
        XCTAssertNotEqual(next.id, first.id)
        let history = try await reopened.read(scope).goals
        XCTAssertEqual(history.first?.giftVisit?.giftID, "sample.3")
        XCTAssertEqual(history.first?.completed, true)
        await offline.close()
    }

    func testReadGiftsByPublicNameOverMCPAndKeepUncertainReactionsVisible() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GiftCatalogue.self]
        let guide = NeighborGuide(session: URLSession(configuration: config))
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), neighbors: guide)
        let matches = try await session.lookupNeighbor(query: "Orchard Friend")
        XCTAssertTrue(matches.contains("Orchard Friend (slug: orchard-friend)"))
        let answer = try await session.lookupNeighbor(slug: "orchard-friend")
        for expected in ["Loved: Pear Lantern", "Liked: sample.3", "Conflicting reports: Wooden Bench", "02-22",
                         "Some gift names are unavailable", "https://miracleparade.com/neighbors/orchard-friend"] {
            XCTAssertTrue(answer.contains(expected), expected)
        }
        XCTAssertFalse(answer.contains("Loved: Pear Lantern, Wooden Bench"))
        let empty = try await session.lookupNeighbor(slug: "quiet")
        XCTAssertTrue(empty.contains("No gift preferences are listed"))
        await session.close()
    }
}
