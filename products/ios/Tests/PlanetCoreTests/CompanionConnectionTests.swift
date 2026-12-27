import Foundation
import MCP
import PlanetCore
@testable import PlanetTools
import XCTest

final class CompanionConnectionTests: XCTestCase {
    func testConnectionKeepsTheExactResourceAndRejectsCredentialBearingAddresses() throws {
        let connection = try CompanionConnection(address: "  https://companion.example.test/player/mcp  ")
        XCTAssertEqual(connection.endpoint.absoluteString, "https://companion.example.test/player/mcp")
        for address in ["http://companion.example.test/mcp", "https://test:password@companion.example.test/mcp",
                        "https://companion.example.test/mcp?token=fixture", "https://companion.example.test/mcp#fragment"] {
            XCTAssertThrowsError(try CompanionConnection(address: address)) { error in
                XCTAssertEqual(error as? CompanionConnection.Problem, .invalidAddress)
            }
        }
    }

    func testAnUnregisteredKindOfCallbackFailsBeforeOpeningTheBrowser() async throws {
        let connection = try CompanionConnection(address: "https://companion.example.test/mcp")
        let callback = try XCTUnwrap(URL(string: "http://127.0.0.1:41283/callback"))
        do {
            _ = try await connection.inspect(callback: callback) { address in
                XCTFail("An invalid callback must fail before presenting sign-in.")
                return address
            }
            XCTFail("Expected the app to require its configured HTTPS callback.")
        } catch {
            XCTAssertEqual(error as? CompanionConnection.Problem, .invalidCallback)
        }
    }

    func testCopyPreservesTheChosenOriginalAndRetriesWithTheSameID() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let connection = try CompanionConnection(address: "https://companion.example.test/mcp")
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        let original = try XCTUnwrap(Data(base64Encoded: png))
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "100000001", server: "fixture"))
        let page = try await book.save(id: UUID(), in: scope, title: "Garden", playerText: "My words",
                                       agentNote: "Sprout's words", pictures: [original])
        let copy = try await connection.pageCopy(page, in: scope, pictures: [0], from: book)
        let retry = try await connection.pageCopy(page, in: scope, pictures: [0], from: book)
        XCTAssertEqual(copy.id, retry.id)
        XCTAssertEqual(copy.scope, "fixture/100000001")
        XCTAssertEqual(copy.arguments["image_base64"], .string(png))
        XCTAssertEqual(copy.arguments["player_text"], .string("My words"))
        XCTAssertEqual(copy.arguments["agent_note"], .string("Sprout's words"))
        XCTAssertNil(copy.arguments["happened_at"])
    }

    func testOrderedCopyRequiresAnOrderedReceiptForEveryOriginal() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let connection = try CompanionConnection(address: "https://companion.example.test/mcp")
        let first = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        let second = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGOQz0gEAAGSAOmbvPJvAAAAAElFTkSuQmCC"
        let originals = try [first, second].map { try XCTUnwrap(Data(base64Encoded: $0)) }
        let page = try await book.save(id: UUID(), in: .personal, playerText: "Two views of the garden",
                                       pictures: originals)
        let copy = try await connection.pageCopy(page, in: .personal, pictures: [0, 1], from: book,
                                                 acceptsPictureList: true)
        let one = try await connection.pageCopy(page, in: .personal, pictures: [0], from: book)
        XCTAssertNotEqual(copy.id, one.id)
        XCTAssertEqual(copy.arguments["pictures_base64"], .array([.string(first), .string(second)]))
        XCTAssertNil(copy.arguments["image_base64"])

        let hashes = copy.hashes
        let base: [String: Any] = ["entry_id": copy.id.uuidString, "scope": copy.scope, "status": "saved",
                                   "image_saved": true, "image_sha256": hashes[0]]
        let legacy = try JSONDecoder().decode(CompanionConnection.PageReceipt.self,
                                               from: JSONSerialization.data(withJSONObject: base))
        XCTAssertFalse(copy.matches(legacy))
        var saved = base
        saved["pictures"] = [["number": 1, "sha256": hashes[0]], ["number": 2, "sha256": hashes[1]]]
        let full = try JSONDecoder().decode(CompanionConnection.PageReceipt.self,
                                             from: JSONSerialization.data(withJSONObject: saved))
        XCTAssertTrue(copy.matches(full))
        saved["pictures"] = [["number": 1, "sha256": hashes[1]], ["number": 2, "sha256": hashes[0]]]
        let wrong = try JSONDecoder().decode(CompanionConnection.PageReceipt.self,
                                              from: JSONSerialization.data(withJSONObject: saved))
        XCTAssertFalse(copy.matches(wrong))
    }

    func testCopyRejectsAPreviewMadeBeforeThePageWasMarkedPrivate() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let connection = try CompanionConnection(address: "https://companion.example.test/mcp")
        let page = try await book.save(id: UUID(), in: .personal, playerText: "A private moment")
        _ = try await book.revise(page, in: .personal, correction: "", allowsRecall: false)
        do {
            _ = try await connection.pageCopy(page, in: .personal, pictures: [], from: book)
            XCTFail("An older preview must not share a page that is now private.")
        } catch {
            XCTAssertEqual(error as? CompanionConnection.Problem, .unsupportedPage)
        }
    }
}
