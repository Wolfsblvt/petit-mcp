import Foundation
import XCTest
@testable import PlanetCore

final class TravelingRecipeTests: XCTestCase {
    func testKeptRecipeCanBeOpenedFromAPrivateRestoredPage() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = try TravelingRecipe(title: "Night Orchard Bowl", ingredients: ["1 pear", "1 melon"], note: "")
        let reply = try original.replacing(1, with: "1 apple", title: "Apple evening", note: "The crisp one.")
        let book = MemoryBook(directory: directory.appendingPathComponent("original"))
        let page = try await book.save(id: UUID(), in: .personal, title: "Traveling recipe",
                                       playerText: reply.readableCard, allowsRecall: false, travelingRecipe: reply)
        let archive = try await book.backup(page, in: .personal)
        let restored = MemoryBook(directory: directory.appendingPathComponent("restored"))
        let preview = try await restored.preview(archive, in: .personal)
        try await restored.restore(preview, in: .personal)
        let pages = try await restored.pages(in: .personal)
        let visible = try await restored.recall("Apple evening", in: .personal)
        XCTAssertEqual(pages.first?.travelingRecipe, reply)
        XCTAssertEqual(pages.first?.allowsRecall, false)
        XCTAssertTrue(visible.isEmpty)
    }

    func testTwoFriendsCanSendDifferentVariationsAndChooseWhatHistoryTravels() throws {
        let original = try TravelingRecipe(title: "Night Orchard Bowl",
                                           ingredients: ["1 pear", "1 melon", "1 cup rice"], note: "Keep it tart.")
        let received = try TravelingRecipe(file: original.file())
        let apple = try received.replacing(0, with: "1 apple", title: "Apple evening", note: "Found a crisp one.")
        let berry = try received.replacing(1, with: "2 berries", title: "Berry evening", note: "")
        XCTAssertEqual(apple.versions.first, berry.versions.first)
        XCTAssertNotEqual(apple.current.id, berry.current.id)
        XCTAssertEqual(apple.current.ingredients, ["1 apple", "1 melon", "1 cup rice"])
        XCTAssertEqual(berry.current.ingredients, ["1 pear", "2 berries", "1 cup rice"])
        XCTAssertEqual(try TravelingRecipe(file: apple.file()), apple)
        let shared = apple.shared(includeEarlierVersions: false)
        XCTAssertEqual(try TravelingRecipe(file: shared.file()).versions, [apple.current])
        XCTAssertTrue(shared.readableCard.contains("Found a crisp one."))
        XCTAssertFalse(shared.readableCard.contains("Keep it tart."))
        XCTAssertTrue(shared.readableCard.hasSuffix("Change one ingredient and pass it on."))
    }

    func testCardRefusesAnUnchangedIngredientOrAFileWithTwoSwapsAtOnce() throws {
        let original = try TravelingRecipe(title: "Orchard Bowl", ingredients: ["1 pear", "1 melon"], note: "")
        XCTAssertThrowsError(try original.replacing(0, with: "  1 pear ", title: "Pear bowl", note: ""))
        let apple = try original.replacing(0, with: "1 apple", title: "Apple bowl", note: "")
        var archive = try XCTUnwrap(JSONSerialization.jsonObject(with: apple.file()) as? [String: Any])
        var entries = try XCTUnwrap(archive["versions"] as? [[String: Any]])
        entries[1]["ingredients"] = ["1 apple", "2 berries"]
        archive["versions"] = entries
        let twoSwaps = try JSONSerialization.data(withJSONObject: archive)
        XCTAssertThrowsError(try TravelingRecipe(file: twoSwaps))
    }
}
