import CryptoKit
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
                                       allowsRecall: false, travelingRecipe: reply)
        XCTAssertEqual(page.playerText, "")
        let annotated = try await book.revise(page, in: .personal, correction: "", allowsRecall: false,
                                              firstWords: "Try it after sundown.")
        let originalPages = try await book.pages(in: .personal)
        let album = try await book.album(in: .personal, name: "Evening", matching: originalPages, includePrivate: true)
        let html = try XCTUnwrap(String(data: album, encoding: .utf8))
        XCTAssertTrue(html.contains("Kept card"))
        XCTAssertTrue(html.contains("Try it after sundown."))
        let archive = try await book.backup(annotated, in: .personal)
        let restored = MemoryBook(directory: directory.appendingPathComponent("restored"))
        let preview = try await restored.preview(archive, in: .personal)
        try await restored.restore(preview, in: .personal)
        let pages = try await restored.pages(in: .personal)
        let visible = try await restored.recall("Apple evening", in: .personal)
        XCTAssertEqual(pages.first?.travelingRecipe, reply)
        XCTAssertEqual(pages.first?.keptCardText, reply.readableCard)
        XCTAssertEqual(pages.first?.playerText, "Try it after sundown.")
        XCTAssertEqual(pages.first?.allowsRecall, false)
        XCTAssertTrue(visible.isEmpty)
    }

    func testOlderBackupSeparatesCopiedCardWordsAndPreservesAnAuthoredNote() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = MemoryBook(directory: directory.appendingPathComponent("source"))
        let book = MemoryBook(directory: directory.appendingPathComponent("restored"))
        let recipe = try TravelingRecipe(title: "Night Orchard Bowl", ingredients: ["1 pear"], note: "")
        let copied = try await source.save(id: UUID(), in: .personal, title: "Copied card",
                                           allowsRecall: false, travelingRecipe: recipe)
        let written = try await source.save(id: UUID(), in: .personal, title: "With a note",
                                            playerText: "For the picnic.", allowsRecall: false, travelingRecipe: recipe)
        let latest = try await source.pages(in: .personal)
        let backup = try await source.backup(in: .personal, matching: latest)
        var archive = try XCTUnwrap(JSONSerialization.jsonObject(with: backup) as? [String: Any])
        let indexText = try XCTUnwrap(archive["index"] as? String)
        let indexBytes = try XCTUnwrap(Data(base64Encoded: indexText))
        var index = try XCTUnwrap(JSONSerialization.jsonObject(with: indexBytes) as? [String: Any])
        var pages = try XCTUnwrap(index["pages"] as? [[String: Any]])
        for position in pages.indices {
            pages[position].removeValue(forKey: "keptCardText")
            if pages[position]["title"] as? String == copied.title {
                pages[position]["playerText"] = recipe.readableCard
            }
        }
        index["pages"] = pages
        let olderIndex = try JSONSerialization.data(withJSONObject: index)
        archive["index"] = olderIndex.base64EncodedString()
        archive["indexSHA256"] = SHA256.hash(data: olderIndex).map { String(format: "%02x", $0) }.joined()

        let preview = try await book.preview(JSONSerialization.data(withJSONObject: archive), in: .personal)
        try await book.restore(preview, in: .personal)
        let restored = try await book.pages(in: .personal)
        XCTAssertEqual(restored.first { $0.id == copied.id }?.playerText, "")
        XCTAssertEqual(restored.first { $0.id == copied.id }?.keptCardText, recipe.readableCard)
        XCTAssertEqual(restored.first { $0.id == written.id }?.playerText, "For the picnic.")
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

    func testLargeHistoryCanBeKeptAndOpenedWhileACompactCopyRemainsShareable() throws {
        var history = try TravelingRecipe(title: "Bowl", ingredients: ["1 pear"], note: String(repeating: "x", count: 2_000))
        for index in 0..<130 {
            history = try history.replacing(0, with: "ingredient \(index)", title: "Variation \(index)",
                                            note: String(repeating: "x", count: 2_000))
        }

        let completeFile = try history.file()
        XCTAssertGreaterThan(completeFile.count, TravelingRecipe.maximumShareFileBytes)
        XCTAssertEqual(try TravelingRecipe(file: completeFile), history)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".petitrecipe")
        try completeFile.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let imported = try SharedFileFormat.readJSON(at: url, hintedBy: "petitrecipe")
        XCTAssertEqual(imported.kind, .recipe)
        XCTAssertEqual(imported.data, completeFile)
        XCTAssertThrowsError(try history.fileForSharing())

        let currentOnly = history.shared(includeEarlierVersions: false)
        let compactFile = try currentOnly.fileForSharing()
        XCTAssertLessThanOrEqual(compactFile.count, TravelingRecipe.maximumShareFileBytes)
        XCTAssertEqual(try TravelingRecipe(file: compactFile).versions, [history.current])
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
