import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import PlanetCore
@testable import PlanetTools

/// Exercises the persisted book the Apple package uses, with invented pages and screenshots.
final class JournalScaleTests: XCTestCase {
    #if DEBUG
    @MainActor
    func testThreeYearsOfJournalWork() async throws {
        try await exercise(pages: 150, pictures: 200, goals: 30, days: 110)
        try await exercise(pages: 1_500, pictures: 2_000, goals: 300, days: 1_096)
    }

    @MainActor
    private func exercise(pages count: Int, pictures: Int, goals goalCount: Int, days: Int) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let start = Date(timeIntervalSince1970: 1_704_067_200)
        let role = PlanetReading.Role(uid: "42", server: "garden")
        let id = UUID()
        let scope = PlayGoalScope(journalID: id, role: role)
        let store = try PlanetHistory(accountID: id, directory: directory)
        try store.remember((0..<days).map { day in
            PlanetReading(role: role, source: "fixture", observedAt: start.addingTimeInterval(Double(day) * 86_400),
                          counters: ["omnidex.summary.total": day], planetName: "Dapple")
        })
        let planFile = directory.appendingPathComponent("play-goals.json")
        let goalRows = (0..<goalCount).map { n in
            PlayGoal(title: "Garden project \(n)", priority: n % 5 + 1, minutes: n % 30 + 1)
        }
        try JSONEncoder().encode([SeedPlan(scope: scope, plan: .init(goals: goalRows))]).write(to: planFile)
        try await seedJournal(in: directory, scope: scope, count: count, pictures: pictures,
                              start: start, days: days)

        print("Journal scale: \(count) pages, \(pictures) picture references, \(goalCount) goals, \(days) readings")
        let book = MemoryBook(directory: directory)
        let pages = try await sample("cold journal metadata") { try await book.pages(in: scope) }
        XCTAssertEqual(pages.count, count)
        XCTAssertEqual(pages.reduce(0) { $0 + $1.pictures.count }, pictures)
        XCTAssertEqual(pages.map(\.date), pages.map(\.date).sorted(by: >))
        let cold = try await book.measuredStorageWork()
        XCTAssertGreaterThan(cold.decodedIndexBytes, 0)
        XCTAssertEqual(cold.pictureReads, 0)
        print("Journal scale cold: index decoded bytes=\(cold.decodedIndexBytes), originals read=\(cold.pictureReads)")

        let matches = await sample("player and agent search") {
            pages.filter { $0.matches("orchard", voice: .player) && $0.matches("evening", voice: .agent) }
        }
        XCTAssertEqual(matches.count, count)
        let landmarks = try await sample("places") { try await book.landmarks(in: scope) }
        XCTAssertEqual(landmarks.count, 24)
        let beforePictures = try await book.measuredStorageWork()
        XCTAssertEqual(beforePictures.pictureReads, 0)
        let picturePages = Array(pages.prefix(11)) + [try XCTUnwrap(pages.last)]
        try await sample("first 12 gallery thumbnails") {
            for page in picturePages {
                let key = try XCTUnwrap(page.pictures.first)
                let image = try await book.thumbnail(key, on: page, in: scope)
                XCTAssertGreaterThan(image.width, 0)
            }
        }
        let gallery = try await book.measuredStorageWork()
        XCTAssertEqual(gallery.pictureReads, picturePages.count)
        XCTAssertEqual(gallery.decodedIndexBytes, cold.decodedIndexBytes)
        print("Journal scale gallery: index redecoded bytes=\(gallery.decodedIndexBytes - cold.decodedIndexBytes), "
              + "originals read=\(gallery.pictureReads), original bytes read=\(gallery.readPictureBytes)")

        let readings = try await sample("Today reading history") { try store.readings(for: role) }
        XCTAssertEqual(readings.count, days)
        let goals = PlayGoalJournal(file: planFile)
        let plan = try await sample("Today saved plan") { try await goals.read(scope) }
        XCTAssertEqual(plan.goals.count, goalCount)
        let agenda = await sample("Today agenda") { plan.agenda(availableMinutes: 45) }
        XCTAssertFalse(agenda.selected.isEmpty)
        let latest = try await sample("widget and refresh latest reading") { try store.readings(for: role, limit: 1) }
        XCTAssertEqual(latest, Array(readings.prefix(1)))
        let file = HomeScreenPlanFile(directory: directory)
        let widget = try await sample("widget projection, save and read") {
            let projected = plan.homeScreenPlan(named: latest.first?.planetName, server: nil)
            try file.write(projected)
            return try file.read()
        }
        XCTAssertEqual(widget?.planetName, "Dapple")
        XCTAssertLessThanOrEqual(widget?.steps.count ?? 0, HomeScreenPlan.stepLimit)

