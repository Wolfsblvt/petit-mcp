import Foundation
import XCTest
@testable import PlanetCore
import PlanetTools

final class ScreenshotReferenceTests: XCTestCase {
    func testPublishedVignetteDraftRetainsItsSourceAndFlexibleRequirements() async throws {
        let table = try JSONDecoder().decode(ReferenceTable.self, from: Data(#"{"title":{"eng":"Sample Vignettes"},"sections":[{"id":"eco","columns":[{"key":"name","label":{"eng":"Vignette"}},{"key":"items","label":{"eng":"Specific items"}},{"key":"other","label":{"eng":"Flexible items"}}],"rows":[{"name":{"eng":"Sample Garden"},"items":[{"ref":"furniture.10","name":{"eng":"Bench"},"qty":2}],"other":{"eng":"Flower x2; Shrub x3"}},{"name":{"eng":"Sample Thicket"},"other":{"eng":"Shrub x4"}}]}]}"#.utf8))
        let stamp = Date(timeIntervalSince1970: 3600)
        let row = try XCTUnwrap(table.matches(query: "Sample Garden").first)
        let draft = try XCTUnwrap(row.vignetteGoal(readAt: stamp))
        let setup = try XCTUnwrap(draft.setup)
        XCTAssertEqual(setup.referenceURL, ReferenceTable.source("vignettes"))
        XCTAssertEqual(setup.referenceReadAt, stamp)
        XCTAssertNil(setup.capturedAt)
        XCTAssertEqual(setup.gatheringTargets, ["furniture.10": 2])
        XCTAssertEqual(setup.items.map(\.name), ["Bench", "Flower", "Shrub"])
        XCTAssertEqual(setup.items.map(\.quantity), [2, 2, 3])
        let journal = PlayGoalJournal()
        let plan = try await journal.read(.personal)
        XCTAssertTrue(setup.items[1].comparison(in: plan).contains("confirmed qualifies"))
        let restored = try JSONDecoder().decode(SavedSetup.self, from: JSONEncoder().encode(setup))
        XCTAssertEqual(restored, setup)
        let categoryRow = try XCTUnwrap(table.matches(query: "Sample Thicket").first)
        let categorySetup = try XCTUnwrap(categoryRow.vignetteGoal(readAt: stamp)?.setup)
        XCTAssertEqual(categorySetup.items.first?.quantity, 4)
        XCTAssertTrue(categorySetup.gatheringTargets.isEmpty)
    }

    func testBackpackSearchOnlyProvidesPublicCatalogueIconLinks() throws {
        let valid = "https://cdn.miracleparade.com/icons/example.webp"
        for (link, expected) in [(valid, valid), ("https://another.example/icons/example.webp", nil),
                                 ("http://cdn.miracleparade.com/icons/example.webp", nil),
                                 ("https://cdn.miracleparade.com/private/example.webp", nil)] {
            let payload = try JSONSerialization.data(withJSONObject: ["id": "furniture.1", "kind": "furniture",
                "slug": "fixture-bench", "name": "Bench", "icon": link])
            let match = try JSONDecoder().decode(CatalogueReader.SearchMatch.self, from: payload)
            XCTAssertEqual(match.iconURL?.absoluteString, expected)
            XCTAssertTrue(match.canLinkBackpack)
        }
        let noIcon = try JSONDecoder().decode(CatalogueReader.SearchMatch.self, from:
            Data(#"{"id":"furniture.1","kind":"furniture","slug":"fixture-bench","name":"Bench"}"#.utf8))
        XCTAssertNil(noIcon.iconURL)
        XCTAssertTrue(noIcon.canLinkBackpack)
    }

    private func reading(_ values: [(String, CGFloat, CGFloat)]) -> ScreenshotText {
        ScreenshotText(lines: values.map { $0.0 }, boxes: values.map {
            CGRect(x: $0.1, y: $0.2, width: 0.1, height: 0.02)
        })
    }

    func testBackpackBalanceIsAnExplicitSuggestionAcrossPanelWidths() {
        for (label, x) in [("Consumables", CGFloat(0.68)), ("Other", CGFloat(0.80))] {
            let photo = reading([(label, x, 0.95), ("154", 0.93, 0.95), ("52", 0.82, 0.82),
                                 ("Default", 0.80, 0.08)])
            XCTAssertEqual(photo.suggestedSubject, .inventory)
            XCTAssertEqual(photo.backpackBalanceSuggestion, 154)
            XCTAssertTrue(photo.automaticStacks().isEmpty)
        }
        XCTAssertNil(reading([("Other", 0.8, 0.95), ("154", 0.93, 0.75)]).backpackBalanceSuggestion)
        XCTAssertNil(reading([("Backpack", 0.8, 0.95), ("154", 0.93, 0.95)]).backpackBalanceSuggestion)
        XCTAssertNil(reading([("Consumables", 0.68, 0.95), ("154", 0.82, 0.95), ("52", 0.93, 0.95)]).backpackBalanceSuggestion)
        let joined = reading([("Consumables 154", 0.68, 0.95), ("52", 0.93, 0.7)])
        XCTAssertEqual(joined.backpackBalanceSuggestion, 154)
        XCTAssertEqual(joined.suggestedSubject, .inventory)
        XCTAssertTrue(joined.automaticStacks().isEmpty)
    }

    func testBackpackBalanceCanBeReadFromAnUltrawideFixture() async throws {
        let image = try XCTUnwrap(Bundle.module.url(forResource: "sample-backpack-balance", withExtension: "png", subdirectory: "Fixtures"))
        let recognized = try await ScreenshotText.read(Data(contentsOf: image))
        XCTAssertEqual(recognized.suggestedSubject, .inventory)
        XCTAssertEqual(recognized.backpackBalanceSuggestion, 264)
        XCTAssertTrue(recognized.automaticStacks().isEmpty)
    }

    func testDesktopPlacementControlsCanIncludeTheirKeycaps() {
        for exit in ["Exit", "Esc Exit"] {
            let photo = reading([("Q Rotate 90° E", 0.84, 0.32), ("F Confirm", 0.85, 0.2), (exit, 0.85, 0.12)])
            XCTAssertEqual(photo.suggestedSubject, .placement)
            XCTAssertTrue(photo.automaticStacks().isEmpty)
        }
        XCTAssertNil(reading([("Rotate 90°", 0.84, 0.32), ("F Confirm", 0.85, 0.2)]).suggestedSubject)
    }

    func testReadsSelectedObjectiveAcrossColumnsWithoutOtherQuestOrAccountText() {
        let photo = reading([
            ("Time Remaining: 9d", 0.53, 0.9), ("Find the orchard", 0.52, 0.85),
            ("Current Area", 0.52, 0.8), ("Collect shells", 0.1, 0.79),
            ("Visit the farm", 0.54, 0.73), ("The old farm is quiet.", 0.52, 0.67),
            ("Stop Tracking", 0.86, 0.1), ("UID 1234", 0.93, 0.02)
        ])
        XCTAssertEqual(photo.referenceNote, "Tracked quest · Find the orchard\nVisit the farm\nAt capture · Time Remaining: 9d")
        XCTAssertNil(reading([("Current Area", 0.5, 0.8), ("Stop Tracking", 0.8, 0.1)]).referenceNote)
    }

    func testGameplayPhotoOffersWrappedObjectiveWithoutTurningIntoAQuestLog() {
        for x: CGFloat in [0.032, 0.045] {
            let photo = reading([
                ("Backpack", 0.9, 0.9), ("Planetmaker", 0.8, 0.9),
                ("The orchard", x, 0.76), ("Go to the farm", x, 0.72),
                ("via the bridge", x, 0.69), ("Another label", x, 0.60),
                ("Show Cursor", x, 0.04), ("UID 1234", 0.91, 0.01)
            ])
            XCTAssertNil(photo.suggestedSubject)
            XCTAssertEqual(photo.referenceNote, "Tracked quest · The orchard\nGo to the farm via the bridge")
            XCTAssertTrue(photo.automaticStacks().isEmpty)
        }
        XCTAssertNil(reading([("Backpack", 0.9, 0.9), ("The orchard", 0.04, 0.76),
                              ("Go to the farm", 0.04, 0.72)]).referenceNote)
        XCTAssertNil(reading([("Backpack", 0.9, 0.9), ("Starcove", 0.8, 0.9),
                              ("The orchard", 0.04, 0.76), ("Outside", 0.04, 0.56)]).referenceNote)
    }

    func testQuestLogIncludesWrappedObjectiveWithoutDescriptionOrAnotherObjective() {
        let photo = reading([
            ("The night orchard", 0.53, 0.86), ("Current Area", 0.53, 0.8),
            ("Travel to the orchard", 0.55, 0.743), ("via the lantern bridge", 0.55, 0.714),
            ("• Ask about the parcel", 0.55, 0.682), ("A warm light guides the way.", 0.53, 0.57),
            ("Stop Tracking", 0.86, 0.1)
        ])
        XCTAssertEqual(photo.suggestedSubject, .quest)
        XCTAssertEqual(photo.referenceNote, "Tracked quest · The night orchard\nTravel to the orchard via the lantern bridge")
    }

    func testReadingAnUntrackedQuestDoesNotClaimItIsTracked() {
        let photo = reading([
            ("Story", 0.1, 0.93), ("The night orchard", 0.53, 0.86),
            ("Current Area", 0.53, 0.8), ("Visit the orchard", 0.55, 0.74), ("Track", 0.85, 0.1)
        ])
        XCTAssertEqual(photo.suggestedSubject, .quest)
        XCTAssertEqual(photo.referenceNote, "Quest · The night orchard\nVisit the orchard")
    }

    func testQuestListRowsRetainSeparateVisibleObjectivesAcrossWidths() {
        for left: CGFloat in [0.11, 0.16] {
            let photo = reading([
                ("Main", 0.08, 0.95), ("Story", 0.05, 0.90),
                ("Nurture the garden", left, 0.82), ("Collect water jars", left + 0.02, 0.74),
                ("Planet Outdoors", left + 0.02, 0.70),
                ("New roots", left, 0.63), ("Plant a seed", left + 0.02, 0.55),
                ("Planet Outdoors", left + 0.02, 0.51),
                ("A winter outing", left, 0.44), ("The warm spring", left + 0.02, 0.36),
                ("Planet Outdoors", left + 0.02, 0.32),
                ("The warm spring", 0.52, 0.86), ("Current Area", 0.52, 0.80),
                ("Travel via the bridge", 0.55, 0.74), ("Stop Tracking", 0.86, 0.10)
            ])
            XCTAssertEqual(photo.referenceNote, "Tracked quest · The warm spring\nTravel via the bridge")
            XCTAssertEqual(photo.visibleQuests, [
                .init(title: "Collect water jars", area: "Planet Outdoors"),
                .init(title: "Plant a seed", area: "Planet Outdoors"),
                .init(title: "The warm spring", area: "Planet Outdoors")
            ])
        }
        XCTAssertTrue(reading([("Planet Outdoors", 0.12, 0.70), ("Backpack", 0.8, 0.9)]).visibleQuests.isEmpty)
        XCTAssertTrue(reading([("Story", 0.05, 0.90), ("Chapter", 0.12, 0.80),
                              ("Planet Outdoors", 0.12, 0.50), ("Current Area", 0.52, 0.80)]).visibleQuests.isEmpty)
    }

    func testSetupUsesOnlyMatchedRowsAndKeepsRewardSeparate() {
        let photo = reading([
            ("Pocket park", 0.7, 0.85), ("• Setup Checklist", 0.71, 0.78),
            ("Bench", 0.74, 0.7), ("x2", 0.91, 0.702), ("Trees × 3", 0.74, 0.6),
            ("Fence", 0.74, 0.51), ("x4", 0.91, 0.47), ("Requirements", 0.71, 0.4),
            ("Size up to 3 × 3", 0.72, 0.3), ("Setup Reward", 0.04, 0.2),
            ("300", 0.05, 0.1), ("Not Set Up", 0.47, 0.1)
        ])
        XCTAssertEqual(photo.referenceNote, "Setup checklist · Pocket park\nBench x2\nTrees × 3\nSize up to 3 × 3\nNot set up at capture")
        XCTAssertEqual(photo.setupRequirements, [.init(name: "Bench", quantity: 2), .init(name: "Trees", quantity: 3)])
        XCTAssertTrue(photo.automaticStacks().isEmpty)
    }

    func testSelectedSetupItemUsesExactCatalogueIdentity() async throws {
        let photo = reading([("Pocket park", 0.7, 0.85), ("Setup Checklist", 0.71, 0.78),
                             ("Bench x2", 0.74, 0.7), ("Requirements", 0.71, 0.4)])
        let requirement = try XCTUnwrap(photo.setupRequirements.first)
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "one"))
        let journal = PlayGoalJournal()
        let first = try JSONDecoder().decode(CatalogueReader.SearchMatch.self, from:
            Data(#"{"id":"furniture.1","kind":"furniture","slug":"bench-one","name":"Bench"}"#.utf8))
        let second = try JSONDecoder().decode(CatalogueReader.SearchMatch.self, from:
            Data(#"{"id":"furniture.2","kind":"furniture","slug":"bench-two","name":"Bench"}"#.utf8))
        let firstItem = try await CatalogueReader.shared.backpackItem(first)
        let secondItem = try await CatalogueReader.shared.backpackItem(second)
        let time = Date(timeIntervalSince1970: 3600)
        let one = BackpackSlot(sample: Data(repeating: 100, count: 240), quantity: 1, confident: true)
        let two = BackpackSlot(sample: Data(repeating: 200, count: 240), quantity: 4, confident: true)
        _ = try await journal.identifySlot(one, name: "", grade: nil, catalogueItem: firstItem,
                                           quantity: 1, replacing: nil, in: scope, takenAt: time)
        let plan = try await journal.identifySlot(two, name: "", grade: nil, catalogueItem: secondItem,
                                                  quantity: 4, replacing: nil, in: scope, takenAt: time)
        XCTAssertTrue(requirement.backpackComparison(in: plan).contains("Several identified stacks match"))
        XCTAssertTrue(requirement.backpackComparison(in: plan, selected: firstItem).contains("Recorded count is 1 short"))
        XCTAssertTrue(requirement.backpackComparison(in: plan, selected: secondItem).contains("Recorded count covers this number"))
        var goal = PlayGoal(title: "Pocket park", minutes: 10)
        goal.setup = SavedSetup(capturedAt: time, items: [
            .init(requirement: requirement, selected: secondItem),
            .init(requirement: .init(name: "Trees", quantity: 3), selected: nil)
        ])
        _ = try await journal.save(goal, in: scope)
        let reread = try await journal.read(scope)
        XCTAssertEqual(reread.ingredientBag, plan.ingredientBag)
        let saved = try XCTUnwrap(reread.goals.first?.setup)
        XCTAssertEqual(saved, goal.setup)
        XCTAssertEqual(saved.gatheringTargets, ["furniture.2": 2])
        XCTAssertTrue(saved.items[0].comparison(in: reread).contains("Recorded count covers this number"))
        XCTAssertTrue(saved.items[1].label.contains("exact item unconfirmed"))
        XCTAssertEqual(reread.findGoals("furniture.2").first?.id, goal.id)
        XCTAssertTrue(reread.findGoals("furniture.1").isEmpty)
        let decoded = try JSONDecoder().decode(PlayGoal.self, from: JSONEncoder().encode(goal))
        XCTAssertEqual(decoded.setup, goal.setup)
        let advice = LocalPlanetSession.firstMoves(plan: reread, agenda: reread.agenda(), progress: nil)
        XCTAssertTrue(advice.contains { $0.contains("Recorded count covers this number") })
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal)
        let reply = try await session.reply("list_play_goals", goalQuery: "furniture.2")
        XCTAssertEqual(reply.goal?.id, goal.id)
        XCTAssertTrue(reply.text.contains("Recorded count covers this number"), reply.text)
        await session.close()
    }

    func testReadsTrackedObjectiveWhenTheTopShortcutsShareAnOCRLine() {
        for shortcuts in ["Planetmaker Backpack", "PlanetmakerBackpack", "Loomix Footprints Backpack"] {
            let photo = reading([
                (shortcuts, 0.8, 0.9),
                ("The orchard", 0.04, 0.76), ("Go to the farm", 0.04, 0.72)
            ])
            XCTAssertNil(photo.suggestedSubject)
            XCTAssertEqual(photo.referenceNote, "Tracked quest · The orchard\nGo to the farm")
        }
    }
}
