import Foundation
import XCTest
@testable import PlanetCore

final class TravelingRecipeTests: XCTestCase {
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
