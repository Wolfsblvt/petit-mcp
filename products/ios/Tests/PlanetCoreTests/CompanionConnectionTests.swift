import Foundation
import PlanetTools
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
}
