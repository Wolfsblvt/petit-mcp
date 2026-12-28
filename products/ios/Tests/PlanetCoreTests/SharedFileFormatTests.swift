import Foundation
import XCTest
@testable import PlanetCore

final class SharedFileFormatTests: XCTestCase {
    func testOversizedAttachmentStopsBeforeLookingForJSONFormat() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("invalid JSON".utf8).write(to: url)
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: UInt64(JournalBackupFile.maximumLegacyBytes) + 1)
        try file.close()
        XCTAssertThrowsError(try SharedFileFormat.readJSON(at: url, hintedBy: "json")) { error in
            guard let problem = error as? SharedFileFormat.Problem, case .tooLarge = problem else {
                return XCTFail("Expected size refusal before decoding, got \(error)")
            }
        }
    }

    func testLargeJSONUsesItsOwnFormatEvenWhenItComesAfterThePayload() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        // A nested marker and escaped quotes inside text must not select the root format.
        var prefix = Data(#"{"nested":{"format":"petit-journal-v1"},"text":"a \"quoted\" value","#.utf8)
        prefix.append(Data(repeating: 32, count: TravelingPostcard.maximumFileBytes))

        var postcard = prefix
        postcard.append(Data(#""format":"planet-journal-traveling-postcard-v1"}"#.utf8))
        try postcard.write(to: url)
        XCTAssertThrowsError(try SharedFileFormat.readJSON(at: url, hintedBy: "json")) { error in
            guard let problem = error as? SharedFileFormat.Problem, case .tooLarge = problem else {
                return XCTFail("Expected the postcard limit, got \(error)")
            }
        }

        var journal = prefix
        journal.append(Data(#""format":"petit-journal-v1"}"#.utf8))
        try journal.write(to: url)
        let (kind, data) = try SharedFileFormat.readJSON(at: url, hintedBy: "json")
        XCTAssertEqual(kind, .journal)
        XCTAssertNil(data)
    }
}
