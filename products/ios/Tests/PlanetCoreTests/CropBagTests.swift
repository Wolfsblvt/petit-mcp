import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import PlanetCore
import PlanetTools

final class CropBagTests: XCTestCase {
    func testRememberedIconsAreLocalAndOnlyUniqueNewerCountsCanReplaceThem() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "fixture"))
        let other = PlayGoalScope(journalID: UUID(), role: try XCTUnwrap(scope.role))
        let time = Date(timeIntervalSince1970: 3600)
        func icon(_ color: UInt8, _ count: Int? = 7, confident: Bool = true) -> BackpackSlot {
            BackpackSlot(sample: Data(repeating: color, count: 240), quantity: count, confident: confident)
        }
        let journal = PlayGoalJournal(file: file)
        let first = try await journal.identifySlot(icon(100, nil), name: "Blue bottle", grade: nil,
            quantity: 3, replacing: nil, in: scope, takenAt: time)
        XCTAssertTrue(first.cropBag.isEmpty)
        XCTAssertTrue(first.backpackReport.contains("Blue bottle × 3"))
        var stripe = icon(100).sample
        stripe[42] = 201
        let variant = BackpackSlot(sample: stripe, quantity: 2, confident: true)
        XCTAssertNil(variant.match(in: first.namedStacks))
        XCTAssertNil(icon(104).match(in: first.namedStacks))
        XCTAssertNil(icon(100).match(in: first.namedStacks + first.namedStacks))
        let grade = CropGrade(id: "crop.1", itemID: "1", name: "Pear")
        let both = try await journal.identifySlot(icon(200), name: "", grade: grade, quantity: 5,
                                                  replacing: nil, in: scope, takenAt: time)
        let reopened = PlayGoalJournal(file: file)
        let later = time.addingTimeInterval(60)
        for batch in [[icon(100), icon(101)], [icon(104)], [icon(100, nil)], [icon(100, confident: false)]] {
            let result = try await reopened.applySlots(batch, takenAt: later, in: scope)
            XCTAssertNil(result)
        }
        let unrelated = try await reopened.applySlots([icon(100)], takenAt: later, in: other)
        XCTAssertNil(unrelated)
        let result = try await reopened.applySlots([icon(101), icon(200, 8)], takenAt: later, in: scope)
        let update = try XCTUnwrap(result)
        let current = try await reopened.read(scope)
        XCTAssertEqual(current.namedStacks.first?.quantity, 7)
        XCTAssertEqual(current.cropBag.first?.quantity, 8)
        let stale = try await reopened.applySlots([icon(100, 4)], takenAt: time, in: scope)
        XCTAssertNil(stale)
        try await reopened.undoScreenshot(update)
        let restored = try await reopened.read(scope)
        XCTAssertEqual(restored.cropBag, both.cropBag)
        XCTAssertEqual(restored.namedStacks, first.namedStacks)
        let removed = try await reopened.forgetNamedStack(try XCTUnwrap(first.namedStacks.first), in: scope)
        XCTAssertTrue(removed.namedStacks.isEmpty)
    }

    func testBackpackFollowsRightEdgeWithoutCountingWalletOrPartialRow() {
        for (width, height) in [(2560, 1440), (3440, 1440), (1920, 1080), (1720, 720)] {
            let scale = Double(height) / 1440
            let edge = Int(Double(width) - 810 * scale)
            let result = BackpackGrid.locate(width: width, height: height) { x, y in
                guard x >= edge else { return 100 }
                let localX = Int(Double(x - edge) / scale)
                let localY = Int(Double(y) / scale)
                let column = (localX - 45) / 139
                let row = (localY - 131) / 138
                guard column >= 0, column < 4, row >= 0, row < 5 || (row == 5 && column == 0) else { return 0 }
                let dx = localX - 115 - column * 139
                let dy = localY - 200 - row * 138
                return dx * dx + dy * dy < 58 * 58 ? 80 : 0
            }
            XCTAssertEqual(result.count, 21)
            XCTAssertEqual((result.first?.midX ?? 0) * Double(width), Double(edge) + 115 * scale, accuracy: 1)
        }
        XCTAssertTrue(BackpackGrid.locate(width: 1920, height: 1080) { _, _ in 0 }.isEmpty)
    }

    func testBackpackFindsABorderlineIconOnlyAlongsideThreeClearNeighbors() {
        let width = 3440, height = 1440, edge = 2630
        var ringPixels: Set<Int> = []
        for row in 0..<3 {
            let y = 200 + row * 138
            for column in 0..<4 {
                let x = edge + 115 + column * 139
                let samples = column == 3 ? 11 : (row == 2 && column > 0 ? 0 : 24)
                for index in 0..<samples {
                    let angle = Double(index) * .pi / 12
                    let sx = x + Int(45 * cos(angle))
                    let sy = y + Int(45 * sin(angle))
                    ringPixels.insert(sy * width + sx)
                }
            }
        }
        let slots = BackpackGrid.locate(width: width, height: height) { x, y in
            x < edge || ringPixels.contains(y * width + x) ? 100 : 0
        }
        guard slots.count == 9 else { return XCTFail("Expected nine occupied slots, found \(slots.count).") }
        XCTAssertEqual(slots[3].midX * Double(width), Double(edge + 115 + 3 * 139), accuracy: 1)
        XCTAssertEqual(slots[8].midX * Double(width), Double(edge + 115), accuracy: 1)
    }

    func testEncodedBackpackKeepsSlotCoordinatesAfterResizing() async throws {
        for (width, height) in [(1920, 1080), (3440, 1440)] {
            let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            let scale = CGFloat(height) / 1440
            let edge = CGFloat(width) - 810 * scale
            context.setFillColor(red: 0.12, green: 0.18, blue: 0.28, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.setFillColor(red: 230 / 255, green: 225 / 255, blue: 203 / 255, alpha: 1)
            context.fill(CGRect(x: edge, y: 0, width: CGFloat(width) - edge, height: CGFloat(height)))
            context.setFillColor(red: 0.30, green: 0.51, blue: 0.66, alpha: 1)
            for row in 0..<3 {
                let centerY = CGFloat(height) - CGFloat(200 + row * 138) * scale
                for column in 0..<(row == 2 ? 1 : 4) {
                    let centerX = edge + CGFloat(115 + column * 139) * scale
                    context.fillEllipse(in: CGRect(x: centerX - 58 * scale, y: centerY - 58 * scale,
                                                   width: 116 * scale, height: 116 * scale))
                }
            }
            let original = try XCTUnwrap(context.makeImage())
            let bytes = NSMutableData()
            let destination = try XCTUnwrap(CGImageDestinationCreateWithData(bytes as CFMutableData,
                UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, original, nil)
            XCTAssertTrue(CGImageDestinationFinalize(destination))

            let slots = await BackpackGrid.slots(in: bytes as Data)
            XCTAssertEqual(slots.count, 9)
            let first = try XCTUnwrap(slots.first)
            XCTAssertEqual(first.midX * CGFloat(width), edge + 115 * scale, accuracy: 3)
            XCTAssertEqual(first.midY * CGFloat(height), 200 * scale, accuracy: 3)
            let last = try XCTUnwrap(slots.last)
            XCTAssertEqual(last.midY * CGFloat(height), 476 * scale, accuracy: 3)
        }
    }

    func testSingletonReviewFixtureHasVisibleIconsWithoutInventedQuantities() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sample-backpack-grid", withExtension: "png", subdirectory: "Fixtures"))
        let bytes = try Data(contentsOf: url)
        let image = try XCTUnwrap(BackpackGrid.uprightImage(in: bytes))
        let slots = await BackpackGrid.slots(in: bytes)
        XCTAssertEqual(slots.count, 8)
        let first = try XCTUnwrap(slots.first)
        let rect = CGRect(x: first.minX * CGFloat(image.width), y: first.minY * CGFloat(image.height),
                          width: first.width * CGFloat(image.width), height: first.height * CGFloat(image.height))
        let crop = try XCTUnwrap(image.cropping(to: rect))
        let reading = try await BackpackSlot.read(crop)
        XCTAssertNotNil(reading)
        XCTAssertNil(reading?.quantity)
    }

    func testBackpackSlotImageAppliesCaptureOrientationAtFullResolution() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 144, height: 256, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let raw = try XCTUnwrap(context.makeImage())
        let bytes = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(bytes as CFMutableData,
            UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, raw,
            [kCGImagePropertyOrientation: CGImagePropertyOrientation.right.rawValue] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let image = try XCTUnwrap(BackpackGrid.uprightImage(in: bytes as Data))
        XCTAssertEqual(image.width, raw.height)
        XCTAssertEqual(image.height, raw.width)
    }

    func testBackpackShortcutAndSetupRequirementsNeverCountAsBagStacks() {
        let hud = ScreenshotText(lines: ["Backpack", "Planetmaker", "Travel to a new island"])
        XCTAssertNil(hud.suggestedSubject)
        let setup = ["Vignette", "• Setup Checklist", "Garden gate × 2", "Not Set Up", "Bag"]
        let card = ScreenshotText(lines: setup, confident: setup)
        XCTAssertEqual(card.suggestedSubject, .setup)
        XCTAssertTrue(card.automaticStacks().isEmpty)
        XCTAssertEqual(ScreenshotText(lines: ["Rotate 90°", "Confirm", "Exit"]).suggestedSubject, .placement)
        XCTAssertEqual(ScreenshotText(lines: ["Current Area", "Stop Tracking"]).suggestedSubject, .quest)
        for lines in [["• Other", "Default", "154"], ["• Consumables", "52"]] {
            let bag = ScreenshotText(lines: lines, confident: lines)
            XCTAssertEqual(bag.suggestedSubject, .inventory)
            XCTAssertFalse(bag.hasAutomaticCounts)
        }
        XCTAssertEqual(ScreenshotText(lines: ["UID: 12345", "Story"]).snippets, ["Story"])
    }

    func testSharedScreenshotsStayTogetherAcrossLaunchesUntilRemoved() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sample-crop-bag", withExtension: "png", subdirectory: "Fixtures"))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let inbox = SharedScreenshots(directory: folder)
        let staging = try inbox.begin()
        try inbox.copy(url, to: staging, index: 10)
        XCTAssertTrue(try inbox.pending().isEmpty)
        let unreadable = folder.appendingPathComponent("unreadable.png")
        try Data("invalid picture".utf8).write(to: unreadable)
        XCTAssertThrowsError(try inbox.copy(unreadable, to: staging, index: 4))
        try inbox.copy(url, to: staging, index: 2, suggestedName: "1700000000000.jpg")
        try inbox.copy(url, to: staging, index: 3, suggestedName: "1700000123000.png")
        try inbox.finish(staging)
        let reopened = SharedScreenshots(directory: folder)
        let batch = try XCTUnwrap(reopened.pending().first)
        XCTAssertEqual(batch.pictures.map(\.lastPathComponent), ["2.1700000000000", "3.1700000123000", "10"])
        XCTAssertEqual(batch.pictures.map { SharedScreenshots.albumDate($0.pathExtension) },
                       [Date(timeIntervalSince1970: 1700000000), Date(timeIntervalSince1970: 1700000123), nil])
        XCTAssertNil(SharedScreenshots.albumDate("IMG_0030.jpg"))
        XCTAssertEqual(try Data(contentsOf: batch.pictures[0]), try Data(contentsOf: url))
        try reopened.remove(batch)
        XCTAssertTrue(try inbox.pending().isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testShortcutScreenshotUsesTheSamePrivateInbox() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sample-crop-bag", withExtension: "png", subdirectory: "Fixtures"))
        let bytes = try Data(contentsOf: url)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let inbox = SharedScreenshots(directory: folder)
        XCTAssertThrowsError(try inbox.enqueue(Data("invalid image".utf8), suggestedName: "broken.png"))
        XCTAssertTrue(try inbox.pending().isEmpty)
        try inbox.enqueue(bytes, suggestedName: "1700000000000.png")
        let batch = try XCTUnwrap(SharedScreenshots(directory: folder).pending().first)
        let saved = try XCTUnwrap(batch.pictures.first)
        XCTAssertEqual(saved.lastPathComponent, "0.1700000000000")
        XCTAssertEqual(try Data(contentsOf: saved), bytes)
    }

    func testAlbumScreenshotUsesTheConfirmedDateForAConfidentStack() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "1797336000000", withExtension: "png", subdirectory: "Fixtures"))
        let bytes = try Data(contentsOf: url)
        let reading = try await ScreenshotText.read(bytes)
        XCTAssertEqual(reading.suggestedSubject, .inventory)
        XCTAssertEqual(reading.counts.map(\.quantity), [12], "Recognized snippets: \(reading.snippets)")
        XCTAssertNil(ScreenshotText.captureTime(bytes))
        let confirmedDate = try XCTUnwrap(SharedScreenshots.albumDate(url.lastPathComponent))

        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "fixture"))
        let grade = CropGrade(id: "crop.wheat", itemID: "41", name: "Wheat")
        let journal = PlayGoalJournal()
        // Vision can transcribe the right text with different confidence across system versions.
        let recognized = reading.snippets
        let confidentReading = ScreenshotText(lines: recognized, confident: recognized)
        let result = try await journal.applyScreenshot(confidentReading, grades: [grade], takenAt: confirmedDate, in: scope)
        let update = try XCTUnwrap(result)
        XCTAssertEqual(update.applied.map(\.quantity), [12])
        XCTAssertEqual(update.applied.first?.observedAt, Date(timeIntervalSince1970: 1797336000))
    }

    @MainActor
    func testShareProviderCopiesAnAvailableImageRepresentationWithoutReencoding() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sample-crop-bag", withExtension: "png", subdirectory: "Fixtures"))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let inbox = SharedScreenshots(directory: folder)
        let staging = try inbox.begin()
        let provider = NSItemProvider()
        provider.suggestedName = "1700000000000.png"
        provider.registerFileRepresentation(forTypeIdentifier: UTType.heic.identifier, fileOptions: [], visibility: .all) { reply in
            reply(nil, false, CocoaError(.fileReadNoSuchFile))
            return nil
        }
        provider.registerFileRepresentation(forTypeIdentifier: UTType.png.identifier, fileOptions: [], visibility: .all) { reply in
            reply(url, false, nil)
            return nil
        }
        let copied = await inbox.copy(provider, to: staging, index: 0)
        XCTAssertTrue(copied)
        XCTAssertTrue(try inbox.pending().isEmpty)
        try inbox.finish(staging)
        let batch = try XCTUnwrap(inbox.pending().first)
        XCTAssertEqual(batch.pictures.map(\.lastPathComponent), ["0.1700000000000"])
        let picture = try XCTUnwrap(batch.pictures.first)
        XCTAssertEqual(try Data(contentsOf: picture), try Data(contentsOf: url))
    }

    func testAutoReadOnlyAppliesUniqueNewerStacksAndUndoRespectsLaterEdits() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "fixture"))
        let journal = PlayGoalJournal()
        let time = Date(timeIntervalSince1970: 3600)
        let grades = ["Wheat", "Pear", "Pear", "Apple", "Bean", "Plum"].enumerated().map {
            CropGrade(id: "crop.\($0.offset)", itemID: String($0.offset), name: $0.element)
        }
        let lines = ["Inventory", "Wheat × 12", "Pear x 9", "Apple x 3", "Bean × 2", "Plum × 8"]
        let text = ScreenshotText(lines: lines + ["Bean × 5"], confident: Array(lines.dropLast()))
        XCTAssertFalse(ScreenshotText(lines: lines).hasAutomaticCounts)
        XCTAssertTrue(text.hasAutomaticCounts)
        let original = try await journal.recordCrop(itemID: "3", name: "Apple", quantity: 7, in: scope, now: time)
        let result = try await journal.applyScreenshot(text, grades: grades, takenAt: time, in: scope)
        let update = try XCTUnwrap(result)
        XCTAssertEqual(update.applied.map(\.quantity), [12])
        XCTAssertEqual(update.applied.first?.origin, .automaticScreenshot)
        let duplicate = try await journal.applyScreenshot(text, grades: grades, takenAt: time, in: scope)
        XCTAssertNil(duplicate)
        try await journal.undoScreenshot(update)
        let restored = try await journal.read(scope)
        XCTAssertEqual(restored.cropBag, original.cropBag)
        let again = try await journal.applyScreenshot(text, grades: grades, takenAt: time, in: scope)
        try await journal.recordCrop(itemID: "0", name: "Wheat", quantity: 2, in: scope)
        do {
            try await journal.undoScreenshot(XCTUnwrap(again))
            XCTFail("Undo replaced a later correction")
        } catch PlayGoalJournal.InputError.changedPlan {}
    }

    func testOneBatchTimeLeavesOverlappingStacksForReviewAndUndoIsPerPicture() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "fixture"))
        let journal = PlayGoalJournal()
        let time = Date(timeIntervalSince1970: 3600)
        let grades = ["Wheat", "Pear", "Apple"].enumerated().map {
            CropGrade(id: "crop.\($0.offset)", itemID: String($0.offset), name: $0.element)
        }
        func photo(_ first: String, _ second: String) -> PlayGoalJournal.ScreenshotInventory {
            let lines = ["Inventory", first, second]
            return .text(ScreenshotText(lines: lines, confident: lines))
        }
        let wheat = BackpackSlot(sample: Data(repeating: 100, count: 240), quantity: 10, confident: true)
        let older = try await journal.identifySlot(wheat, name: "", grade: grades[0], quantity: 3,
                                                   replacing: nil, in: scope, takenAt: time)
        let result = try await journal.applyScreenshotBatch(
            [photo("Wheat × 12", "Pear × 4"), .slots([wheat]), photo("Apple × 2", "Story")],
            grades: grades, takenAt: time.addingTimeInterval(60), in: scope)
        XCTAssertEqual(result.map(\.repeatedStacks), [["Wheat"], ["Wheat"], []])
        let first = try XCTUnwrap(result[0].update)
        XCTAssertNil(result[1].update)
        let second = try XCTUnwrap(result[2].update)
        XCTAssertEqual(first.applied.map(\.itemID), ["1"])
        XCTAssertEqual(second.applied.map(\.itemID), ["2"])
        let combined = try await journal.read(scope)
        XCTAssertEqual(combined.cropBag.first { $0.itemID == "0" }, older.cropBag.first)
        try await journal.undoScreenshot(first)
        let remaining = try await journal.read(scope)
        XCTAssertEqual(remaining.cropBag.filter { $0.itemID != "0" }, second.applied)
    }

    func testUnreadableRepeatInAnotherPicturePreventsAutomaticUpdate() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "one"))
        let journal = PlayGoalJournal()
        let time = Date(timeIntervalSince1970: 3600)
        let sample = Data(repeating: 100, count: 240)
        let clear = BackpackSlot(sample: sample, quantity: 12, confident: true)
        let unreadable = BackpackSlot(sample: sample, quantity: nil, confident: false)
        let earlier = try await journal.identifySlot(clear, name: "Fixture pear", grade: nil, quantity: 3,
                                                     replacing: nil, in: scope, takenAt: time)
        let results = try await journal.applyScreenshotBatch([.slots([clear]), .slots([unreadable])], grades: [],
                                                              takenAt: time.addingTimeInterval(60), in: scope)
        XCTAssertEqual(results.map(\.repeatedStacks), [["Fixture pear"], ["Fixture pear"]])
        XCTAssertTrue(results.allSatisfy { $0.update == nil })
        let current = try await journal.read(scope)
        XCTAssertEqual(current.namedStacks, earlier.namedStacks)
    }

    func testPlayerCanChooseBetweenCloseTaughtIconsWithoutDuplicatingItem() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "one"))
        let journal = PlayGoalJournal()
        let time = Date(timeIntervalSince1970: 3600)
        func icon(_ color: UInt8) -> BackpackSlot {
            BackpackSlot(sample: Data(repeating: color, count: 240), quantity: 6, confident: true)
        }
        _ = try await journal.identifySlot(icon(100), name: "Fixture blue", grade: nil, quantity: 2,
                                           replacing: nil, in: scope, takenAt: time)
        let before = try await journal.identifySlot(icon(104), name: "Fixture green", grade: nil, quantity: 3,
                                                    replacing: nil, in: scope, takenAt: time)
        let unclear = icon(102)
        XCTAssertNil(unclear.match(in: before.namedStacks))
        XCTAssertEqual(unclear.matchingCandidates(in: before.namedStacks).count, 2)
        let chosen = try XCTUnwrap(before.namedStacks.first { $0.label == "Fixture green" })
        let date = time.addingTimeInterval(60)
        let automatic = try await journal.applySlots([unclear], takenAt: date, in: scope)
        XCTAssertNil(automatic)
        let after = try await journal.identifySlot(unclear, name: "", grade: nil, quantity: 6,
                                                   replacing: nil, choosingTaught: chosen, in: scope, takenAt: date)
        XCTAssertEqual(after.namedStacks.count, 2)
        XCTAssertEqual(after.namedStacks.first { $0.itemID == chosen.itemID }?.quantity, 6)
        XCTAssertEqual(after.namedStacks.first { $0.label == "Fixture blue" }?.quantity, 2)
    }

    func testInventoryImportKeepsPrivateOriginalOncePerBook() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "one"))
        let other = PlayGoalScope(journalID: UUID(), role: try XCTUnwrap(scope.role))
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sample-backpack-grid", withExtension: "png", subdirectory: "Fixtures"))
        let bytes = try Data(contentsOf: url)
        let time = Date(timeIntervalSince1970: 3600)
        let first = try await book.keepInventoryOriginal(bytes, in: scope, captured: time, place: nil)
        let repeatPage = try await book.keepInventoryOriginal(bytes, in: scope, captured: nil, place: nil)
        XCTAssertEqual(first, repeatPage)
        XCTAssertEqual(first.happenedAt, time)
        XCTAssertFalse(first.allowsRecall)
        let pages = try await book.pages(in: scope)
        let otherPages = try await book.pages(in: other)
        XCTAssertEqual(pages, [first])
        XCTAssertTrue(otherPages.isEmpty)
        let original = try await book.picture(try XCTUnwrap(first.pictures.first), on: first, in: scope, forAssistant: false)
        XCTAssertEqual(original, bytes)
    }

    func testCatalogueComparisonPrefersIdenticalArtworkInSyntheticCrop() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sample-backpack-grid", withExtension: "png", subdirectory: "Fixtures"))
        let bytes = try Data(contentsOf: url)
        let image = try XCTUnwrap(BackpackGrid.uprightImage(in: bytes))
        let slots = await BackpackGrid.slots(in: bytes)
        func icon(_ index: Int) throws -> CGImage {
            let rect = slots[index].applying(.init(scaleX: CGFloat(image.width), y: CGFloat(image.height)))
            return try XCTUnwrap(image.cropping(to: rect))
        }
        let slot = try icon(0)
        func artwork(_ icon: CGImage) throws -> CGImage {
            let w = CGFloat(icon.width), h = CGFloat(icon.height)
            return try XCTUnwrap(icon.cropping(to: CGRect(x: w * 0.18, y: h * 0.12, width: w * 0.64, height: h * 0.58)))
        }
        let same = await BackpackSlot.catalogueDistance(slot: slot, thumbnail: try artwork(slot))
        let different = await BackpackSlot.catalogueDistance(slot: slot, thumbnail: try artwork(icon(1)))
        XCTAssertLessThan(try XCTUnwrap(same), try XCTUnwrap(different))
    }

    func testScreenshotHeadingsSuggestContextWithoutTreatingHUDAsInventory() {
        let photo = ScreenshotText(lines: ["18:54", "A bag by the river", "× 12"])
        XCTAssertNil(photo.suggestedSubject)
        let bag = ScreenshotText(lines: [" INVENTAR ", "Beere × 12", "Beere × 12", "  "])
        XCTAssertEqual(bag.suggestedSubject, .inventory)
        XCTAssertEqual(bag.snippets, ["INVENTAR", "Beere × 12"])
        XCTAssertEqual(ScreenshotText(lines: ["Bag", "Blueprint", "Locked"]).suggestedSubject, .blueprint)
        XCTAssertEqual(ScreenshotText(lines: ["Einstellungen"]).suggestedSubject, .settings)
    }

    func testReviewedCropStacksCommitTogetherAcrossGradesAndRelaunch() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let journal = PlayGoalJournal(file: file)
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "fixture"))
        let captured = Date(timeIntervalSince1970: 3600)
        let later = captured.addingTimeInterval(60)
        let counts: [(String, String?, Int)] = [("41", "Wheat", 12), ("42", "Wheat", 0)]
        let initial = try await journal.recordCrop(itemID: "44", name: "Pear", quantity: 3, in: scope, now: later)
        let saved = try await journal.recordCrops(counts, in: scope, now: later, screenshotTakenAt: captured)
        XCTAssertEqual(saved.cropBag.first { $0.itemID == "44" }, initial.cropBag.first)
        let wheat = saved.cropBag.filter { $0.name == "Wheat" }
        XCTAssertEqual(wheat.map(\.quantity), [12, 0])
        XCTAssertTrue(wheat.allSatisfy { $0.observedAt == captured && $0.origin == .screenshot })
        let revised = try await journal.recordCrops([("41", nil, 11), ("42", nil, 1)],
                                                    in: scope, now: later, screenshotTakenAt: captured)
        XCTAssertEqual(revised.cropBag.filter { $0.name == "Wheat" }.map(\.quantity), [11, 1])
        do {
            try await journal.recordCrops([("41", nil, 2), ("44", nil, 8)], in: scope,
                                          now: later, screenshotTakenAt: captured)
            XCTFail("An older image must not change even the first stack when another row is stale.")
        } catch PlayGoalJournal.InputError.supersededCount {}
        do {
            try await journal.recordCrops([("41", nil, 2), (" 41 ", nil, 9)], in: scope)
            XCTFail("The same grade cannot be counted twice.")
        } catch PlayGoalJournal.InputError.invalidBagCount {}
        let reopened = try await PlayGoalJournal(file: file).read(scope)
        XCTAssertEqual(reopened, revised)
    }

    func testScreenshotCountIsReviewedAndCannotReplaceANewerCount() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sample-crop-bag", withExtension: "png", subdirectory: "Fixtures"))
        let text = try await ScreenshotText.read(Data(contentsOf: url))
        let suggestions = text.counts
        XCTAssertTrue(text.matches("  wheat  12 "))
        XCTAssertFalse(text.matches("wheat riverbank"))
        XCTAssertFalse(text.matches("   "))
        XCTAssertTrue(text.names.contains("Wheat"), "\(text.names)")
        XCTAssertEqual(ScreenshotText.name("  Blue fin × 14 "), "Blue fin")
        XCTAssertEqual(ScreenshotText.name("Box 12"), "Box 12")
        XCTAssertNil(ScreenshotText.name("× 14"))
        XCTAssertNil(ScreenshotText.name("12/20"))
        XCTAssertTrue(suggestions.contains { $0.quantity == 12 }, "\(suggestions)")
        XCTAssertEqual(ScreenshotCount.candidate("× 0")?.quantity, 0)
        for ambiguous in ["Wheat 12/24", "x1.5", "Box12", "-2", "Level 12"] {
            XCTAssertNil(ScreenshotCount.candidate(ambiguous))
        }

        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "fixture"))
        let captured = Date(timeIntervalSince1970: 3600)
        let later = captured.addingTimeInterval(60)
        let empty = try await journal.read(scope)
        XCTAssertTrue(empty.cropBag.isEmpty)
        let saved = try await journal.recordCrop(itemID: "41", name: "Wheat", quantity: 11,
                                                 in: scope, now: later, screenshotTakenAt: captured)
        XCTAssertEqual(saved.cropBag.first?.quantity, 11)
        XCTAssertEqual(saved.cropBag.first?.observedAt, captured)
        XCTAssertEqual(saved.cropBag.first?.origin, .screenshot)
        XCTAssertTrue(saved.bagReport.contains("confirmed screenshot"))
        _ = try await journal.recordCrop(itemID: "41", name: "Wheat", quantity: 0, in: scope, now: later)
        for stale in [captured, later] {
            do {
                _ = try await journal.recordCrop(itemID: "41", name: "Wheat", quantity: 12,
                                                 in: scope, now: later, screenshotTakenAt: stale)
                XCTFail("An older or same-time screenshot replaced a manual correction")
            } catch PlayGoalJournal.InputError.supersededCount {}
        }
        let retained = try await journal.read(scope)
        XCTAssertEqual(retained.cropBag.first?.quantity, 0)
        XCTAssertNil(retained.cropBag.first?.origin)
    }

    func testAssistantRecordsOneWholeCropReportOrLeavesTheBagAlone() async throws {
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "fixture"))
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal)
        let catalogue = try await session.catalogue()
        let report = try await session.changeBag(action: "record", itemID: "41", name: "Wheat", quantity: 3,
                                                 additionalCounts: [("42", "Pear", 0), ("43", nil, 2)])
        XCTAssertTrue(report.contains("Pear [42] · 0 counted"), report)
        let initial = try await journal.read(scope)
        XCTAssertEqual(initial.cropBag.count, 3)
        XCTAssertEqual(Set(initial.cropBag.map(\.observedAt)).count, 1)
        for invalid in [
            #"{"action":"record","item_id":"41","quantity":8,"additional_counts":[{"item_id":" 41 ","quantity":1}]}"#,
            #"{"action":"record","item_id":"41","quantity":8,"additional_counts":[{"item_id":"42","quantity":-1}]}"#,
            #"{"action":"record","item_id":"41","quantity":8,"additional_counts":[{"item_id":"42","quantity":1.5}]}"#,
            #"{"action":"record","item_id":"41","quantity":8,"recipe_goal_id":"154BED84-AE23-4B9D-A1D1-E8B6556E8ADD","additional_counts":[{"item_id":"42","quantity":1}]}"#,
            #"{"action":"record","item_id":"41","quantity":8,"additional_counts":[{"item_id":"42","quantity":1,"action":"forget"}]}"#,
            #"{"action":"forget","item_id":"41","additional_counts":[{"item_id":"42","quantity":1}]}"#
        ] {
            do {
                _ = try await catalogue.reply("change_crop_bag", argumentsJSON: invalid)
                XCTFail("Accepted invalid batch \(invalid)")
            } catch {}
            let unchanged = try await journal.read(scope)
            XCTAssertEqual(unchanged, initial)
        }
        let revised = try await catalogue.reply("change_crop_bag", argumentsJSON:
            #"{"action":"record","item_id":"41","quantity":8,"additional_counts":[{"item_id":"42","quantity":1}]}"#)
        XCTAssertTrue(revised.text.contains("Wheat [41] · 8 counted"), revised.text)
        XCTAssertTrue(revised.text.contains("Pear [42] · 1 counted"), revised.text)
        let latest = try await journal.read(scope)
        XCTAssertEqual(latest.cropBag.first { $0.itemID == "43" }, initial.cropBag.first { $0.itemID == "43" })
        XCTAssertTrue(latest.cropBag.allSatisfy { $0.origin == nil })
        await session.close()
    }

    func testReopenedPlanetBagAndLocalAssistantUseTheSameDatedSurplus() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("plan.json")
        let journal = PlayGoalJournal(file: file)
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "fixture"))
        let date = Date(timeIntervalSinceNow: -90)
        let board = CropBoard(observedAt: date, rowsSeen: 1, offers: [.init(itemID: "41", code: "Hill", unitPrice: 21, name: "Wheat")])
        let shop = HomeShopReading(observedAt: date, endsAt: date.addingTimeInterval(3600),
                                   bids: [.init(itemID: "41", name: "Wheat", unitPrice: 17)], board: board)
        let stored = try await journal.recordCrop(itemID: "41", name: "Wheat", quantity: 10, in: scope, now: date)
        XCTAssertEqual(stored.cropBag.first?.observedAt, date)
        let reopened = PlayGoalJournal(file: file)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: reopened, homeShop: shop)
        let reply = try await session.reply("plan_bag_sale", keep: ["41": 4])
        let sale = reply.text
        let update = try XCTUnwrap(reply.nextPriceChange)
        XCTAssertEqual(update.timeIntervalSince1970, date.addingTimeInterval(3600).timeIntervalSince1970.rounded(.up))
        for expected in ["Check buyer Hill", "Total: 126 Dough", "10 counted · keep 4 · 6 available", date.ISO8601Format()] {
            XCTAssertTrue(sale.contains(expected), sale)
        }
        let list = try await session.answer("get_crop_bag")
        XCTAssertEqual(list, stored.bagReport)
        let zero = try await session.changeBag(action: "record", itemID: "41", quantity: 0)
        XCTAssertTrue(zero.contains("Wheat [41] · 0 counted"))
        let empty = try await session.changeBag(action: "forget", itemID: "41")
        XCTAssertTrue(empty.contains("No crop counts"))
        await session.close()
    }

    func testRecordedSurplusUsesCurrentHomeBidsWhenBuyerBoardCannotBeCompared() async throws {
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "fixture"))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let observed = now.addingTimeInterval(-90)
        let deadline = now.addingTimeInterval(60)
        var board = CropBoard(observedAt: observed, rowsSeen: 1, offers: [
            .init(itemID: "41", code: "OldBuyer", unitPrice: 21, name: "Wheat"),
        ])
        board.endsAt = now
        let plan = try await journal.recordCrop(itemID: "41", name: "Wheat", quantity: 10, in: scope, now: observed)

        for savedBoard in [board, nil] {
            let shop = HomeShopReading(observedAt: observed, endsAt: deadline,
                bids: [.init(itemID: "41", name: "Wheat", unitPrice: 17)], board: savedBoard)
            let sale = plan.bagSaleAdvice(using: shop, keep: ["41": 4], at: now, targetDough: 40)
            XCTAssertTrue(sale.text.contains("Only home bids are included"), sale.text)
            XCTAssertTrue(sale.text.contains("Total: 51 Dough"), sale.text)
            XCTAssertTrue(sale.text.contains("10 counted · keep 4 · 6 available"), sale.text)
            XCTAssertTrue(sale.text.contains(deadline.ISO8601Format()), sale.text)
            XCTAssertNil(sale.visitCode)
            XCTAssertNil(sale.backupVisitCode)
            XCTAssertFalse(sale.text.contains("OldBuyer"), sale.text)
            let expired = plan.bagSaleAdvice(using: shop, keep: ["41": 4], at: deadline, targetDough: 40)
            XCTAssertTrue(expired.text.contains("Refresh"), expired.text)
            XCTAssertFalse(expired.text.contains("51 Dough"), expired.text)
        }
    }

    func testReserveAndShopIdentityBoundaries() async throws {
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "a"))
        let date = Date.now
        let shop = HomeShopReading(observedAt: date, endsAt: date.addingTimeInterval(300),
            bids: [.init(itemID: "42", name: "41", unitPrice: 30)], board: CropBoard(observedAt: date, rowsSeen: 0, offers: []))
        let plan = try await journal.recordCrop(itemID: "41", name: "Wheat", quantity: 7, in: scope)
        XCTAssertTrue(plan.bagSale(using: shop).contains("no confirmed bid"))
        XCTAssertFalse(plan.bagSale(using: shop).contains("210 Dough"))
        XCTAssertTrue(plan.bagSale(using: nil, keep: ["41": 10]).contains("No recorded surplus"))
        XCTAssertTrue(plan.bagSale(using: nil).contains("Home crop bids"))
        XCTAssertTrue(plan.bagSale(using: shop, keep: ["42": 1]).contains("Use recorded crop IDs"))
        for other in [PlayGoalScope.personal, .init(journalID: UUID(), role: scope.role!),
                      .init(journalID: scope.journalID!, role: .init(uid: "1", server: "b"))] {
            let isolated = try await journal.read(other)
            XCTAssertTrue(isolated.cropBag.isEmpty)
        }
        let personal = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal, homeShop: shop)
        let choices = try await personal.questions()
        XCTAssertFalse(choices.contains { $0.id == "plan_bag_sale" || $0.id == "get_crop_bag" })
        await personal.close()
    }
}