        let session = try await sample("Sprout local session") {
            try await LocalPlanetSession.open(in: scope, readings: readings, goals: goals,
                                              deviceMoveIn: false, memories: book)
        }
        do {
            let tools = try await session.catalogue()
            let reply = try await sample("Sprout journal search") {
                try await tools.reply("search_journal_pages", argumentsJSON: #"{"query":"orchard"}"#)
            }
            XCTAssertEqual(reply.pageIDs, Array(pages.filter(\.allowsRecall).prefix(4).map(\.id)))
            XCTAssertTrue(reply.text.contains("More at offset 4."))
            XCTAssertTrue(reply.text.contains("\(pages.filter(\.allowsRecall).count) pages match in all."), reply.text)
            let first = try await tools.reply("search_journal_pages", argumentsJSON: #"{"query":"orchard","oldest_first":true}"#)
            XCTAssertEqual(first.pageIDs, Array(pages.filter(\.allowsRecall).reversed().prefix(4).map(\.id)))
            let recap = try await sample("Sprout dated journal question") {
                try await tools.reply("what_did_i_do", argumentsJSON:
                    #"{"section":"pages","since":"2024-01-01T00:00:00Z","before":"2027-01-02T00:00:00Z","offset":1,"limit":1}"#)
            }
            XCTAssertTrue(recap.text.contains("Day 2 ·"))
            XCTAssertFalse(recap.text.contains("Day 3 ·"))
            XCTAssertTrue(recap.text.contains("see_more · section pages, offset 2"))
        } catch {
            await session.close()
            throw error
        }
        await session.close()

        let saved = try await sample("save one page") {
            try await book.save(id: UUID(), in: scope, playerText: "A new page")
        }
        let save = try await book.measuredStorageWork()
        let corrected = try await sample("correct one page and hide from recall") {
            try await book.revise(saved, in: scope, correction: "After the rain", allowsRecall: false)
        }
        let correction = try await book.measuredStorageWork()
        let hidden = try await book.page(saved.id, in: scope, forAssistant: true)
        XCTAssertNil(hidden)
        try await sample("forget one page") { try await book.forget(corrected, in: scope) }
        let forget = try await book.measuredStorageWork()
        let retained = try await book.pages(in: scope)
        XCTAssertEqual(retained, pages)
        XCTAssertEqual(forget.decodedIndexBytes, cold.decodedIndexBytes)
        XCTAssertEqual(forget.pictureReads, gallery.pictureReads)
        print("Journal scale index encoded bytes: save=\(save.encodedIndexBytes), "
              + "correct=\(correction.encodedIndexBytes - save.encodedIndexBytes), "
              + "forget=\(forget.encodedIndexBytes - correction.encodedIndexBytes)")
    }

    @MainActor
    private func sample<T>(_ operation: String, _ perform: @MainActor () async throws -> T) async rethrows -> T {
        let before = footprint()
        let start = ContinuousClock.now
        let result = try await perform()
        let elapsed = start.duration(to: ContinuousClock.now)
        let after = footprint()
        print("Journal scale \(operation): \(elapsed), process footprint bytes \(before) → \(after)")
        return result
    }

    private func footprint() -> String {
        var info = task_vm_info_data_t()
        let capacity = MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(capacity)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? String(info.phys_footprint) : "unavailable"
    }

    private struct SeedPlan: Encodable {
        let scope: PlayGoalScope
        let plan: Goals
        struct Goals: Encodable { let goals: [PlayGoal] }
    }

    private struct SeedPage: Encodable {
        let id = UUID()
        let recordedAt: Date
        let title: String
        let playerText = "I planted the orchard after taking the long path home."
        let agentNote = "The evening light is warm."
        let agentName = "Sprout"
        let allowsRecall: Bool
        let pictures: [String]
        let place: String
    }

    private struct SeedIndex: Encodable {
        let role: PlanetReading.Role?
        let pages: [SeedPage]
    }

    private struct SeedArchive: Encodable {
        let format = "petit-journal-v1"
        let index: Data
        let indexSHA256: String
        let pictures: [String: Data]
    }

    @MainActor
    private func seedJournal(in directory: URL, scope: PlayGoalScope, count: Int, pictures: Int,
                             start: Date, days: Int) async throws {
        let seed = MemoryBook(directory: directory)
        let fixture = try XCTUnwrap(Bundle.module.url(forResource: "sample-crop-bag", withExtension: "png",
                                                       subdirectory: "Fixtures"))
        var originals: [String: Data] = [:]
        let keys = try (0..<pictures).map { n in
            let bytes = try (n == 0 ? Data(contentsOf: fixture) : makePicture(n))
            let key = digest(bytes)
            originals[key] = bytes
            return key
        }
        let pages = (0..<count).map { n in
            let images = stride(from: n, to: pictures, by: count).map { keys[$0] }
            let date = start.addingTimeInterval(Double(n / 2 * 2) * Double(days * 86_400) / Double(count))
            return SeedPage(recordedAt: date, title: "Day \(n)", allowsRecall: !n.isMultiple(of: 7),
                            pictures: images, place: "Corner \(n % 24)")
        }
        let index = try JSONEncoder().encode(SeedIndex(role: scope.role, pages: pages))
        let archive = try JSONEncoder().encode(SeedArchive(index: index, indexSHA256: digest(index), pictures: originals))
        let preview = try await seed.preview(archive, in: scope)
        try await seed.restore(preview, in: scope)
    }

    private func makePicture(_ n: Int) throws -> Data {
        let pixel = Data([UInt8(truncatingIfNeeded: n), UInt8(n >> 8), 128, 255])
        let provider = try XCTUnwrap(CGDataProvider(data: pixel as CFData))
        let image = try XCTUnwrap(CGImage(width: 1, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let bytes = NSMutableData()
        let writer = try XCTUnwrap(CGImageDestinationCreateWithData(bytes as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer) else { throw MemoryBook.Problem.unreadableImage }
        return bytes as Data
    }

    private func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
    #endif
}
