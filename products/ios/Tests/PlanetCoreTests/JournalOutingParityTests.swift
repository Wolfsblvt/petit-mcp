import Foundation
import XCTest
@testable import PlanetCore

/// The phone and the companion servers share these fixtures, so a journal suggests the same outing on either
/// product and an invitation file opens in both directions.
final class JournalOutingParityTests: XCTestCase {
    private struct Fixture: Decodable {
        struct Page: Decodable {
            let title: String
            let place: String?
            let player_text: String
            let agent_note: String?
            let day: Int
            let `private`: Bool?
        }
        struct Case: Decodable {
            let mood: String
            let minutes: Int
            let reroll: Int
            let day: Int?
            let long_ago: Bool?
            let hint: String
            let opening: String
            let optional_step: String?
            let reason: String?
            let page_title: String?
        }
        let pages: [Page]
        let cases: [Case]
    }

    private func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    func testTheServersSuggestTheSameOutingsAsThePhone() async throws {
        let shared = try JSONDecoder().decode(Fixture.self, from: fixture("journal-outings"))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let start = Date(timeIntervalSince1970: 1_767_225_600)
        for page in shared.pages {
            try await book.save(id: UUID(), in: .personal, title: page.title, playerText: page.player_text,
                                agentNote: page.agent_note ?? "", happenedAt: start.addingTimeInterval(Double(page.day) * 86_400),
                                allowsRecall: page.private != true, place: page.place)
        }
        let pages = try await book.pages(in: .personal)
        for expected in shared.cases {
            let mood = try XCTUnwrap(JournalOuting.Mood(rawValue: expected.mood))
            let outing = JournalOuting.suggest(mood: mood, minutes: expected.minutes, pages: pages, plan: nil,
                                               reroll: expected.reroll, day: expected.day ?? 0, longAgo: expected.long_ago ?? false)
            let label = "\(expected.mood) \(expected.minutes) \(expected.reroll) \(expected.day ?? 0)"
            XCTAssertEqual(outing.hint, expected.hint, label)
            XCTAssertEqual(outing.opening, expected.opening, label)
            XCTAssertEqual(outing.optionalStep, expected.optional_step, label)
            XCTAssertEqual(outing.reason, expected.reason, label)
            XCTAssertEqual(pages.first { $0.id == outing.pageID }?.title, expected.page_title, label)
        }
        // The second bench page is the latest word on it, though the first one explains it.
        let forgotten = JournalOuting.suggest(mood: .wander, minutes: 15, pages: pages, plan: nil, longAgo: true)
        XCTAssertEqual(forgotten.lastInJournal, start.addingTimeInterval(2 * 86_400))
        XCTAssertNil(JournalOuting.suggest(mood: .wander, minutes: 15, pages: [], plan: nil, longAgo: true).pageID)
    }

    func testInvitationFilesOpenOnTheOtherProduct() throws {
        let fromServer = try TravelingInvitation(file: fixture("traveling-invitation-from-server"))
        XCTAssertEqual(fromServer, try TravelingInvitation(kind: .decorating, title: "Café corner",
                                                           prompt: "Make a corner you’d want to read in.\nUse only things you already own."))
        let fromPhone = try TravelingInvitation(file: fixture("traveling-invitation-from-phone"))
        let made = try TravelingInvitation(kind: .scavengerHunt, title: "Blue walk",
                                           prompt: "Find three blue things and/or one green one.")
            .replying("A kettle, a fish and a door.")
        XCTAssertEqual(fromPhone, made)
        // The servers read exactly these fields from a phone file.
        let written = try XCTUnwrap(JSONSerialization.jsonObject(with: made.file()) as? [String: String])
        XCTAssertEqual(written, ["format": "planet-journal-traveling-invitation-1", "kind": "scavengerHunt",
                                 "title": "Blue walk", "prompt": "Find three blue things and/or one green one.",
                                 "reply": "A kettle, a fish and a door."])
    }

    func testTravelingRecipesOpenOnTheOtherProduct() throws {
        let fromServer = try TravelingRecipe(file: fixture("traveling-recipe-from-server"))
        XCTAssertEqual(fromServer.current.title, "Café Stew")
        XCTAssertEqual(fromServer.current.ingredients, ["2 potatoes", "1/2 onion"])
        XCTAssertEqual(fromServer.current.note, "Cook it\nslowly.")
        let fromPhone = try TravelingRecipe(file: fixture("traveling-recipe-from-phone"))
        XCTAssertEqual(fromPhone.versions.map(\.title), ["Night Orchard Bowl", "Apple evening"])
        // The servers read exactly these fields from a phone file.
        let written = try XCTUnwrap(JSONSerialization.jsonObject(with: fromPhone.file()) as? [String: Any])
        XCTAssertEqual(written["format"] as? String, "planet-journal-traveling-recipe-1")
        let rows = try XCTUnwrap(written["versions"] as? [[String: Any]])
        XCTAssertEqual(rows.map { Set($0.keys) }, [["id", "title", "ingredients", "note"], ["id", "title", "ingredients"]])
    }
}
