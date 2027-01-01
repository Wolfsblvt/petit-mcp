import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import PlanetCore
@testable import PlanetTools

final class MemoryBookTests: XCTestCase {
    func testPrivateGoalMomentCanResumeAndStaysLinkedWhenTheGoalReopens() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "fixture"))
        let goal = PlayGoal(title: "Lantern path", completed: true)
        try await journal.save(goal, in: scope)
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        try await book.keepDraft(id: UUID(), replacing: nil, in: scope, pictures: [png],
                                 allowsRecall: false, goalID: goal.id)

        let reopened = MemoryBook(directory: directory)
        let drafts = try await reopened.drafts(in: scope)
        let draft = try XCTUnwrap(drafts.first)
        let goalID = try XCTUnwrap(draft.draftGoalID)
        let page = try await reopened.finishDraft(draft, in: scope)
        try await journal.linkJournalPage(page.id, to: goalID, in: scope)
        let plan = try await journal.setCompleted(false, id: goalID, in: scope)
        let backlinks = try await journal.goalsReferencingJournalPage(page.id)
        let playerLink = try await reopened.linkedPage(page.id, from: scope, forAssistant: false)
        let assistantLink = try await reopened.linkedPage(page.id, from: scope)

        XCTAssertTrue(plan.goals.first?.isOpen == true)
        XCTAssertEqual(plan.goals.first?.supportingJournalPageIDs, [page.id])
        XCTAssertEqual(backlinks.map(\.goal.id), [goal.id])
        XCTAssertEqual(backlinks.map(\.scope), [scope])
        XCTAssertEqual(playerLink?.page.pictures, page.pictures)
        XCTAssertFalse(page.pictures.isEmpty)
        XCTAssertNil(page.draftGoalID)
        XCTAssertNil(assistantLink)
    }

    func testIdeaKeepsItsKindBesideThePlaceAcrossMoveAndRestore() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "fixture"))
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let memory = try await book.save(id: UUID(), in: scope, playerText: "Sat by the river.",
                                         pictures: [png], place: "River bench")
        let draft = try await book.keepDraft(id: UUID(), replacing: nil, in: scope, title: "Willow lantern",
                                             playerText: "Try a warm light.", pictures: [png], place: "River bench", idea: true)
        let idea = try await book.finishDraft(draft, in: scope)
        let personalIdea = try await book.save(id: UUID(), in: scope, playerText: "My private sketch.",
                                               allowsRecall: false, idea: .open)
        let ideaOnly = try await book.save(id: UUID(), in: scope, title: "Lanterns at Old bridge",
                                           playerText: "Try a warm lantern path.", place: "Old bridge", idea: .open)
        let privateIdeaOnly = try await book.save(id: UUID(), in: scope, title: "A private bridge sketch",
                                                  playerText: "Keep the surprise to myself.", allowsRecall: false,
                                                  place: "Old bridge", idea: .open)
        let plan = idea.goalDraft()
        XCTAssertEqual(plan.journalPageID, idea.id)
        XCTAssertFalse(plan.completed)

        let saved = try await book.pages(in: scope)
        let story = try XCTUnwrap(JournalPlaceStory(named: "River bench", in: saved))
        XCTAssertEqual(story.pictures.map(\.page.id), [memory.id])
        XCTAssertEqual(story.ideas.map(\.id), [idea.id])
        let ideaOnlyStory = try XCTUnwrap(JournalPlaceStory(named: "Old bridge", in: saved))
        XCTAssertTrue(ideaOnlyStory.pages.isEmpty)
        XCTAssertTrue(ideaOnlyStory.pictures.isEmpty)
        XCTAssertEqual(Set(ideaOnlyStory.ideas.map(\.id)), Set([ideaOnly.id, privateIdeaOnly.id]))
        let landmarks = try await book.landmarks(in: scope)
        XCTAssertEqual(landmarks.first?.featuredPage.id, memory.id)
        XCTAssertEqual(MemoryBook.albumPages(from: saved, includePrivate: true, within: nil), [memory])

        let done = try await book.setIdeaDone(idea, in: scope, done: true)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: PlayGoalJournal(), memories: book)
        let tools = try await session.catalogue()
        let reply = try await tools.reply("search_journal_pages",
                                          argumentsJSON: #"{"place":"River bench","ideas_only":true}"#)
        XCTAssertEqual(reply.pageIDs, [idea.id])
        XCTAssertEqual(reply.placeStoryPageID, idea.id)
        XCTAssertEqual(reply.placeStoryName, "River bench")
        XCTAssertTrue(reply.text.contains("Idea · Done"))
        let plain = try await tools.reply("search_journal_pages", argumentsJSON: #"{"query":"lantern"}"#)
        XCTAssertTrue(plain.pageIDs.isEmpty)
        XCTAssertTrue(plain.text.contains("Matching ideas the player also kept: 2"), plain.text)
        let quiet = try await tools.reply("search_journal_pages", argumentsJSON: #"{"query":"private sketch"}"#)
        XCTAssertFalse(quiet.text.contains("ideas_only"), quiet.text)
        let allIdeas = try await book.recall("", in: scope, ideasOnly: true)
        XCTAssertEqual(Set(allIdeas.map(\.id)), Set([done.id, ideaOnly.id]))
        XCTAssertFalse(allIdeas.contains { $0.id == privateIdeaOnly.id })
        let recalledMemories = try await book.recall("", in: scope)
        XCTAssertEqual(recalledMemories, [memory])
        await session.close()

        let backup = try await book.backup(done, in: scope)
        let restored = MemoryBook(directory: directory.appendingPathComponent("restore"))
        let preview = try await restored.preview(backup, in: scope)
        try await restored.restore(preview, in: scope)
        let imported = try await restored.pages(in: scope)
        XCTAssertEqual(imported, [done])
        try await book.move(done, from: scope, to: .personal)
        let moved = try await book.pages(in: .personal)
        XCTAssertEqual(moved, [done])
        XCTAssertNil(personalIdea.goalDraft().journalPageID)
    }

    func testSavedPageScopesSurviveReopenAndExcludeDraftOnlyBooks() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let draftScope = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "fixture"))
        let otherScope = PlayGoalScope(journalID: UUID(), role: .init(uid: "43", server: "fixture"))
        _ = try await book.keepDraft(id: UUID(), replacing: nil, in: draftScope, playerText: "Unsaved words")
        let page = try await book.save(id: UUID(), in: .personal, playerText: "Bakery corner")
        _ = try await book.save(id: UUID(), in: otherScope, playerText: "Lantern Cove")

        let reopened = MemoryBook(directory: directory)
        let scopes = try await reopened.savedPageScopes()
        XCTAssertEqual(Set(scopes), [.personal, otherScope])
        try await reopened.move(page, from: .personal, to: otherScope)
        let found = try await reopened.linkedPage(page.id, from: .personal)
        XCTAssertEqual(found?.scope, otherScope)

        _ = try await reopened.revise(page, in: otherScope, correction: "", allowsRecall: false)
        let stale = try await reopened.linkedPage(page.id, from: .personal)
        XCTAssertNil(stale)
    }

    func testPairedPostcardStripsImageMetadataAndReopensBothSides() async throws {
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let image = try MemoryBook.preview(png, pixels: 1200)
        let input = NSMutableData()
        let writer = try XCTUnwrap(CGImageDestinationCreateWithData(input as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil))
        let location: [String: Any] = [kCGImagePropertyGPSLatitude as String: 9.0, kCGImagePropertyGPSLatitudeRef as String: "N",
                                       kCGImagePropertyGPSLongitude as String: 1.0, kCGImagePropertyGPSLongitudeRef as String: "E"]
        let originalMetadata = [kCGImagePropertyGPSDictionary as String: location] as CFDictionary
        CGImageDestinationAddImage(writer, image, originalMetadata)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        func hasLocation(_ data: Data) -> Bool {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else { return false }
            return properties[kCGImagePropertyGPSDictionary as String] != nil
        }
        XCTAssertTrue(hasLocation(input as Data))

        let sender = try TravelingPostcard.Side(bytes: input as Data, caption: "My orchard")
        let received = try TravelingPostcard(file: TravelingPostcard(front: sender, reply: nil).file())
        XCTAssertFalse(hasLocation(received.front.picture))
        let paired = try received.replying(image: image, caption: "My bridge")
        let decoded = try TravelingPostcard(file: paired.file())
        XCTAssertEqual(decoded.front.caption, "My orchard")
        XCTAssertEqual(decoded.reply?.caption, "My bridge")
        XCTAssertNil(try TravelingPostcard(file: paired.frontOnly().file()).reply)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let page = try await book.savePostcard(decoded, id: UUID(), in: .personal)
        XCTAssertEqual(page.pictures.count, 2)
        XCTAssertFalse(page.allowsRecall)
        XCTAssertEqual(page.playerText, "")
        XCTAssertFalse(page.matches("", voice: .player))
        let reopened = try await MemoryBook(directory: directory).openPostcard(on: page, in: .personal)
        XCTAssertEqual(reopened.captions, paired.captions)
        let edited = try await book.revise(page, in: .personal, correction: "", allowsRecall: false, removingPictures: [1])
        XCTAssertNil(edited.postcard)
        XCTAssertEqual(edited.keptCardText, paired.readableCard)
    }

    func testTravelingInvitationSharesOnlyItsChosenTextAndReopensFromAPrivatePage() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let draft = try TravelingInvitation(kind: .decorating, title: "Bookshop for a witch",
                                             prompt: "Find a corner you would turn into a bookshop.")
        let offered = try TravelingInvitation(file: draft.file())
        let returned = try offered.replying("I picked the quiet spot by the pears.")
        XCTAssertEqual(try TravelingInvitation(file: returned.file()), returned)
        XCTAssertFalse(returned.invitationOnly().readableCard.contains("quiet spot"))
        XCTAssertThrowsError(try TravelingInvitation(file: Data(#"{"format":"planet-journal-traveling-recipe-1"}"#.utf8)))

        let page = try await book.save(id: UUID(), in: .personal, title: returned.title,
                                       allowsRecall: false, travelingInvitation: returned)
        let reopened = MemoryBook(directory: directory)
        let pages = try await reopened.pages(in: .personal)
        XCTAssertEqual(pages.first { $0.id == page.id }?.travelingInvitation, returned)
        XCTAssertTrue(page.matches("quiet spot", voice: .all))
        XCTAssertFalse(page.matches("quiet spot", voice: .player))
        let recall = try await reopened.recall("bookshop", in: .personal)
        XCTAssertTrue(recall.isEmpty)
    }

    func testNewPhotoKeepsTheEarlierReasonForAnOutingAtTheSamePlace() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let earlier = Date(timeIntervalSince1970: 1_767_225_600)
        let later = earlier.addingTimeInterval(86_400)
        let story = try await book.save(id: UUID(), in: .personal, title: "First sunset",
                                        playerText: "I moved the bench for the view.", happenedAt: earlier,
                                        place: "River bench")
        let photo = try await book.save(id: UUID(), in: .personal, title: "The following day",
                                        pictures: [png], happenedAt: later, place: "River bench")
        let pages = try await book.pages(in: .personal)
        let route = JournalOuting.suggest(mood: .unwind, minutes: 12, pages: pages, plan: nil)
        XCTAssertEqual(route.pageID, story.id)
        XCTAssertTrue(route.reason?.contains("I moved the bench for the view.") == true)

        try await book.revise(story, in: .personal, correction: "", allowsRecall: false)
        let visible = try await book.pages(in: .personal)
        let next = JournalOuting.suggest(mood: .unwind, minutes: 12, pages: visible, plan: nil)
        XCTAssertEqual(next.pageID, photo.id)
        XCTAssertFalse(next.reason?.contains("I moved the bench for the view.") == true)

        try await book.revise(photo, in: .personal, correction: "", allowsRecall: true,
                              firstWords: "Now that the lamp is fixed, I like this corner after dark.")
        let updated = try await book.pages(in: .personal)
        let revised = JournalOuting.suggest(mood: .unwind, minutes: 12, pages: updated, plan: nil)
        XCTAssertEqual(revised.pageID, photo.id)
        XCTAssertTrue(revised.reason?.contains("I like this corner after dark.") == true)
    }

    func testOutingUsesThePlayersReasonAndKeepsPrivatePlacesOutOfHints() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let bench = try await book.save(id: UUID(), in: .personal, title: "First sunset",
                                        playerText: "I moved the bench for the view.", place: "River bench")
        try await book.save(id: UUID(), in: .personal, playerText: "A private landmark.",
                            allowsRecall: false, place: "Hidden hollow")
        let pages = try await book.pages(in: .personal)
        let quiet = JournalOuting.suggest(mood: .unwind, minutes: 5, pages: pages, plan: nil)
        XCTAssertEqual(quiet.pageID, bench.id)
        XCTAssertTrue(quiet.opening.contains("River bench"))
        XCTAssertTrue(quiet.reason?.contains("I moved the bench for the view.") == true)
        XCTAssertFalse(quiet.hint.contains("River bench"))
        XCTAssertNil(quiet.optionalStep)

        let detour = JournalOuting.suggest(mood: .unwind, minutes: 15, pages: pages, plan: nil, reroll: 1)
        XCTAssertNil(detour.pageID)
        XCTAssertNotEqual(detour.opening, quiet.opening)
        XCTAssertNotNil(detour.optionalStep)
        XCTAssertFalse(detour.opening.contains("Hidden hollow"))

        let goals = PlayGoalJournal()
        let sighting = CreatureGuide.Sighting(habitat: "InlandRiver", shadow: .small,
                                              conditions: .init(weather: .rain, hour: 22))
        try await goals.save(sighting.goal(), in: .personal)
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: goals, memories: book)
        let tools = try await session.catalogue()
        let hint = try await tools.reply("suggest_journal_outing", argumentsJSON: #"{"mood":"unwind","minutes":5}"#)
        XCTAssertTrue(hint.pageIDs.isEmpty)
        XCTAssertFalse(hint.text.contains("River bench"))
        let reveal = try await tools.reply("suggest_journal_outing",
                                          argumentsJSON: #"{"mood":"unwind","minutes":5,"reveal_outing":true}"#)
        XCTAssertEqual(reveal.pageIDs, [bench.id])
        XCTAssertTrue(reveal.text.contains("River bench"))
        XCTAssertFalse(reveal.text.contains("Hidden hollow"))
        let clueHint = try await tools.reply("suggest_journal_outing", argumentsJSON: #"{"mood":"discover","minutes":3}"#)
        XCTAssertNil(clueHint.sighting)
        XCTAssertFalse(clueHint.text.contains(sighting.clues))
        let clue = try await tools.reply("suggest_journal_outing",
                                        argumentsJSON: #"{"mood":"discover","minutes":3,"reveal_outing":true}"#)
        XCTAssertEqual(clue.sighting, sighting)
        XCTAssertTrue(clue.pageIDs.isEmpty)

        let changed = expectation(forNotification: MemoryBook.recallDidChange, object: nil) {
            $0.object as? PlayGoalScope == .personal
        }
        changed.expectedFulfillmentCount = 2
        let corrected = try await book.revise(bench, in: .personal, correction: "I moved it out of the glare.",
                                               allowsRecall: true)
        let updated = try await tools.reply("suggest_journal_outing",
                                           argumentsJSON: #"{"mood":"unwind","minutes":5,"reveal_outing":true}"#)
        XCTAssertTrue(updated.text.contains("out of the glare"))
        XCTAssertFalse(updated.text.contains("I moved the bench for the view."))
        _ = try await book.revise(corrected, in: .personal, correction: "Keep it private.", allowsRecall: false)
        let hidden = try await tools.reply("suggest_journal_outing",
                                          argumentsJSON: #"{"mood":"unwind","minutes":5,"reveal_outing":true}"#)
        XCTAssertTrue(hidden.pageIDs.isEmpty)
        XCTAssertFalse(hidden.text.contains("River bench"))
        XCTAssertFalse(hidden.text.contains("out of the glare"))
        await fulfillment(of: [changed], timeout: 1)
        await session.close()
    }

    func testScreenshotImportRecoversOnlyOneMatchingDraftInTheSamePlace() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let book = MemoryBook(directory: directory)
        let expected = try await book.keepDraft(id: UUID(), replacing: nil, in: .personal,
            playerText: "Keep the old bridge", pictures: [original], happenedAt: Date(timeIntervalSince1970: 3600),
            allowsRecall: false, place: "Bridge", fromScreenshot: true)
        _ = try await book.keepDraft(id: UUID(), replacing: nil, in: .personal, playerText: "Ordinary draft",
                                     pictures: [original], place: "Bridge")
        let reopened = MemoryBook(directory: directory)
        let recovered = try await reopened.screenshotDraft(for: original, in: .personal, place: "Bridge")
        let elsewhere = try await reopened.screenshotDraft(for: original, in: .personal, place: "Garden")
        let planet = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "fixture"))
        let anotherBook = try await reopened.screenshotDraft(for: original, in: planet, place: "Bridge")
        XCTAssertEqual(recovered, expected)
        XCTAssertNil(elsewhere)
        XCTAssertNil(anotherBook)
        _ = try await reopened.keepDraft(id: UUID(), replacing: nil, in: .personal, playerText: "Second caption",
                                         pictures: [original], place: "Bridge", fromScreenshot: true)
        let ambiguous = try await reopened.screenshotDraft(for: original, in: .personal, place: "Bridge")
        XCTAssertNil(ambiguous)
    }

    func testPinnedViewFollowsItsPictureAfterRenamingAndEditingAPlace() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let first = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let fixture = try XCTUnwrap(Bundle.module.url(forResource: "sample-crop-bag", withExtension: "png", subdirectory: "Fixtures"))
        let reference = try Data(contentsOf: fixture)
        let page = try await book.save(id: UUID(), in: .personal, playerText: "This angle kept the bridge in view.",
                                       pictures: [first, reference], allowsRecall: false, place: "Old orchard")
        let pinned = try await book.revise(page, in: .personal, correction: "", allowsRecall: false,
                                          referencePicture: .select(1))
        XCTAssertEqual(pinned.referencePictureIndex, 1)
        let retried = try await book.save(id: page.id, in: .personal, playerText: page.playerText,
                                          pictures: [first, reference], allowsRecall: false, place: "Old orchard")
        XCTAssertEqual(retried, pinned)
        try await book.renamePlace("Old orchard", to: "Lantern bridge", in: .personal)
        let reopened = MemoryBook(directory: directory)
        let history = try await reopened.pages(in: .personal)
        let renamed = try XCTUnwrap(history.first)
        XCTAssertEqual(renamed.place, "Lantern bridge")
        let afterRemoval = try await reopened.revise(renamed, in: .personal, correction: "", allowsRecall: false,
                                                     removingPictures: [0])
        XCTAssertEqual(afterRemoval.referencePictureIndex, 0)
        XCTAssertFalse(afterRemoval.allowsRecall)
        let key = try XCTUnwrap(afterRemoval.pictures.first)
        let original = try await reopened.picture(key, on: afterRemoval, in: .personal, forAssistant: false)
        XCTAssertEqual(original, reference)
        let afterRemovingReference = try await reopened.revise(afterRemoval, in: .personal, correction: "",
                                                              allowsRecall: false, removingPictures: [0])
        XCTAssertNil(afterRemovingReference.referencePictureIndex)
    }

    @MainActor
    func testPlaceStoryOrdersPicturedPagesAndKeepsPrivatePicturesOutOfRecall() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let firstDate = try XCTUnwrap(PlanetReading.instant("2025-01-19T12:00:00Z"))
        let laterDate = try XCTUnwrap(PlanetReading.instant("2025-06-22T12:00:00Z"))
        let first = try await book.save(id: UUID(), in: .personal, playerText: "The view before the move.",
                                        pictures: [png], happenedAt: firstDate, place: "Bench")
        let later = try await book.save(id: UUID(), in: .personal, playerText: "The bench after the move.",
                                        pictures: [png], happenedAt: laterDate, place: "Bench")
        let saved = try await book.save(id: UUID(), in: .personal, playerText: "The view I kept to myself.",
                                        pictures: [png], allowsRecall: false, place: "Bench")
        _ = try await book.revise(later, in: .personal, correction: "", allowsRecall: true,
                                 referencePicture: .select(0))
        _ = try await book.save(id: UUID(), in: .personal, playerText: "Words only.", place: "Bench")
        _ = try await book.save(id: UUID(), in: .personal, pictures: [png], place: "Pond")
        try await book.renamePlace("Bench", to: "River bench", in: .personal)

        let pages = try await book.pages(in: .personal)
        let story = try XCTUnwrap(JournalPlaceStory(named: "Bench", in: pages))
        XCTAssertEqual(story.name, "River bench")
        XCTAssertEqual(story.pictures.map(\.page.id), [first.id, later.id, saved.id])
        XCTAssertEqual(story.pinnedIndex, 1)
        XCTAssertNil(story.pictures.last?.page.happenedAt)
        XCTAssertEqual(story.pictures.last?.page.date, saved.recordedAt)
        XCTAssertFalse(story.suggestsAnotherPicture(at: saved.recordedAt))
        XCTAssertTrue(story.suggestsAnotherPicture(at: saved.recordedAt.addingTimeInterval(120 * 86_400)))

        let printable = try await book.album(in: .personal, name: story.name, matching: pages, includePrivate: false,
                                             order: story.pages.filter(\.allowsRecall).map(\.id), voice: .player)
        let html = String(decoding: printable, as: UTF8.self)
        let earlier = try XCTUnwrap(html.range(of: first.playerText))
        let after = try XCTUnwrap(html.range(of: later.playerText))
        XCTAssertLessThan(earlier.lowerBound, after.lowerBound)
        XCTAssertFalse(html.contains(saved.playerText))

        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), memories: book)
        let tools = try await session.catalogue()
        let arguments = #"{"place":"Bench","pictures_only":true}"#
        let reply = try await tools.reply("search_journal_pages", argumentsJSON: arguments)
        XCTAssertEqual(reply.placeStoryPageID, later.id)
        XCTAssertEqual(reply.placeStoryName, "River bench")
        XCTAssertEqual(reply.pageIDs, [later.id, first.id])
        XCTAssertFalse(reply.text.contains("kept to myself"))
        let recalled = try await book.recall("", in: .personal)
        let recalledStory = try XCTUnwrap(JournalPlaceStory(named: "Bench", in: recalled))
        XCTAssertEqual(recalledStory.pictures.map(\.page.id), [first.id, later.id])

        for page in recalledStory.pages {
            try await book.revise(page, in: .personal, correction: "", allowsRecall: false)
        }
        let withdrawn = try await tools.reply("search_journal_pages", argumentsJSON: arguments)
        XCTAssertNil(withdrawn.placeStoryPageID)
        XCTAssertNil(withdrawn.placeStoryName)
        await session.close()
    }

    @MainActor
    func testIdeaOnlyPlaceSearchOffersCurrentRecallablePlaceRoute() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "place-route"))
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let sketch = try await book.save(id: UUID(), in: scope, title: "Lantern sketch",
                                         playerText: "Try a warm path by the old bridge.", pictures: [png],
                                         place: "Old bridge", idea: .open)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: PlayGoalJournal(), memories: book)
        let tools = try await session.catalogue()

        let recalled = try await tools.reply("search_journal_pages",
                                             argumentsJSON: #"{"place":"Old bridge","ideas_only":true}"#)
        XCTAssertEqual(recalled.placeStoryPageID, sketch.id)
        XCTAssertEqual(recalled.placeStoryName, "Old bridge")
        let visibleIdeas = try await book.recall("", in: scope, ideasOnly: true)
        let story = try XCTUnwrap(JournalPlaceStory(named: "Old bridge", in: visibleIdeas))
        XCTAssertTrue(story.pages.isEmpty)
        XCTAssertTrue(story.pictures.isEmpty)
        XCTAssertEqual(story.ideas.map(\.id), [sketch.id])

        try await book.revise(sketch, in: scope, correction: "", allowsRecall: false)
        let hidden = try await book.page(sketch.id, in: scope, forAssistant: true)
        XCTAssertNil(hidden)
        let withdrawn = try await tools.reply("search_journal_pages",
                                              argumentsJSON: #"{"place":"Old bridge","ideas_only":true}"#)
        XCTAssertNil(withdrawn.placeStoryPageID)
        XCTAssertNil(withdrawn.placeStoryName)
        await session.close()
    }

    func testMoveKeepsBothVoicesAndPicturesAndFollowsTheGoalLink() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let planet = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "fixture"))
        let other = PlayGoalScope(journalID: UUID(), role: .init(uid: "43", server: "fixture"))
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let page = try await book.save(id: UUID(), in: .personal, playerText: "Moved the bench",
                                      agentNote: "Caught the sunset", pictures: [png])
        let sharedPicture = try await book.save(id: UUID(), in: .personal, pictures: [png])
        let goalPageID = try XCTUnwrap(page.goalDraft().journalPageID)
        try await book.move(page, from: .personal, to: planet)

        let reopened = MemoryBook(directory: directory)
        let sourcePages = try await reopened.pages(in: .personal)
        let planetPages = try await reopened.pages(in: planet)
        let keptPicture = try await reopened.recalledPicture(on: sharedPicture.id, number: 1, in: .personal)
        let movedPicture = try await reopened.recalledPicture(on: goalPageID, number: 1, in: planet)
        let goalLink = try await reopened.linkedPage(goalPageID, from: .personal)
        let unrelatedLink = try await reopened.linkedPage(goalPageID, from: other)
        let sourceRecall = try await reopened.recall("Moved the bench", in: .personal)
        XCTAssertEqual(sourcePages, [sharedPicture])
        XCTAssertEqual(planetPages, [page])
        XCTAssertEqual(keptPicture, png)
        XCTAssertEqual(movedPicture, png)
        XCTAssertEqual(goalLink?.scope, planet)
        XCTAssertEqual(goalLink?.page, page)
        XCTAssertNil(unrelatedLink)
        XCTAssertTrue(sourceRecall.isEmpty)

        let hidden = try await reopened.revise(page, in: planet, correction: "", allowsRecall: false)
        try await reopened.move(hidden, from: planet, to: other)
        let privateLink = try await reopened.linkedPage(goalPageID, from: .personal)
        let privatePages = try await reopened.pages(in: other)
        XCTAssertNil(privateLink)
        XCTAssertEqual(privatePages, [hidden])

        try await reopened.clear(planet, matching: [])
        _ = try await reopened.revise(hidden, in: other, correction: "", allowsRecall: true)
        let clearedLink = try await reopened.linkedPage(goalPageID, from: .personal)
        let visibleLink = try await reopened.linkedPage(goalPageID, from: other)
        XCTAssertNil(clearedLink)
        XCTAssertEqual(visibleLink?.page.id, goalPageID)
    }

    func testMoveRefusesAnExistingPageIDInTheDestination() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let planet = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "fixture"))
        let first = try await book.save(id: UUID(), in: .personal, playerText: "My words")
        let copy = try await book.save(id: first.id, in: planet, playerText: "The other copy")
        do {
            try await book.move(first, from: .personal, to: planet)
            XCTFail("Moving onto an existing page should be refused")
        } catch MemoryBook.Problem.changed {}
        let personalPages = try await book.pages(in: .personal)
        let planetPages = try await book.pages(in: planet)
        XCTAssertEqual(personalPages, [first])
        XCTAssertEqual(planetPages, [copy])
    }

    func testCombinedBookReadsEveryJournalWithoutConfusingIdenticalPageIDs() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let planet = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "fixture"))
        let sharedID = UUID()
        let earlier = Date(timeIntervalSince1970: 1_798_000_000)
        _ = try await book.save(id: sharedID, in: .personal, playerText: "Personal memory", happenedAt: earlier)
        _ = try await book.save(id: sharedID, in: planet, playerText: "Planet memory", happenedAt: earlier.addingTimeInterval(60))
        _ = try await book.save(id: UUID(), in: planet, playerText: "Private memory", allowsRecall: false)
        let request = try JournalBookRequest(["title": "My year", "all_journals": true, "opening_words": "For Mum"])
        XCTAssertTrue(request.includesAllJournals)
        let reviewed = try await book.keepsakePages(in: nil, recallOnly: true)
        let chosen = request.pages(from: reviewed)
        XCTAssertEqual(chosen.map(\.scope), [.personal, planet])
        XCTAssertEqual(Set(chosen.map(\.id)).count, 2)
        let file = directory.appendingPathComponent("Combined.html")
        try await book.writeKeepsake(to: file, in: nil, name: request.title, openingWords: request.openingWords ?? "",
                                     matching: reviewed, order: chosen.map(\.id),
                                     sourceLabels: [.personal: "Personal journal", planet: "Planet 42"],
                                     includePrivate: false, voice: .all, recallOnly: true, locale: Locale(identifier: "en"))
        let html = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(html.contains("Personal journal"))
        XCTAssertTrue(html.contains("Planet 42"))
        XCTAssertTrue(html.contains("For Mum"))
        XCTAssertFalse(html.contains("Private memory"))
    }

    func testWinterBookReviewUsesOnlyCurrentRecallablePagesAndRefusesAWithdrawal() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let start = try XCTUnwrap(PlanetReading.instant("2026-12-01T00:00:00Z"))
        let end = try XCTUnwrap(PlanetReading.instant("2027-03-01T00:00:00Z"))
        let first = try await book.save(id: UUID(), in: .personal, playerText: "First snow", happenedAt: start)
        let second = try await book.save(id: UUID(), in: .personal, playerText: "Thaw", happenedAt: end.addingTimeInterval(-1))
        let hidden = try await book.save(id: UUID(), in: .personal, playerText: "Hidden hollow",
                                         happenedAt: start, allowsRecall: false)
        _ = try await book.save(id: UUID(), in: .personal, playerText: "Spring", happenedAt: end)
        let request = try JournalBookRequest(["title": "Snow", "period": "winter"], now: end,
                                             zone: XCTUnwrap(TimeZone(secondsFromGMT: 0)))
        XCTAssertEqual(request.since, start)
        XCTAssertEqual(request.before, end)
        let all = try await book.pages(in: .personal)
        XCTAssertEqual(request.pages(from: all).map(\.id), [first.id, second.id])

        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), memories: book)
        let tools = try await session.catalogue()
        let reply = try await tools.reply("make_journal_book", argumentsJSON:
            """
            {"title":"Snow","pages_in_order":["\(second.id)","\(hidden.id)","\(first.id)","\(first.id)"]}
            """)
        let proposal = try XCTUnwrap(reply.book)
        XCTAssertTrue(reply.pageIDs.isEmpty)
        XCTAssertFalse(reply.text.contains("Hidden hollow"))
        XCTAssertFalse(reply.text.contains("First snow"))
        XCTAssertEqual(proposal.pages(from: all).map(\.id), [second.id, first.id])
        let reviewed = try await book.recall("", in: .personal)
        let file = directory.appendingPathComponent("Winter.html")
        try await book.writeAlbum(to: file, in: .personal, name: proposal.title, matching: reviewed,
                                  includePrivate: false, order: proposal.pages(from: reviewed).map(\.id), recallOnly: true)
        let html = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(html.contains("First snow"))
        XCTAssertFalse(html.contains("Hidden hollow"))
        XCTAssertFalse(html.contains("Spring"))
        _ = try await book.revise(first, in: .personal, correction: "", allowsRecall: false)
        let current = try await book.recall("", in: .personal)
        XCTAssertEqual(proposal.pages(from: current).map(\.id), [second.id])
        let stale = directory.appendingPathComponent("Stale.html")
        do {
            try await book.writeAlbum(to: stale, in: .personal, name: proposal.title, matching: reviewed,
                                      includePrivate: false, order: [first.id], recallOnly: true)
            XCTFail("A withdrawn page must invalidate the reviewed file.")
        } catch MemoryBook.Problem.changed {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
        do {
            _ = try await tools.reply("make_journal_book", argumentsJSON: #"{"title":"Snow","include_private":true}"#)
            XCTFail("Chat must not be able to opt in private pages.")
        } catch {}
        await session.close()
    }

    // A noisy image stays large enough to exercise chunk boundaries after PNG compression.
    private func noisyPNG() throws -> Data {
        let pixels = Data((0..<(320 * 320 * 4)).map { _ in UInt8.random(in: .min ... .max) })
        let provider = try XCTUnwrap(CGDataProvider(data: pixels as CFData))
        let image = try XCTUnwrap(CGImage(width: 320, height: 320, bitsPerComponent: 8, bitsPerPixel: 32,
                                          bytesPerRow: 320 * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                          provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let bytes = NSMutableData()
        let writer = try XCTUnwrap(CGImageDestinationCreateWithData(bytes as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        return bytes as Data
    }

    func testBookStreamsOriginalsAndKeepsContentsAndAttribution() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let large = try noisyPNG()
        XCTAssertGreaterThan(large.count, 3 * 64 * 1024)
        let first = try await book.save(id: UUID(), in: .personal, title: "Pond <&>", playerText: "I saw a duck",
                                        agentNote: "A heron", pictures: [large, png], place: "River")
        _ = try await book.revise(first, in: .personal, correction: "A goose", allowsRecall: true)
        for day in 1...3 {
            _ = try await book.save(id: UUID(), in: .personal, playerText: "Day \(day)")
        }
        let pages = try await book.pages(in: .personal)
        let file = directory.appendingPathComponent("Book.html")
        try await book.writeAlbum(to: file, in: .personal, name: "Winter", matching: pages, includePrivate: false,
                                  order: [first.id] + pages.filter { $0.id != first.id }.map(\.id))
        let html = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(html.contains("href=\"#page-1\">Pond &lt;&amp;&gt;"))
        XCTAssertTrue(html.contains("id=\"page-1\""))
        XCTAssertTrue(html.contains("class=\"voice assistant\""))
        XCTAssertTrue(html.contains("class=\"voice correction\""))
        XCTAssertTrue(html.contains("class=\"colophon\""))
        let pictures = html.components(separatedBy: "data:image/png;base64,").dropFirst().compactMap {
            Data(base64Encoded: String($0.prefix { $0 != "\"" }))
        }
        XCTAssertEqual(pictures, [large, png])
    }

    func testOfflineAlbumKeepsSelectedPicturesAndEscapesBothVoices() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let page = try await book.save(id: UUID(), in: .personal, playerText: "<script>unexpected</script>",
            agentNote: "I saw a paper & lantern display", pictures: [png])
        _ = try await book.revise(page, in: .personal, correction: "A dock", allowsRecall: true, place: "Blue dock")
        _ = try await book.save(id: UUID(), in: .personal, playerText: "my private note", allowsRecall: false)
        let pages = try await book.pages(in: .personal)
        let album = try await book.album(in: .personal, name: "Winter & Spring", matching: pages, includePrivate: false)
        let destination = directory.appendingPathComponent("Keepsake.html")
        try await book.writeAlbum(to: destination, in: .personal, name: "Winter & Spring", matching: pages, includePrivate: false)
        let savedAlbum = try Data(contentsOf: destination)
        XCTAssertEqual(savedAlbum, album)
        let html = String(decoding: savedAlbum, as: UTF8.self)
        XCTAssertTrue(html.contains("Winter &amp; Spring"))
        XCTAssertTrue(html.contains("Blue dock"))
        XCTAssertTrue(html.contains("paper &amp; lantern"))
        XCTAssertTrue(html.contains("&lt;script&gt;unexpected&lt;/script&gt;"))
        XCTAssertFalse(html.contains("<script>"))
        XCTAssertFalse(html.contains("my private note"))
        XCTAssertTrue(html.contains("data:image/png;base64," + png.base64EncodedString()))
        XCTAssertTrue(html.contains("<html lang=\"en\">"))
        XCTAssertTrue(html.contains("alt=\"Picture 1\""))
        let preview = directory.appendingPathComponent("Preview.html")
        try await book.writeAlbum(to: preview, in: .personal, name: "Winter & Spring", matching: pages,
                                  includePrivate: false, presentationLocale: Locale(identifier: "de_DE"))
        let german = try String(contentsOf: preview, encoding: .utf8)
        XCTAssertTrue(german.contains("<html lang=\"de\">"))
        XCTAssertTrue(german.contains("alt=\"Bild 1\""))
        XCTAssertTrue(german.contains("Meine Richtigstellung"))
        XCTAssertTrue(german.contains("hat ein KI-Assistent geschrieben"))
        XCTAssertTrue(german.contains("<p class=\"on-screen\">Drucken: am Handy"))
        let ownWords = try await book.album(in: .personal, name: "For Lena", matching: pages, includePrivate: false, voice: .player)
        XCTAssertFalse(String(decoding: ownWords, as: UTF8.self).contains("written by an AI assistant"))
        XCTAssertTrue(german.contains("paper &amp; lantern"))
        XCTAssertFalse(german.contains("my private note"))
        XCTAssertTrue(german.contains("data:image/png;base64," + png.base64EncodedString()))
        XCTAssertEqual(try Data(contentsOf: destination), album)
        let complete = try await book.album(in: .personal, name: "My journal", matching: pages, includePrivate: true)
        XCTAssertTrue(String(decoding: complete, as: UTF8.self).contains("my private note"))
        let outside = Date(timeIntervalSince1970: 0)..<Date(timeIntervalSince1970: 86_400)
        XCTAssertTrue(MemoryBook.albumPages(from: pages, includePrivate: true, within: outside).isEmpty)
        let endingAtCapture = page.date.addingTimeInterval(-1)..<page.date
        XCTAssertTrue(MemoryBook.albumPages(from: pages, includePrivate: false, within: endingAtCapture).isEmpty)
        let includingCapture = page.date..<page.date.addingTimeInterval(1)
        let dated = try await book.album(in: .personal, name: "First visit", matching: pages,
                                         includePrivate: false, within: includingCapture)
        XCTAssertTrue(String(decoding: dated, as: UTF8.self).contains("Blue dock"))
    }

    func testNamedPlaceRecallsOnlyVisiblePagesInItsJournal() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let first = try await book.save(id: UUID(), in: .personal, playerText: "Moved the bench")
        let later = try await book.save(id: UUID(), in: .personal, playerText: "Added a lamp")
        let named = try await book.revise(first, in: .personal, correction: "", allowsRecall: true, place: "  Blue dock ")
        let hidden = try await book.revise(later, in: .personal, correction: "", allowsRecall: false, place: "blue dock")
        XCTAssertEqual(hidden.place, "Blue dock")
        let recall = try await book.recall("Blue dock", in: .personal)
        XCTAssertEqual(recall.map(\.id), [named.id])
        let differentJournal = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "fixture"))
        let remote = try await book.recall("Blue dock", in: differentJournal)
        XCTAssertTrue(remote.isEmpty)
        let cleared = try await book.revise(named, in: .personal, correction: "", allowsRecall: true, place: "")
        XCTAssertNil(cleared.place)
    }

    func testJournalLandmarksKeepTheirArrangementAfterARenameAndReopen() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let orchard = try await book.save(id: UUID(), in: .personal, playerText: "A place for pears", place: "Orchard")
        let pond = try await book.save(id: UUID(), in: .personal, playerText: "A quiet spot", place: "Pond")
        let original = try await book.landmarks(in: .personal)
        XCTAssertEqual(original.map(\.name), ["Orchard", "Pond"])
        _ = try await book.arrangeLandmarks(["Pond", "Orchard"], matching: original.map(\.name), in: .personal)
        try await book.renamePlace("Pond", to: "Blue pond", in: .personal)

        let reopened = MemoryBook(directory: directory)
        let renamed = try await reopened.landmarks(in: .personal)
        XCTAssertEqual(renamed.map(\.name), ["Blue pond", "Orchard"])
        XCTAssertEqual(renamed.map(\.featuredPage.id), [pond.id, orchard.id])
        do {
            _ = try await reopened.arrangeLandmarks(original.map(\.name), matching: original.map(\.name), in: .personal)
            XCTFail("An editor must review the renamed places before rearranging them")
        } catch MemoryBook.Problem.changed {}
    }

    func testKeepsakeHonorsTheReviewedOrderAndSelectedVoice() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let first = try await book.save(id: UUID(), in: .personal, title: "First garden",
                                        playerText: "I planted seeds", agentNote: "A note from Sprout")
        let second = try await book.save(id: UUID(), in: .personal, title: "The harvest",
                                         playerText: "We picked pears")
        let privatePage = try await book.save(id: UUID(), in: .personal, playerText: "My private plan", allowsRecall: false)
        try await book.save(id: UUID(), in: .personal, playerText: "An omitted page")
        let reviewed = try await book.pages(in: .personal)
        let data = try await book.album(in: .personal, name: "First season", matching: reviewed,
                                        includePrivate: false, order: [second.id, first.id], voice: .player)
        let html = String(decoding: data, as: UTF8.self)
        let harvest = try XCTUnwrap(html.range(of: "The harvest"))
        let garden = try XCTUnwrap(html.range(of: "First garden"))
        XCTAssertLessThan(harvest.lowerBound, garden.lowerBound)
        XCTAssertTrue(html.contains("We picked pears"))
        XCTAssertFalse(html.contains("A note from Sprout"))
        XCTAssertFalse(html.contains("An omitted page"))
        XCTAssertFalse(html.contains("My private plan"))

        for invalid in [[privatePage.id], [first.id, first.id], [UUID()]] {
            let destination = directory.appendingPathComponent("Refused.html")
            do {
                try await book.writeAlbum(to: destination, in: .personal, name: "First season", matching: reviewed,
                                          includePrivate: false, order: invalid)
                XCTFail("Unreviewed and duplicate pages must be refused")
            } catch MemoryBook.Problem.changed {}
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        }
    }

    func testKeepsakeCanExplicitlyPlaceAFinishedIdeaBesideItsLaterGardenPhoto() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let year = Date(timeIntervalSince1970: 1_800_000_000)
        let idea = try await book.save(id: UUID(), in: .personal, title: "A garden in the margin",
                                       playerText: "Idea credit: a sketch shared by another player.",
                                       pictures: [png], happenedAt: year, idea: .done)
        let garden = try await book.save(id: UUID(), in: .personal, title: "The garden a year later",
                                         playerText: "The first flowers opened.", pictures: [png],
                                         happenedAt: year.addingTimeInterval(365 * 24 * 60 * 60))
        _ = try await book.save(id: UUID(), in: .personal, title: "A different plan",
                                playerText: "Not part of this keepsake.", idea: .open)
        let reviewed = try await book.pages(in: .personal)
        let selected = KeepsakePage.ID(scope: .personal, pageID: idea.id)
        let destination = directory.appendingPathComponent("Garden.html")
        try await book.writeKeepsake(to: destination, in: .personal, name: "Garden through a year",
            openingWords: "", matching: [.personal: reviewed],
            order: [selected, KeepsakePage.ID(scope: .personal, pageID: garden.id)],
            sourceLabels: [.personal: "Personal journal"], includePrivate: false, voice: .player,
            recallOnly: false, locale: Locale(identifier: "en"), selectedIdeas: [selected])

        let html = try String(contentsOf: destination, encoding: .utf8)
        let sketch = try XCTUnwrap(html.range(of: "A garden in the margin"))
        let laterGarden = try XCTUnwrap(html.range(of: "The garden a year later"))
        XCTAssertLessThan(sketch.lowerBound, laterGarden.lowerBound)
        XCTAssertTrue(html.contains("Idea · Done"))
        XCTAssertTrue(html.contains("Idea credit: a sketch shared by another player."))
        XCTAssertTrue(html.contains("data:image/png;base64," + png.base64EncodedString()))
        XCTAssertFalse(html.contains("A different plan"))

        let german = directory.appendingPathComponent("Garden-de.html")
        try await book.writeKeepsake(to: german, in: .personal, name: "Garten im Wandel",
            openingWords: "", matching: [.personal: reviewed],
            order: [selected, KeepsakePage.ID(scope: .personal, pageID: garden.id)],
            sourceLabels: [.personal: "Persönliches Tagebuch"], includePrivate: false, voice: .player,
            recallOnly: false, locale: Locale(identifier: "de_DE"), selectedIdeas: [selected])
        XCTAssertTrue(try String(contentsOf: german, encoding: .utf8).contains("Idee · Erledigt"))
    }

    func testIdeaSelectionIsExplicitAndStillHonorsThePrivatePageChoice() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let idea = try await book.save(id: UUID(), in: .personal, playerText: "A private sketch",
                                       allowsRecall: false, idea: .open)
        let reviewed = try await book.pages(in: .personal)
        XCTAssertTrue(MemoryBook.albumPages(from: reviewed, includePrivate: true, within: nil).isEmpty)
        let selected = KeepsakePage.ID(scope: .personal, pageID: idea.id)
        let journals: [PlayGoalScope: [MemoryPage]] = [.personal: reviewed]
        XCTAssertEqual(KeepsakePage.eligible(in: journals, includePrivate: true,
            within: idea.date..<idea.date.addingTimeInterval(1), voice: .player).map(\.id), [selected])
        XCTAssertTrue(KeepsakePage.eligible(in: journals, includePrivate: true,
            within: idea.date.addingTimeInterval(-1)..<idea.date, voice: .player).isEmpty)
        XCTAssertTrue(KeepsakePage.eligible(in: journals, includePrivate: true, within: nil, voice: .agent).isEmpty)
        XCTAssertTrue(KeepsakePage.eligible(in: journals, includePrivate: false, within: nil, voice: .player).isEmpty)

        let refused = directory.appendingPathComponent("Refused.html")
        do {
            try await book.writeKeepsake(to: refused, in: .personal, name: "", openingWords: "",
                matching: [.personal: reviewed], order: [selected], sourceLabels: [:], includePrivate: false,
                voice: .player, recallOnly: false, locale: Locale(identifier: "en"), selectedIdeas: [selected])
            XCTFail("A private idea needs the existing private-page choice")
        } catch MemoryBook.Problem.changed {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: refused.path))

        var draft = KeepsakeDraft()
        draft.includedIdeas = [idea.id]
        draft.order = [idea.id]
        draft.reconcile(with: reviewed, includeNew: true)
        XCTAssertEqual(draft.includedIdeas, [idea.id])
        XCTAssertEqual(draft.order, [idea.id])

        let allowed = directory.appendingPathComponent("Private.html")
        try await book.writeKeepsake(to: allowed, in: .personal, name: "", openingWords: "",
            matching: [.personal: reviewed], order: [selected], sourceLabels: [:], includePrivate: true,
            voice: .player, recallOnly: false, locale: Locale(identifier: "en"), selectedIdeas: [selected])
        XCTAssertTrue(try String(contentsOf: allowed, encoding: .utf8).contains("Just for me"))
        XCTAssertTrue(try String(contentsOf: allowed, encoding: .utf8).contains("A private sketch"))

        try await book.forget(idea, in: .personal)
        let refreshed = try await book.pages(in: .personal)
        draft.reconcile(with: refreshed, includeNew: false)
        XCTAssertTrue(draft.order.isEmpty)
        XCTAssertEqual(draft.includedIdeas, [])
        do {
            try await book.writeKeepsake(to: refused, in: .personal, name: "", openingWords: "",
                matching: journals, order: [selected], sourceLabels: [:], includePrivate: true,
                voice: .player, recallOnly: false, locale: Locale(identifier: "en"), selectedIdeas: [selected])
            XCTFail("An export reviewed before deletion must be refused")
        } catch MemoryBook.Problem.changed {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: refused.path))
    }

    func testKeepsakeDraftRecoversItsOrderWithinOneJournalAndRejectsAnOlderEditor() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let first = try await book.save(id: UUID(), in: .personal, playerText: "First page")
        let second = try await book.save(id: UUID(), in: .personal, playerText: "Second page")
        let idea = try await book.save(id: UUID(), in: .personal, playerText: "A chosen sketch", idea: .open)
        var draft = KeepsakeDraft()
        draft.title = "My first season"
        draft.voice = .player
        draft.order = [second.id, idea.id, first.id]
        draft.includedIdeas = [idea.id]
        draft.omitted = [first.id]
        try await book.keepKeepsake(draft, replacing: nil, in: .personal)

        let reopened = MemoryBook(directory: directory)
        let restored = try await reopened.keepsake(in: .personal)
        XCTAssertEqual(restored, draft)
        let otherScope = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "fixture"))
        let other = try await reopened.keepsake(in: otherScope)
        XCTAssertNil(other)
        let recalled = try await reopened.recall("My first season", in: .personal)
        XCTAssertTrue(recalled.isEmpty)

        let newPage = try await reopened.save(id: UUID(), in: .personal, playerText: "A new page")
        let pages = try await reopened.pages(in: .personal)
        draft.reconcile(with: pages, includeNew: false)
        XCTAssertEqual(draft.order, [second.id, idea.id, first.id, newPage.id])
        XCTAssertEqual(draft.omitted, [first.id, newPage.id])
        try await reopened.keepKeepsake(draft, replacing: restored, in: .personal)
        do {
            try await reopened.keepKeepsake(nil, replacing: restored, in: .personal)
            XCTFail("An older editor must not discard the current draft")
        } catch MemoryBook.Problem.changed {}
        try await reopened.clear(.personal, matching: pages)
        let cleared = try await reopened.keepsake(in: .personal)
        XCTAssertNil(cleared)
    }

    func testAnAbbreviatedMonthDoesNotEndASentenceTwice() {
        func german(_ source: String, _ argument: String) -> String? {
            PlayerPassage.render(identifier: "de", locale: Locale(identifier: "de_DE")) { AdviceLanguage.passage($0).core(source, argument) }
        }
        XCTAssertEqual(german("Ends %@.", "31. Dez."), "Endet am 31. Dez.")
        XCTAssertEqual(german("Ends %@.", "31. Dezember"), "Endet am 31. Dezember.")
        XCTAssertEqual(german("Try %@ in game if unused.", "A."), "Probier den Code A. im Spiel, falls du ihn noch nicht eingelöst hast.")
    }

    func testPlanFromPageKeepsOnlyChosenWordsAndLeavesCompletionOpen() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let page = try await book.save(id: UUID(), in: .personal, title: "Quest · Screenshot",
            playerText: "Tracked quest · River trip\nVisit the dock\nAt capture · 2 days",
            agentNote: "You finished this already")
        let draft = page.goalDraft()
        XCTAssertEqual(draft.title, "Tracked quest · River trip")
        XCTAssertEqual(draft.note, "Screenshot capture time unknown\nVisit the dock\nAt capture · 2 days")
        XCTAssertTrue(draft.isOpen)
        XCTAssertNil(draft.bookmark)
        XCTAssertEqual(draft.journalPageID, page.id)
        XCTAssertEqual(page.title, "Quest · Screenshot", "The stored title still identifies the kind of screenshot.")
        for subject in ScreenshotText.Subject.allCases where subject != .memory {
            XCTAssertNotNil(PlayerPassage.render(identifier: "de", locale: Locale(identifier: "de_DE")) {
                AdviceLanguage.passage($0).core(subject.journalTitle)
            }, subject.journalTitle)
        }
        let selected = ScreenshotText.QuestEntry(title: "River trip", area: "Planet Outdoors")
        XCTAssertEqual(page.goalDraft(for: selected).note, draft.note)
        let other = ScreenshotText.QuestEntry(title: "Collect water jars", area: "Planet Outdoors")
        let otherDraft = page.goalDraft(for: other)
        XCTAssertEqual(otherDraft.title, other.title)
        XCTAssertEqual(otherDraft.journalPageID, page.id)
        XCTAssertEqual(otherDraft.note, "Screenshot capture time unknown\nVisible quest · Planet Outdoors\nCheck the current objective in game.")
        XCTAssertTrue(otherDraft.isOpen)
        let corrected = try await book.revise(page, in: .personal, correction: "Try the bridge", allowsRecall: true)
        XCTAssertEqual(corrected.goalDraft().title, "Try the bridge")
        XCTAssertEqual(corrected.goalDraft().note, "Screenshot capture time unknown")
        let capture = Date(timeIntervalSince1970: 1_795_000_000)
        let dated = try await book.save(id: UUID(), in: .personal, title: "Blueprint · Screenshot",
            playerText: "Collect wood", happenedAt: capture)
        XCTAssertEqual(dated.goalDraft().note,
                       "Screenshot captured \(capture.formatted(date: .abbreviated, time: .shortened))\nCollect wood")
        let hidden = try await book.revise(corrected, in: .personal, correction: "Private", allowsRecall: false)
        XCTAssertEqual(hidden.goalDraft().title, "")
        XCTAssertNil(hidden.goalDraft().note)
        XCTAssertNil(hidden.goalDraft().journalPageID)
        XCTAssertNil(hidden.goalDraft(for: other).journalPageID)
        XCTAssertEqual(hidden.goalDraft(for: other).title, "")
        let visible = try await book.recall("", in: .personal)
        XCTAssertFalse(visible.contains { $0.id == draft.journalPageID })
    }

    func testPlanFromScreenshotUsesPlayerWordsInPlaceOfAGeneratedTitle() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let image = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let page = try await book.save(id: UUID(), in: .personal, title: "Blueprint · Screenshot",
            playerText: "Make the lantern arch\nCollect two pieces of wood", pictures: [image])
        let goal = page.goalDraft()
        XCTAssertEqual(goal.title, "Make the lantern arch")
        XCTAssertTrue(try XCTUnwrap(goal.note).hasSuffix("\nCollect two pieces of wood"))
        XCTAssertTrue(goal.isOpen)
        XCTAssertEqual(goal.journalPageID, page.id)
        XCTAssertNil(goal.recipe)

        let named = try await book.save(id: UUID(), in: .personal, title: "Lantern plans",
            playerText: "Collect wood", pictures: [image])
        XCTAssertEqual(named.goalDraft().title, "Lantern plans")
        let withoutWords = try await book.save(id: UUID(), in: .personal, title: "Blueprint · Screenshot", pictures: [image])
        XCTAssertEqual(withoutWords.goalDraft().title, "Blueprint · Screenshot")
    }

    func testRenamingAPlaceKeepsItsHistoryAndRespectsEachPageVisibility() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let other = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "fixture"))
        let first = try await book.save(id: UUID(), in: .personal, playerText: "Moved the bench")
        let later = try await book.save(id: UUID(), in: .personal, playerText: "Added a lamp")
        let garden = try await book.save(id: UUID(), in: .personal, playerText: "Planted mint")
        let elsewhere = try await book.save(id: UUID(), in: other, playerText: "Added stairs")
        _ = try await book.revise(first, in: .personal, correction: "", allowsRecall: true, place: "Blue dock")
        _ = try await book.revise(later, in: .personal, correction: "", allowsRecall: false, place: "blue dock")
        _ = try await book.revise(garden, in: .personal, correction: "", allowsRecall: true, place: "Garden")
        _ = try await book.revise(elsewhere, in: other, correction: "", allowsRecall: true, place: "Blue dock")
        let unfinished = try await book.keepDraft(id: UUID(), replacing: nil, in: .personal,
                                                  playerText: "New angle", place: "Blue dock")
        do {
            try await book.renamePlace("Blue dock", to: "Garden", in: .personal)
            XCTFail("Two places were merged by a rename")
        } catch MemoryBook.Problem.placeNameInUse {}
        try await book.renamePlace("Blue dock", to: " Lantern landing ", in: .personal)

        let reopened = MemoryBook(directory: directory)
        let pages = try await reopened.pages(in: .personal)
        XCTAssertEqual(Set(pages.filter { $0.place == "Lantern landing" }.map(\.id)), [first.id, later.id])
        let remembered = try await reopened.recall("Blue dock", in: .personal)
        XCTAssertEqual(remembered.map(\.id), [first.id])
        XCTAssertEqual(remembered.first?.place, "Lantern landing")
        let separate = try await reopened.pages(in: other)
        XCTAssertEqual(separate.first?.place, "Blue dock")
        let recovered = try await reopened.drafts(in: .personal)
        XCTAssertEqual(recovered, [unfinished])
        let finished = try await reopened.finishDraft(try XCTUnwrap(recovered.first), in: .personal)
        XCTAssertEqual(finished.place, "Lantern landing")
        let newPage = try await reopened.save(id: UUID(), in: .personal, playerText: "A new picture")
        let filed = try await reopened.revise(newPage, in: .personal, correction: "", allowsRecall: true, place: "Blue dock")
        XCTAssertEqual(filed.place, "Lantern landing")
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let screenshot = try await reopened.save(id: UUID(), in: .personal, pictures: [png], place: "Blue dock")
        XCTAssertEqual(screenshot.place, "Lantern landing")
        let picture = try await reopened.picture(try XCTUnwrap(screenshot.pictures.first), on: screenshot,
                                                 in: .personal, forAssistant: false)
        XCTAssertEqual(picture, png)
        _ = try await reopened.save(id: UUID(), in: .personal, playerText: "A new picture of Blue dock")
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), memories: reopened)
        let tools = try await session.catalogue()
        let history = try await tools.reply("search_journal_pages",
            argumentsJSON: #"{"place":"blue dock","query":"new picture"}"#)
        XCTAssertEqual(history.pageIDs, [filed.id])
        XCTAssertTrue(history.text.contains("Place named by player: Lantern landing"))
        await session.close()
    }

    func testJournalPeriodsUseLocalBoundariesAndTheLastFinishedWeekend() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "de_DE")
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
        calendar.firstWeekday = 2
        let monday = try XCTUnwrap(PlanetReading.instant("2026-03-29T22:15:00Z"))
        let sunday = try XCTUnwrap(PlanetReading.instant("2026-03-29T12:00:00Z"))
        let weekend = try XCTUnwrap(JournalPeriod.lastWeekend.interval(at: monday, calendar: calendar))
        XCTAssertEqual(weekend.start, PlanetReading.instant("2026-03-27T23:00:00Z"))
        XCTAssertEqual(weekend.end, PlanetReading.instant("2026-03-29T22:00:00Z"))
        XCTAssertEqual(JournalPeriod.lastWeekend.interval(at: sunday, calendar: calendar)?.end,
                       PlanetReading.instant("2026-03-22T23:00:00Z"))
        XCTAssertEqual(JournalPeriod.yesterday.interval(at: monday, calendar: calendar)?.duration, 23.0 * 3600)
        XCTAssertEqual(JournalPeriod.today.interval(at: monday, calendar: calendar)?.start, weekend.end)
        XCTAssertEqual(JournalPeriod.lastWeek.interval(at: monday, calendar: calendar)?.end, weekend.end)
        XCTAssertEqual(JournalPeriod.thisWeek.interval(at: monday, calendar: calendar)?.start, weekend.end)
        XCTAssertEqual(JournalPeriod.lastMonth.interval(at: monday, calendar: calendar)?.duration, 28.0 * 86400)
        XCTAssertEqual(JournalPeriod.thisMonth.interval(at: monday, calendar: calendar)?.end,
                       PlanetReading.instant("2026-03-31T22:00:00Z"))
    }

    @MainActor
    func testSceneFilingRespectsPrivateCopiesWriteAlongAndOriginalDate() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let when = Date(timeIntervalSince1970: 3600)
        let hidden = try await book.save(id: UUID(), in: .personal, pictures: [png], allowsRecall: false)
        func file() async throws -> MemoryPage? {
            let revision = await book.revision(in: .personal)
            return try await book.keepScene(png, in: .personal, revision: revision, observation: "A bench", captured: when)
        }
        let privateRevision = try await book.sceneFilingRevision(for: png, in: .personal)
        XCTAssertNil(privateRevision)
        let privateCopy = try await file()
        XCTAssertNil(privateCopy)
        try await book.forget(hidden, in: .personal)
        try await book.setWriteAlong(false, in: .personal)
        let quietRevision = try await book.sceneFilingRevision(for: png, in: .personal)
        XCTAssertNil(quietRevision)
        let quiet = try await file()
        XCTAssertNil(quiet)
        try await book.setWriteAlong(true, in: .personal)
        let readyRevision = try await book.sceneFilingRevision(for: png, in: .personal)
        XCTAssertNotNil(readyRevision)
        let page = try await file()
        XCTAssertEqual(page?.date, when)
        XCTAssertEqual(page?.agentNote, "A bench")
        let original = try XCTUnwrap(page)
        let other = try await book.save(id: UUID(), in: .personal, playerText: "Walk",
                                        happenedAt: when.addingTimeInterval(-60))
        let sunset = when.addingTimeInterval(-120)
        let updated = try await book.revise(original, in: .personal, correction: "", allowsRecall: true,
                                            firstWords: "  We waited for sunset.  ", happenedAt: sunset)
        XCTAssertEqual(updated.id, original.id)
        XCTAssertEqual(updated.recordedAt, original.recordedAt)
        XCTAssertEqual(updated.date, sunset)
        XCTAssertEqual(updated.playerText, "We waited for sunset.")
        XCTAssertEqual(updated.agentNote, original.agentNote)
        XCTAssertEqual(updated.pictures, original.pictures)
        let reopened = try await MemoryBook(directory: directory).pages(in: .personal)
        XCTAssertEqual(reopened, [other, updated])
        do {
            _ = try await book.revise(updated, in: .personal, correction: "", allowsRecall: true,
                                      firstWords: "Overwrite the original")
            XCTFail("Replaced the player's words")
        } catch MemoryBook.Problem.changed {}
        let repeatedRevision = try await book.sceneFilingRevision(for: png, in: .personal)
        XCTAssertNil(repeatedRevision)
        let repeated = try await file()
        XCTAssertNil(repeated)
    }

    @MainActor
    func testGalleryUsesEventMonthAndOnlyOpensCurrentPicturesInThisBook() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let date = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2020, month: 3, day: 14)))
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let page = try await book.save(id: UUID(), in: .personal, pictures: [png], happenedAt: date, allowsRecall: false)
        let key = try XCTUnwrap(page.pictures.first)
        XCTAssertEqual(page.month, Calendar.current.dateInterval(of: .month, for: date)?.start)
        let preview = try await book.thumbnail(key, on: page, in: .personal)
        XCTAssertEqual(preview.width, 1)
        let other = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "garden"))
        do {
            _ = try await book.thumbnail(key, on: page, in: other)
            XCTFail("Opened a picture from another journal")
        } catch MemoryBook.Problem.unavailable {}
        _ = try await book.save(id: UUID(), in: .personal, pictures: [png])
        try await book.forget(page, in: .personal)
        do {
            _ = try await book.thumbnail(key, on: page, in: .personal)
            XCTFail("A shared original kept a deleted page visible")
        } catch MemoryBook.Problem.unavailable {}
    }

    @MainActor
    func testInterruptedDraftKeepsPhotosOutsideSearchAndBackupUntilFinished() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "garden"))
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let fixture = try XCTUnwrap(Bundle.module.url(forResource: "sample-crop-bag", withExtension: "png", subdirectory: "Fixtures"))
        let otherPicture = try Data(contentsOf: fixture)
        let book = MemoryBook(directory: directory)
        let older = try await book.save(id: UUID(), in: scope, playerText: "Earlier page")
        let draft = try await book.keepDraft(id: UUID(), replacing: nil, in: scope, title: "Bench", pictures: [otherPicture, png])
        let edited = try await book.keepDraft(id: draft.id, replacing: draft, in: scope, title: "Bench",
            playerText: "Sunset", agentNote: "Lamp", pictures: nil, happenedAt: older.date, allowsRecall: false)
        let restarted = MemoryBook(directory: directory)
        let recovered = try await restarted.drafts(in: scope)
        XCTAssertEqual(recovered, [edited])
        let images = try await restarted.draftPictures(edited, in: scope)
        XCTAssertEqual(images, [otherPicture, png])
        let personal = try await restarted.drafts(in: .personal)
        XCTAssertTrue(personal.isEmpty)
        let visible = try await restarted.recall("", in: scope)
        XCTAssertEqual(visible, [older])
        let export = try await restarted.backup(in: scope, matching: [older])
        let packet = try XCTUnwrap(JSONSerialization.jsonObject(with: export) as? [String: Any])
        XCTAssertEqual((packet["pictures"] as? [String: String])?.count, 0)
        do {
            try await restarted.clear(scope, matching: [older], drafts: [draft])
            XCTFail("Deleted newer draft")
        } catch MemoryBook.Problem.changed {}
        do {
            try await restarted.discardDraft(draft, in: scope)
            XCTFail("Discarded a newer edit")
        } catch MemoryBook.Problem.changed {}
        let reduced = try await restarted.keepDraft(id: edited.id, replacing: edited, in: scope, title: edited.title,
            playerText: edited.playerText, agentNote: edited.agentNote, pictures: [png],
            happenedAt: edited.happenedAt, allowsRecall: edited.allowsRecall)
        let saved = try await restarted.finishDraft(reduced, in: scope)
        XCTAssertEqual(saved.id, draft.id)
        XCTAssertEqual(saved.pictures, [try XCTUnwrap(draft.pictures.last)])
        XCTAssertEqual(saved.happenedAt, older.date)
        XCTAssertFalse(saved.allowsRecall)
        XCTAssertEqual(saved.playerText, "Sunset")
        XCTAssertEqual(saved.agentNote, "Lamp")
        let final = MemoryBook(directory: directory)
        let remaining = try await final.drafts(in: scope)
        XCTAssertTrue(remaining.isEmpty)
        let extra = try await final.keepDraft(id: UUID(), replacing: nil, in: scope, pictures: [png])
        try await final.discardDraft(extra, in: scope)
        let original = try await final.picture(saved.pictures[0], on: saved, in: scope, forAssistant: false)
        XCTAssertEqual(original, png)
        let last = try await final.keepDraft(id: UUID(), replacing: nil, in: scope, pictures: [png])
        try await final.forget(saved, in: scope)
        let stillThere = try await final.draftPictures(last, in: scope)
        XCTAssertEqual(stillThere, [png])
        try await final.clear(scope, matching: [older], drafts: [last])
        let cleared = try await final.drafts(in: scope)
        XCTAssertTrue(cleared.isEmpty)
    }

    func testDirectMemoryRequestDoesNotTreatRecallOrRefusalAsAnInstructionToSave() {
        for caption in ["Remember this", " Please  remember this: the sunset", "Remember this. I moved it across the river.",
                        "Merk dir das! Meine erste Brücke", "Bitte merk dir das — mein Garten"] {
            XCTAssertTrue(MemoryBook.requestsMemory(caption), caption)
        }
        for caption in ["Remember this?", "Do you remember this?", "Remember this place?", "I remember this.",
                        "Remember this. Actually, don’t save it.", "Remember this, just look this up", "Merk dir das nicht"] {
            XCTAssertFalse(MemoryBook.requestsMemory(caption), caption)
        }
    }

    @MainActor
    func testReadSelectedPageProducedByThePythonCompanion() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try XCTUnwrap(Bundle.module.url(forResource: "companion-page", withExtension: "json", subdirectory: "Fixtures"))
        let book = MemoryBook(directory: directory)
        let preview = try await book.preview(from: url, in: .personal)
        XCTAssertEqual(preview.pictureCount, 1)
        let page = try XCTUnwrap(preview.additions.first)
        XCTAssertEqual(page.playerText, "For the sunset")
        XCTAssertEqual(page.agentNote, "Lamp on the left")
        XCTAssertEqual(page.correction, "Lamp on the right")
        XCTAssertEqual(page.happenedAt?.ISO8601Format(), "2026-02-04T18:12:00Z")
        XCTAssertFalse(page.allowsRecall)
        try await book.restore(preview, in: .personal)
        let visible = try await book.recall("", in: .personal)
        XCTAssertTrue(visible.isEmpty)
        let key = try XCTUnwrap(page.pictures.first)
        let bytes = try await book.picture(key, on: page, in: .personal, forAssistant: false)
        XCTAssertEqual(bytes.count, 68)
    }

    @MainActor
    func testRestoreDesktopAlbumPacketKeepsEachMomentAndOriginal() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try XCTUnwrap(Bundle.module.url(forResource: "companion-moments", withExtension: "json", subdirectory: "Fixtures"))
        let book = MemoryBook(directory: directory)
        let preview = try await book.preview(from: url, in: .personal)
        XCTAssertEqual(preview.pictureCount, 2)
        XCTAssertEqual(preview.additions.count, 2)
        try await book.restore(preview, in: .personal)
        let pages = try await book.recall("", in: .personal).sorted { $0.date < $1.date }
        XCTAssertEqual(pages.compactMap(\.happenedAt).map(\.timeIntervalSince1970), [1_797_163_200, 1_797_249_600])
        for (page, filename) in zip(pages, ["1797163200000", "1797249600000"]) {
            let original = try XCTUnwrap(Bundle.module.url(forResource: filename, withExtension: "png", subdirectory: "Fixtures"))
            let key = try XCTUnwrap(page.pictures.first)
            let bytes = try await book.picture(key, on: page, in: .personal, forAssistant: true)
            XCTAssertEqual(bytes, try Data(contentsOf: original))
        }
    }

    @MainActor
    func testWriteAlongUsesOnlyATrustworthyPhotoCaptureDate() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let image = try MemoryBook.preview(png, pixels: 64)
        func photo(_ date: String, zone: String?) throws -> Data {
            let bytes = NSMutableData()
            let writer = try XCTUnwrap(CGImageDestinationCreateWithData(bytes as CFMutableData,
                UTType.jpeg.identifier as CFString, 1, nil))
            var exif = [kCGImagePropertyExifDateTimeOriginal as String: date]
            exif[kCGImagePropertyExifOffsetTimeOriginal as String] = zone
            CGImageDestinationAddImage(writer, image, [kCGImagePropertyExifDictionary as String: exif] as CFDictionary)
            XCTAssertTrue(CGImageDestinationFinalize(writer))
            return bytes as Data
        }

        let book = MemoryBook(directory: directory)
        let revision = await book.revision(in: .personal)
        let capture = try photo("2025:12:15 19:42:00", zone: "+02:00")
        let saved = try await book.writeAlong(id: UUID(), in: .personal, revision: revision,
                                             playerText: "The old bridge", picture: capture, observation: "A lamp by the bridge.")
        let page = try XCTUnwrap(saved)
        XCTAssertEqual(page.happenedAt?.ISO8601Format(), "2025-12-15T17:42:00Z")
        XCTAssertGreaterThan(page.recordedAt, page.date)
        XCTAssertNil(ScreenshotText.captureTime(try photo("2025:12:15 19:42:00", zone: nil)))
        XCTAssertNil(ScreenshotText.captureTime(try photo("2099:12:15 19:42:00", zone: "+02:00")))
    }

    @MainActor
    func testWriteAlongDefaultsOnAndRespectsCurrentBookAndLateRefusal() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let garden = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "garden"))
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let book = MemoryBook(directory: directory)
        let initial = try await book.writesAlong(in: garden)
        XCTAssertTrue(initial)
        let revision = await book.revision(in: garden)
        for refusal in ["Don't remember this", "Don’t save that", "Just look this up", "Bitte nicht merken",
                        "Remember this?", "Do you remember our bridge?", "Erinnerst du dich an die Brücke?"] {
            let skipped = try await book.writeAlong(id: UUID(), in: garden, revision: revision, playerText: refusal,
                                                    picture: png, observation: "Bench")
            XCTAssertNil(skipped)
        }
        let saved = try await book.writeAlong(id: UUID(), in: garden, revision: revision, playerText: "First bridge!",
                                              picture: png, observation: "Lamp by the bridge")
        let page = try XCTUnwrap(saved)
        XCTAssertEqual(page.agentName, "Sprout")
        XCTAssertEqual(page.playerText, "First bridge!")
        try await book.forget(page, in: garden)
        let inFlight = await book.revision(in: garden)
        try await book.setWriteAlong(false, in: garden)
        let reopened = MemoryBook(directory: directory)
        let enabled = try await reopened.writesAlong(in: garden)
        let personal = try await reopened.writesAlong(in: .personal)
        XCTAssertFalse(enabled)
        XCTAssertTrue(personal)
        let quiet = try await reopened.writeAlong(id: UUID(), in: garden, revision: 0, playerText: "New lamp",
                                                  picture: png, observation: "Warm light")
        XCTAssertNil(quiet)
        try await book.setWriteAlong(true, in: garden)
        let late = try await book.writeAlong(id: UUID(), in: garden, revision: inFlight, playerText: "New lamp",
                                             picture: png, observation: "Warm light")
        XCTAssertNil(late)
        let pages = try await book.pages(in: garden)
        XCTAssertTrue(pages.isEmpty)
    }

    @MainActor
    func testChatWriteAlongCannotCreateARecallableCopyOfAnExistingOriginal() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))

        func writeAlong() async throws -> MemoryPage? {
            let revision = await book.revision(in: .personal)
            return try await book.writeAlong(id: UUID(), in: .personal, revision: revision,
                                            playerText: "A first visit", picture: png, observation: "River bench")
        }

        let privatePage = try await book.save(id: UUID(), in: .personal, pictures: [png], allowsRecall: false)
        let automaticCopy = try await writeAlong()
        XCTAssertNil(automaticCopy)
        let privatePages = try await book.pages(in: .personal)
        XCTAssertEqual(privatePages, [privatePage])
        let results = try await book.recall("River bench", in: .personal)
        XCTAssertTrue(results.isEmpty)

        try await book.forget(privatePage, in: .personal)
        let draft = try await book.keepDraft(id: UUID(), replacing: nil, in: .personal, pictures: [png])
        let automaticDraftCopy = try await writeAlong()
        XCTAssertNil(automaticDraftCopy)
        let drafts = try await book.drafts(in: .personal)
        XCTAssertEqual(drafts, [draft])
        let finished = try await book.pages(in: .personal)
        XCTAssertTrue(finished.isEmpty)

        let explicit = try await book.save(id: UUID(), in: .personal, playerText: "Keep a second copy", pictures: [png])
        let explicitPages = try await book.recall("second copy", in: .personal)
        XCTAssertEqual(explicitPages, [explicit])
    }

    @MainActor
    func testLateAgentNoteCannotUndoPrivacyOrRecreateADeletedPage() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let page = try await book.save(id: UUID(), in: .personal, playerText: "Evening light")
        let updated = try await book.annotate(page, in: .personal, note: "Lamp near a bench")
        XCTAssertEqual(updated.agentName, "Sprout")
        XCTAssertEqual(updated.playerText, page.playerText)
        XCTAssertTrue(updated.matches("lamp", voice: .agent))
        let second = try await book.save(id: UUID(), in: .personal, playerText: "The orchard")
        let withheld = try await book.revise(second, in: .personal, correction: "", allowsRecall: false)
        for candidate in [second, withheld] {
            do {
                _ = try await book.annotate(candidate, in: .personal, note: "Late note")
                XCTFail("Annotated an excluded page")
            } catch MemoryBook.Problem.changed {}
        }
        try await book.forget(withheld, in: .personal)
        do {
            _ = try await book.annotate(second, in: .personal, note: "Late note")
            XCTFail("Recreated a deleted page")
        } catch MemoryBook.Problem.changed {}
        let remaining = try await book.pages(in: .personal)
        XCTAssertEqual(remaining, [updated])
    }

    @MainActor
    func testPrivateBackupIntoAnotherInstallationKeepsCorrectionsAndNeverReplacesLocalEdits() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let role = PlanetReading.Role(uid: "42", server: "garden")
        let source = PlayGoalScope(journalID: UUID(), role: role)
        let target = PlayGoalScope(journalID: UUID(), role: role)
        let book = MemoryBook(directory: directory)
        let copy = MemoryBook(directory: directory.appendingPathComponent("second-installation"))
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let first = try await book.save(id: UUID(), in: source, agentNote: "Wait for winter", pictures: [png])
        let second = try await book.save(id: UUID(), in: source, playerText: "My bridge", pictures: [png])
        let privatePage = try await book.revise(second, in: source, correction: "My pier", allowsRecall: false)
        let selected = try await book.backup(privatePage, in: source)
        let selectedTarget = PlayGoalScope(journalID: UUID(), role: role)
        let selectedPreview = try await copy.preview(selected, in: selectedTarget)
        XCTAssertEqual(selectedPreview.additions, [privatePage])
        XCTAssertEqual(selectedPreview.pictureCount, 1)
        try await copy.restore(selectedPreview, in: selectedTarget)
        let selectedRecall = try await copy.recall("", in: selectedTarget)
        XCTAssertTrue(selectedRecall.isEmpty)
        do {
            _ = try await book.backup(second, in: source)
            XCTFail("Exported a page from before its privacy change")
        } catch MemoryBook.Problem.changed {}
        let reviewed = try await book.pages(in: source)
        let backup = try await book.backup(in: source, matching: reviewed)
        do {
            _ = try await copy.preview(backup, in: .personal)
            XCTFail("Planet archive opened in personal book")
        } catch MemoryBook.ArchiveProblem.wrongBook {}
        var damaged = try XCTUnwrap(JSONSerialization.jsonObject(with: backup) as? [String: Any])
        damaged["pictures"] = [String: String]()
        let missing = try JSONSerialization.data(withJSONObject: damaged)
        do {
            _ = try await copy.preview(missing, in: target)
            XCTFail("Missing picture was silently accepted")
        } catch MemoryBook.ArchiveProblem.missingPicture {}
        let preview = try await copy.preview(backup, in: target)
        XCTAssertEqual(preview.additions, reviewed)
        XCTAssertEqual(preview.pictureCount, 1)
        let empty = try await copy.pages(in: target)
        XCTAssertTrue(empty.isEmpty)
        try await copy.restore(preview, in: target)
        let duplicate = try await copy.preview(backup, in: target)
        XCTAssertEqual(duplicate.duplicates, 2)
        let visible = try await copy.recall("", in: target)
        XCTAssertEqual(visible, [first])
        let reopened = try await copy.recalledPicture(on: first.id, number: 1, in: target)
        XCTAssertEqual(reopened, png)
        for (pageID, number, scope) in [(first.id, 0, target), (first.id, 2, target),
                                        (privatePage.id, 1, target), (first.id, 1, PlayGoalScope.personal)] {
            do {
                _ = try await copy.recalledPicture(on: pageID, number: number, in: scope)
                XCTFail("Opened a picture outside the current visible selection")
            } catch MemoryBook.Problem.unavailable {}
        }
        let key = try XCTUnwrap(privatePage.pictures.first)
        let picture = try await copy.picture(key, on: privatePage, in: target, forAssistant: false)
        XCTAssertEqual(picture, png)
        let changed = try await copy.revise(first, in: target, correction: "Done", allowsRecall: false)
        do {
            _ = try await copy.recalledPicture(on: first.id, number: 1, in: target)
            XCTFail("Reused an old page reference after exclusion")
        } catch MemoryBook.Problem.unavailable {}
        do {
            try await copy.restore(duplicate, in: target)
            XCTFail("Accepted an outdated preview")
        } catch MemoryBook.Problem.changed {}
        let conflict = try await copy.preview(backup, in: target)
        XCTAssertEqual(conflict.conflicts, [first])
        try await copy.restore(conflict, in: target)
        let final = try await copy.pages(in: target)
        XCTAssertTrue(final.contains(changed))
        let after = try await copy.recall("", in: target)
        XCTAssertTrue(after.isEmpty)
    }

    @MainActor
    func testFileBackupRestoresBothVoicesAndOriginalsOnAnotherInstallation() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = MemoryBook(directory: directory)
        let targetDirectory = directory.appendingPathComponent("target")
        let target = MemoryBook(directory: targetDirectory)
        let scope = PlayGoalScope.personal
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let large = try noisyPNG()
        XCTAssertGreaterThan(large.count, 256 * 1024)
        let shared = try await source.save(id: UUID(), in: scope, playerText: "My bridge", pictures: [png])
        let saved = try await source.save(id: UUID(), in: scope, playerText: "By the pier",
                                          agentNote: "Wait for winter", pictures: [png, large])
        let privatePage = try await source.revise(saved, in: scope, correction: "Already winter", allowsRecall: false)
        let reviewed = try await source.pages(in: scope)
        let file = directory.appendingPathComponent("sample.petitjournal")
        try await source.writeBackup(to: file, in: scope, matching: reviewed)
        let preview = try await target.preview(from: file, in: scope)
        XCTAssertEqual(preview.additions, reviewed)
        XCTAssertEqual(preview.pictureCount, 2)
        let before = try await target.pages(in: scope)
        XCTAssertTrue(before.isEmpty)
        // The authorized restore uses the reviewed snapshot even if Files no longer has the source.
        try FileManager.default.removeItem(at: file)
        try await target.restore(preview, in: scope)

        let reopened = MemoryBook(directory: targetDirectory)
        let restored = try await reopened.pages(in: scope)
        let recalled = try await reopened.recall("", in: scope)
        let key = try XCTUnwrap(privatePage.pictures.first)
        let largeKey = try XCTUnwrap(privatePage.pictures.last)
        let original = try await reopened.picture(key, on: privatePage, in: scope, forAssistant: false)
        let originalLarge = try await reopened.picture(largeKey, on: privatePage, in: scope, forAssistant: false)
        XCTAssertEqual(restored, reviewed)
        XCTAssertEqual(recalled, [shared])
        XCTAssertEqual(original, png)
        XCTAssertEqual(originalLarge, large)

        // Old JSON from the existing single-page action still imports via the Files entry point.
        let legacy = directory.appendingPathComponent("page.json")
        let oldData = try await source.backup(privatePage, in: scope)
        try oldData.write(to: legacy)
        let legacyTarget = MemoryBook(directory: directory.appendingPathComponent("legacy"))
        let legacyPreview = try await legacyTarget.preview(from: legacy, in: scope)
        XCTAssertEqual(legacyPreview.additions, [privatePage])
        try await legacyTarget.restore(legacyPreview, in: scope)
        let legacyOriginal = try await legacyTarget.picture(largeKey, on: privatePage, in: scope, forAssistant: false)
        XCTAssertEqual(legacyOriginal, large)
        let duplicate = try await legacyTarget.preview(from: legacy, in: scope)
        XCTAssertEqual(duplicate.duplicates, 1)
        XCTAssertEqual(duplicate.pictureCount, 0)

        // A shared original survives forgetting one page and is retired with the last reference.
        try await reopened.forget(privatePage, in: scope)
        let retained = try await reopened.picture(key, on: shared, in: scope, forAssistant: false)
        XCTAssertEqual(retained, png)
        try await reopened.forget(shared, in: scope)
        let originals = targetDirectory.appendingPathComponent("PlanetJournal/RestoredOriginals")
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: originals.path).isEmpty)
    }

    @MainActor
    func testFileBackupRefusesMissingDamagedAndNewerFiles() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = MemoryBook(directory: directory)
        let target = MemoryBook(directory: directory.appendingPathComponent("target"))
        let scope = PlayGoalScope.personal
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let page = try await source.save(id: UUID(), in: scope, playerText: "My bridge", pictures: [png])
        let file = directory.appendingPathComponent("sample.petitjournal")
        try await source.writeBackup(to: file, in: scope, matching: [page])
        let valid = try Data(contentsOf: file)
        var damaged = valid
        damaged[damaged.count - 1] ^= 1
        var newer = valid
        newer[Data("petit-journal\n".utf8).count + 7] = 3
        for (contents, expected) in [(Data(valid.dropLast(8 + png.count)), MemoryBook.ArchiveProblem.missingPicture),
                                     (Data(valid.dropLast()), .damagedArchive), (damaged, .damagedArchive),
                                     (newer, .newerVersion)] {
            try contents.write(to: file)
            do {
                _ = try await target.preview(from: file, in: scope)
                XCTFail("Accepted invalid backup: \(expected)")
            } catch let problem as MemoryBook.ArchiveProblem {
                XCTAssertEqual(problem, expected)
            }
        }
        let unchanged = try await target.pages(in: scope)
        XCTAssertTrue(unchanged.isEmpty)
    }

    @MainActor
    func testJournalFileAndIndexLimitsAreCheckedBeforeDecoding() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let file = directory.appendingPathComponent("large.petitjournal")
        try Data("{}".utf8).write(to: file)
        let legacy = try FileHandle(forWritingTo: file)
        try legacy.truncate(atOffset: UInt64(JournalBackupFile.maximumLegacyBytes) + 1)
        try legacy.close()
        do {
            _ = try await book.preview(from: file, in: .personal)
            XCTFail("Accepted an oversized legacy file")
        } catch MemoryBook.ArchiveProblem.tooLarge {}

        let indexSize = UInt64(JournalBackupFile.maximumIndexBytes) + 1
        var header = JournalBackupFile.signature
        for number in [JournalBackupFile.version, indexSize] {
            var bigEndian = number.bigEndian
            withUnsafeBytes(of: &bigEndian) { header.append(contentsOf: $0) }
        }
        try header.write(to: file)
        let streamed = try FileHandle(forWritingTo: file)
        try streamed.truncate(atOffset: UInt64(header.count) + 32 + indexSize)
        try streamed.close()
        do {
            _ = try await book.preview(from: file, in: .personal)
            XCTFail("Accepted an oversized index inside a streamed file")
        } catch MemoryBook.ArchiveProblem.tooLarge {}
    }

    @MainActor
    func testInterruptedInstallAndDeletionRecoverFromCommittedReferences() async throws {
        enum Interrupted: Error { case simulated }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = MemoryBook(directory: directory)
        let targetDirectory = directory.appendingPathComponent("target")
        let originals = targetDirectory.appendingPathComponent("PlanetJournal/RestoredOriginals")
        let manager = FileManager.default
        let scope = PlayGoalScope.personal
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let otherPicture = png + Data([1])
        let page = try await source.save(id: UUID(), in: scope, playerText: "My bridge", pictures: [png])
        let kept = try await source.save(id: UUID(), in: scope, playerText: "My garden", pictures: [otherPicture])
        let file = directory.appendingPathComponent("book.petitjournal")
        let reviewed = try await source.pages(in: scope)
        try await source.writeBackup(to: file, in: scope, matching: reviewed)
        let key = try XCTUnwrap(page.pictures.first)
        let keptKey = try XCTUnwrap(kept.pictures.first)

        do {
            let target = MemoryBook(directory: targetDirectory) { checkpoint in
                if case .installed = checkpoint { throw Interrupted.simulated }
            }
            let preview = try await target.preview(from: file, in: scope)
            do {
                try await target.restore(preview, in: scope)
                XCTFail("Restore passed the interruption")
            } catch Interrupted.simulated {}
            let pages = try await target.pages(in: scope)
            XCTAssertTrue(pages.isEmpty)
            XCTAssertEqual(try manager.contentsOfDirectory(atPath: originals.path).count, 1)
        }

        do {
            let target = MemoryBook(directory: targetDirectory) { checkpoint in
                if case .referencesRetired = checkpoint { throw Interrupted.simulated }
            }
            let pages = try await target.pages(in: scope)
            XCTAssertTrue(pages.isEmpty)
            await target.recoverOriginalFiles()
            XCTAssertTrue(try manager.contentsOfDirectory(atPath: originals.path).isEmpty)

            let preview = try await target.preview(from: file, in: scope)
            try await target.restore(preview, in: scope)
            do {
                try await target.forget(page, in: scope)
                XCTFail("Deletion passed the interruption")
            } catch Interrupted.simulated {}
            let remaining = try await target.pages(in: scope)
            XCTAssertEqual(remaining, [kept])
            let group = try XCTUnwrap(manager.contentsOfDirectory(atPath: originals.path).first)
            XCTAssertTrue(manager.fileExists(atPath: originals.appendingPathComponent(group).appendingPathComponent(key).path))
        }

        let reopened = MemoryBook(directory: targetDirectory)
        let remaining = try await reopened.pages(in: scope)
        XCTAssertEqual(remaining, [kept])
        await reopened.recoverOriginalFiles()
        let group = try XCTUnwrap(manager.contentsOfDirectory(atPath: originals.path).first)
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: originals.appendingPathComponent(group).path), [keptKey])
        let retained = try await reopened.picture(keptKey, on: kept, in: scope, forAssistant: false)
        XCTAssertEqual(retained, otherPicture)
    }

    @MainActor
    func testStoppingBackupAndRestoreLeavesNeitherPartialOutputNorPages() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = MemoryBook(directory: directory)
        let targetDirectory = directory.appendingPathComponent("target")
        let target = MemoryBook(directory: targetDirectory)
        let scope = PlayGoalScope.personal
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let page = try await source.save(id: UUID(), in: scope, playerText: "My bridge", pictures: [png])
        let file = directory.appendingPathComponent("sample.petitjournal")
        let stopAfterPicture: MemoryBook.TransferProgress = { completed, _ in
            if completed == 1 { withUnsafeCurrentTask { $0?.cancel() } }
        }
        let export = Task {
            try await source.writeBackup(to: file, in: scope, matching: [page], progress: stopAfterPicture)
        }
        do {
            try await export.value
            XCTFail("Finished the backup after Stop")
        } catch is CancellationError {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))

        try await source.writeBackup(to: file, in: scope, matching: [page])
        let preview = try await target.preview(from: file, in: scope)
        let restore = Task { try await target.restore(preview, in: scope, progress: stopAfterPicture) }
        do {
            try await restore.value
            XCTFail("Committed pages after Stop")
        } catch is CancellationError {}
        let unchanged = try await target.pages(in: scope)
        XCTAssertTrue(unchanged.isEmpty)
        // Nothing joins the journal's own folder before every picture has been checked.
        let originals = targetDirectory.appendingPathComponent("PlanetJournal/RestoredOriginals")
        XCTAssertFalse(FileManager.default.fileExists(atPath: originals.path))
        try await target.restore(preview, in: scope)
        let restored = try await target.pages(in: scope)
        XCTAssertEqual(restored, [page])
    }

    @MainActor
    func testScreenshotSearchAndFollowUpRecheckPageAccess() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sample-crop-bag", withExtension: "png", subdirectory: "Fixtures"))
        let bag = try Data(contentsOf: url)
        let blank = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let entry = try await book.save(id: UUID(), in: .personal, title: "Harvest", pictures: [blank, bag],
                                       happenedAt: Date(timeIntervalSince1970: 0))
        _ = try await book.save(id: UUID(), in: .personal, title: "Hidden", pictures: [bag], allowsRecall: false)
        for _ in 0..<4 {
            _ = try await book.save(id: UUID(), in: .personal, playerText: "Newer entry", pictures: [blank])
        }
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), memories: book)
        let tools = try await session.catalogue()
        let search = #"{"picture_text":"Wheat"}"#
        let hit = try await tools.reply("search_journal_pages", argumentsJSON: search)
        XCTAssertEqual(hit.pageIDs, [entry.id])
        XCTAssertTrue(hit.text.contains("number(s) 2 on this page"))
        XCTAssertFalse(hit.text.contains("Hidden"))
        XCTAssertFalse(hit.text.contains("Wheat"))
        for _ in 0..<8 {
            _ = try await book.save(id: UUID(), in: .personal, playerText: "Newer entry", pictures: [blank])
        }
        let exhaustedBatch = try await tools.reply("search_journal_pages", argumentsJSON: search)
        XCTAssertTrue(exhaustedBatch.pageIDs.isEmpty)
        XCTAssertTrue(exhaustedBatch.text.contains("More at offset 12."))
        XCTAssertFalse(exhaustedBatch.text.contains("No matching pages here."))
        let nextBatch = try await tools.reply("search_journal_pages", argumentsJSON: #"{"picture_text":"Wheat","offset":12}"#)
        XCTAssertEqual(nextBatch.pageIDs, [entry.id])
        let recent = try await tools.reply("search_journal_pages", argumentsJSON: "{}")
        XCTAssertFalse(recent.pageIDs.contains(entry.id))
        let exact = #"{"entry_id":"\#(entry.id)"}"#
        let again = try await tools.reply("search_journal_pages", argumentsJSON: exact)
        XCTAssertEqual(again.pageIDs, [entry.id])
        let original = try await book.recalledPicture(on: entry.id, number: 2, in: .personal)
        XCTAssertEqual(original, bag)
        try await book.revise(entry, in: .personal, correction: "", allowsRecall: false)
        for request in [search, exact] {
            let hidden = try await tools.reply("search_journal_pages", argumentsJSON: request)
            XCTAssertTrue(hidden.pageIDs.isEmpty)
            XCTAssertFalse(hidden.text.contains("Harvest"))
        }
        await session.close()
    }

    @MainActor
    func testRecallVisibleQuestRowsFromTheOriginalPicture() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let image = try XCTUnwrap(Bundle.module.url(forResource: "sample-visible-quest-list", withExtension: "png", subdirectory: "Fixtures"))
        let capture = Date(timeIntervalSince1970: 1_795_000_000)
        let page = try await book.save(id: UUID(), in: .personal, title: "Quest · Screenshot", pictures: [Data(contentsOf: image)], happenedAt: capture)
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), memories: book)
        let tools = try await session.catalogue()
        let request = #"{"entry_id":"\#(page.id)","reference_picture":1}"#
        let reply = try await tools.reply("search_journal_pages", argumentsJSON: request)
        XCTAssertEqual(reply.pageIDs, [page.id])
        XCTAssertTrue(reply.text.contains("Player-supplied screenshot date · " + capture.ISO8601Format()), reply.text)
        XCTAssertTrue(reply.text.contains("Tracked quest · The warm spring"), reply.text)
        XCTAssertTrue(reply.text.contains("Travel via the bridge"), reply.text)
        XCTAssertTrue(reply.text.contains("Collect water jars · Planet Outdoors"), reply.text)
        XCTAssertTrue(reply.text.contains("Plant a seed · Planet Outdoors"), reply.text)
        XCTAssertFalse(reply.text.contains("Garden chapter · Planet Outdoors"), reply.text)
        try await book.revise(page, in: .personal, correction: "", allowsRecall: false)
        let hidden = try await tools.reply("search_journal_pages", argumentsJSON: request)
        XCTAssertTrue(hidden.pageIDs.isEmpty)
        XCTAssertFalse(hidden.text.contains("Collect water jars"), hidden.text)
        await session.close()
    }

    @MainActor
    func testReadChecklistFromSavedScreenshotWithoutSavingRecognizedText() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let image = try XCTUnwrap(Bundle.module.url(forResource: "sample-setup-checklist", withExtension: "png", subdirectory: "Fixtures"))
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "one"))
        let page = try await book.save(id: UUID(), in: scope, title: "Garden idea", pictures: [Data(contentsOf: image)])
        let journal = PlayGoalJournal()
        let slot = BackpackSlot(sample: Data(repeating: 100, count: 240), quantity: 1, confident: true)
        let match = try JSONDecoder().decode(CatalogueReader.SearchMatch.self, from:
            Data(#"{"id":"furniture.999999","kind":"furniture","slug":"garden-bench","name":"Garden Bench"}"#.utf8))
        let identified = try await CatalogueReader.shared.backpackItem(match)
        let date = Date(timeIntervalSince1970: 3600)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, memories: book)
        let tools = try await session.catalogue()
        let request = #"{"entry_id":"\#(page.id)","reference_picture":1}"#
        let reference = try await tools.reply("search_journal_pages", argumentsJSON: request)
        XCTAssertEqual(reference.pageIDs, [page.id])
        XCTAssertTrue(reference.text.contains("Setup checklist · Pocket Park"), reference.text)
        XCTAssertTrue(reference.text.contains("Garden Bench"), reference.text)
        XCTAssertTrue(reference.text.contains("requirements at capture"), reference.text)
        XCTAssertTrue(reference.text.contains("Screenshot capture time unknown"), reference.text)
        XCTAssertFalse(reference.text.contains("furniture.999999"))
        let compare = #"{"entry_id":"\#(page.id)","reference_picture":1,"compare_bag":true}"#
        let unknown = try await tools.reply("search_journal_pages", argumentsJSON: compare)
        XCTAssertTrue(unknown.text.contains("No matching count saved"), unknown.text)
        let originalPlan = try await journal.identifySlot(slot, name: "", grade: nil, catalogueItem: identified,
                                                          quantity: 1, replacing: nil, in: scope, takenAt: date)
        let comparison = try await tools.reply("search_journal_pages", argumentsJSON: compare)
        XCTAssertTrue(comparison.text.contains("1 counted on " + date.ISO8601Format()), comparison.text)
        XCTAssertTrue(comparison.text.contains("furniture.999999"), comparison.text)
        XCTAssertTrue(comparison.text.contains("Recorded count is 1 short"), comparison.text)
        let after = try await journal.read(scope)
        XCTAssertEqual(after.ingredientBag, originalPlan.ingredientBag)
        let anotherMatch = try JSONDecoder().decode(CatalogueReader.SearchMatch.self, from:
            Data(#"{"id":"furniture.999998","kind":"furniture","slug":"another-bench","name":"Garden Bench"}"#.utf8))
        let another = try await CatalogueReader.shared.backpackItem(anotherMatch)
        let otherSlot = BackpackSlot(sample: Data(repeating: 200, count: 240), quantity: 4, confident: true)
        _ = try await journal.identifySlot(otherSlot, name: "", grade: nil, catalogueItem: another,
                                           quantity: 4, replacing: nil, in: scope, takenAt: date)
        let ambiguous = try await tools.reply("search_journal_pages", argumentsJSON: compare)
        XCTAssertTrue(ambiguous.text.contains("Several identified stacks match"), ambiguous.text)
        let screenshot = try await ScreenshotText.read(Data(contentsOf: image))
        var goal = page.goalDraft()
        goal.setup = SavedSetup(capturedAt: page.happenedAt, items: screenshot.setupRequirements.map { requirement in
            .init(requirement: requirement, selected: requirement.name == "Garden Bench" ? another : nil)
        })
        _ = try await journal.save(goal, in: scope)
        let chosen = try await tools.reply("search_journal_pages", argumentsJSON: compare)
        XCTAssertTrue(chosen.text.contains("Saved setup choices"), chosen.text)
        XCTAssertTrue(chosen.text.contains("furniture.999998"), chosen.text)
        XCTAssertTrue(chosen.text.contains("Recorded count covers this number"), chosen.text)
        let saved = try await book.pages(in: scope)
        XCTAssertEqual(saved, [page])
        _ = try await book.revise(page, in: scope, correction: "", allowsRecall: false)
        let hidden = try await tools.reply("search_journal_pages", argumentsJSON: compare)
        XCTAssertTrue(hidden.pageIDs.isEmpty)
        XCTAssertFalse(hidden.text.contains("Garden Bench"), hidden.text)
        XCTAssertFalse(hidden.text.contains("furniture.999999"), hidden.text)
        await session.close()
    }

    @MainActor
    func testAssistantFindsOnlyPicturesFromTheRequestedDay() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let start = try XCTUnwrap(PlanetReading.instant("2026-03-28T23:00:00Z"))
        let end = try XCTUnwrap(PlanetReading.instant("2026-03-29T22:00:00Z"))
        let first = try await book.save(id: UUID(), in: .personal, pictures: [png], happenedAt: start)
        _ = try await book.save(id: UUID(), in: .personal, pictures: [png], happenedAt: end)
        _ = try await book.save(id: UUID(), in: .personal, pictures: [png], happenedAt: start, allowsRecall: false)
        _ = try await book.save(id: UUID(), in: .personal, playerText: "No photo", happenedAt: start)
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), memories: book)
        let tools = try await session.catalogue()
        let window = #"{"pictures_only":true,"since":"2026-03-29T00:00:00+01:00","before":"2026-03-30T00:00:00+02:00"}"#
        let response = try await tools.reply("search_journal_pages", argumentsJSON: window)
        XCTAssertEqual(response.pageIDs, [first.id])
        await session.close()
    }

    @MainActor
    func testLegendRecallUsesCurrentLinksAndPagePermissions() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let goals = PlayGoalJournal()
        let first = try await book.save(id: UUID(), in: .personal, playerText: "The bridge at dusk")
        let later = try await book.save(id: UUID(), in: .personal, playerText: "The bridge after rain")
        try await book.revise(later, in: .personal, correction: "The ripple was a leaf", allowsRecall: true)
        _ = try await book.save(id: UUID(), in: .personal, playerText: "The bridge on an unrelated walk")
        var goal = try await goals.change(.save, title: "The bridge legend", in: .personal)
        goal.journalPageID = first.id
        goal.addSupportingJournalPage(later.id)
        try await goals.save(goal, in: .personal)

        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: goals, memories: book)
        let tools = try await session.catalogue()
        let request = #"{"goal_id":"\#(goal.id)","query":"bridge"}"#
        let reply = try await tools.reply("search_journal_pages", argumentsJSON: request)
        XCTAssertEqual(Set(reply.pageIDs), [first.id, later.id])
        XCTAssertTrue(reply.text.contains("The ripple was a leaf"))
        XCTAssertFalse(reply.text.contains("unrelated walk"))

        try await book.revise(first, in: .personal, correction: "", allowsRecall: false)
        let visible = try await tools.reply("search_journal_pages", argumentsJSON: request)
        XCTAssertEqual(visible.pageIDs, [later.id])
        XCTAssertFalse(visible.text.contains("dusk"))

        goal.removeSupportingJournalPage(later.id)
        try await goals.save(goal, in: .personal)
        let changed = try await tools.reply("search_journal_pages", argumentsJSON: request)
        XCTAssertTrue(changed.pageIDs.isEmpty)
        XCTAssertFalse(changed.text.contains("ripple"))
        XCTAssertFalse(changed.text.contains("dusk"))
        await session.close()
    }

    @MainActor
    func testFreshAssistantReadsCurrentCorrectionAndLosesAccessImmediately() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let page = try await book.save(id: UUID(), in: .personal, playerText: "Moved the bench",
                                      agentNote: "Maybe winter")
        let corrected = try await book.revise(page, in: .personal, correction: "Sunset", allowsRecall: true)
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), memories: book)
        let tools = try await session.catalogue()
        let query = #"{"query":"bench"}"#
        let response = try await tools.reply("search_journal_pages", argumentsJSON: query)
        XCTAssertTrue(response.text.contains("Sunset"))
        XCTAssertTrue(response.text.contains("Maybe winter"))
        XCTAssertEqual(response.pageIDs, [page.id])
        let today = try await tools.reply("search_journal_pages", argumentsJSON: #"{"period":"today"}"#)
        XCTAssertTrue(today.text.contains("Device calendar"))
        XCTAssertEqual(today.pageIDs, [page.id])
        let last = try await tools.reply("search_journal_pages", argumentsJSON: #"{"period":"last_weekend"}"#)
        XCTAssertTrue(last.pageIDs.isEmpty)
        XCTAssertTrue(last.text.contains("Device calendar"))
        XCTAssertTrue(LocalPlanetSession.Reply(operation: response.operation, text: response.text).pageIDs.isEmpty)
        try await book.revise(corrected, in: .personal, correction: "Sunset", allowsRecall: false)
        let after = try await tools.reply("search_journal_pages", argumentsJSON: query)
        XCTAssertFalse(after.text.contains("Sunset"))
        XCTAssertFalse(after.text.contains("Maybe winter"))
        XCTAssertTrue(after.pageIDs.isEmpty)
        await session.close()
        let sample = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(),
                                                       samplePrices: true, memories: book)
        let sampleTools = try await sample.catalogue()
        XCTAssertFalse(sampleTools.contains("search_journal_pages"))
        XCTAssertFalse(sampleTools.contains("make_journal_book"))
        await sample.close()
        let ordinary = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal())
        let defaultTools = try await ordinary.catalogue()
        XCTAssertFalse(defaultTools.contains("search_journal_pages"))
        XCTAssertFalse(defaultTools.contains("make_journal_book"))
        await ordinary.close()
    }

    @MainActor
    func testReunionAcrossRestartsScopesAndCorrections() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let role = PlanetReading.Role(uid: "42", server: "garden")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let id = UUID()
        let date = Date(timeIntervalSince1970: 12345)
        let first = try await MemoryBook(directory: directory).save(id: id, in: scope, playerText: "Face the sunset",
            agentNote: "Try the bench in winter", pictures: [png], happenedAt: date)
        let book = MemoryBook(directory: directory)
        let retry = try await book.save(id: id, in: scope, playerText: "Face the sunset",
            agentNote: "Try the bench in winter", pictures: [png], happenedAt: date)
        XCTAssertEqual(first, retry)
        let matches = try await book.recall("sunset bench", in: scope)
        XCTAssertEqual(matches, [first])
        XCTAssertFalse(first.matches("winter", voice: .player))
        XCTAssertFalse(first.matches("sunset", voice: .agent))
        let key = try XCTUnwrap(first.pictures.first)
        let bytes = try await book.picture(key, on: first, in: scope, forAssistant: true)
        XCTAssertEqual(bytes, png)
        for other in [PlayGoalScope.personal, PlayGoalScope(journalID: UUID(), role: role),
                      PlayGoalScope(journalID: try XCTUnwrap(scope.journalID), role: .init(uid: "43", server: "garden"))] {
            let pages = try await book.pages(in: other)
            XCTAssertTrue(pages.isEmpty)
            do {
                _ = try await book.picture(key, on: first, in: other, forAssistant: false)
                XCTFail("Opened a picture in the wrong journal")
            } catch MemoryBook.Problem.unavailable {}
        }
        let second = try await book.save(id: UUID(), in: scope, pictures: [png])
        let changed = try await book.revise(first, in: scope, correction: "Actually it was glare", allowsRecall: false)
        let visible = try await book.recall("", in: scope)
        XCTAssertEqual(visible, [second])
        for page in [first, changed] {
            do {
                _ = try await book.picture(key, on: page, in: scope, forAssistant: true)
                XCTFail("Opened a private picture by using an old page or known ID")
            } catch MemoryBook.Problem.unavailable {}
        }
        do {
            try await book.clear(scope, matching: [second, first])
            XCTFail("Deleted newer changes")
        } catch MemoryBook.Problem.changed {}
        try await book.forget(second, in: scope)
        let local = try await book.picture(key, on: changed, in: scope, forAssistant: false)
        XCTAssertEqual(local, png)
        let reopened = MemoryBook(directory: directory)
        let remaining = try await reopened.pages(in: scope)
        XCTAssertEqual(remaining, [changed])
        try await reopened.clear(scope, matching: remaining)
        let empty = try await reopened.pages(in: scope)
        XCTAssertTrue(empty.isEmpty)
    }

    @MainActor
    func testRemovingAPictureKeepsBothVoicesAndOtherCopies() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let first = try await book.save(id: UUID(), in: .personal, playerText: "Bench", agentNote: "Lamp", pictures: [png, png])
        let second = try await book.save(id: UUID(), in: .personal, pictures: [png])
        let one = try await book.revise(first, in: .personal, correction: "Right", allowsRecall: true, removingPictures: [0])
        XCTAssertEqual(one.pictures, second.pictures)
        let none = try await book.revise(one, in: .personal, correction: "Right", allowsRecall: true, removingPictures: [0])
        XCTAssertTrue(none.pictures.isEmpty)
        XCTAssertEqual(none.playerText, "Bench")
        XCTAssertEqual(none.agentNote, "Lamp")
        XCTAssertEqual(none.correction, "Right")
        do {
            _ = try await book.recalledPicture(on: first.id, number: 1, in: .personal)
            XCTFail("Opened a removed picture")
        } catch MemoryBook.Problem.unavailable {}
        do {
            try await book.revise(second, in: .personal, correction: "", allowsRecall: true, removingPictures: [0])
            XCTFail("Left an empty page")
        } catch MemoryBook.Problem.empty {}
        let reopened = MemoryBook(directory: directory)
        let survivor = try await reopened.recalledPicture(on: second.id, number: 1, in: .personal)
        XCTAssertEqual(survivor, png)
    }

    @MainActor
    func testFailedImageNeverSilentlyCreatesTextOnlyEntry() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        do {
            try await book.save(id: UUID(), in: .personal, playerText: "My bridge", pictures: [Data([1, 2])])
            XCTFail("Accepted invalid image")
        } catch MemoryBook.Problem.unreadableImage {}
        let pages = try await book.pages(in: .personal)
        XCTAssertTrue(pages.isEmpty)
    }
}
