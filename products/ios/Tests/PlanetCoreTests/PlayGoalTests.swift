import Foundation
import PlanetCore
import XCTest

final class PlayGoalTests: XCTestCase {
    func testPersonalStepsAreReservedFirstAndCompletionBelongsToOneOccurrence() async throws {
        let calendar = Calendar(identifier: .gregorian)
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 10)))
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: day))
        let nextWeek = try XCTUnwrap(calendar.date(byAdding: .day, value: 7, to: day))
        let journal = PlayGoalJournal()
        let step = PersonalVisitStep(title: "Rearrange the porch", minutes: 5, repeats: .weekly, at: day)
        let untimed = PersonalVisitStep(title: "Take a picture", minutes: 0, at: day)
        let goal = PlayGoal(title: "Check for seeds", minutes: 6)
        try await journal.save(goal, in: .personal)
        try await journal.savePersonalStep(step, in: .personal)
        let plan = try await journal.savePersonalStep(untimed, in: .personal)

        let limited = plan.agenda(availableMinutes: 10, on: day, calendar: calendar)
        XCTAssertEqual(limited.personalSteps, [step, untimed])
        XCTAssertEqual(limited.personalMinutes, 5)
        XCTAssertEqual(limited.outsideBudget, [goal])
        XCTAssertEqual(limited.longerVisit?.minutes, 11)
        XCTAssertEqual(limited.remainingMinutes, 5)
        XCTAssertEqual(plan.agenda(availableMinutes: 3, on: day, calendar: calendar).personalOverage, 2)

        let completed = try await journal.setPersonalStepCompleted(true, id: step.id, in: .personal, at: day, calendar: calendar)
        XCTAssertEqual(completed.agenda(availableMinutes: 10, on: day, calendar: calendar).selected, [goal])
        XCTAssertEqual(completed.agenda(on: tomorrow, calendar: calendar).personalSteps, [])
        XCTAssertEqual(completed.agenda(on: nextWeek, calendar: calendar).personalSteps.map(\.id), [step.id])

        let copy = PlayGoalJournal()
        let bytes = try await journal.exportPlan(in: .personal)
        let preview = try await copy.previewPlan(bytes, in: .personal)
        let restored = try await copy.restore(preview)
        XCTAssertEqual(restored.personalSteps, completed.personalSteps)
        let deleted = try await copy.removePersonalStep(step.id, in: .personal)
        XCTAssertEqual(deleted.personalSteps, [untimed])
    }

    func testSupportingJournalPagesSurvivePlanTransferIndependentlyOfTheOriginal() async throws {
        let journal = PlayGoalJournal()
        var goal = PlayGoal(title: "The fish under the bridge")
        let original = UUID()
        let first = UUID()
        let second = UUID()
        goal.journalPageID = original
        goal.addSupportingJournalPage(first)
        goal.addSupportingJournalPage(original)
        goal.addSupportingJournalPage(first)
        goal.addSupportingJournalPage(second)
        try await journal.save(goal, in: .personal)

        let destination = PlayGoalJournal()
        let bytes = try await journal.exportPlan(in: .personal)
        let preview = try await destination.previewPlan(bytes, in: .personal)
        let restored = try await destination.restore(preview)
        var edited = try XCTUnwrap(restored.goals.first)
        XCTAssertEqual(edited.journalPageID, original)
        XCTAssertEqual(edited.supportingJournalPageIDs, [first, second])
        edited.removeSupportingJournalPage(first)
        let updated = try await destination.save(edited, in: .personal)
        XCTAssertEqual(updated.goals.first?.journalPageID, original)
        XCTAssertEqual(updated.goals.first?.supportingJournalPageIDs, [second])
    }

    func testEquallyImportantGoalsKeepTheOrderTheyWereAddedIn() async throws {
        let journal = PlayGoalJournal()
        let titles = ["Water", "Pick", "Brush", "Fish", "Bake", "Sweep"]
        for title in titles { _ = try await journal.change(.save, title: title, minutes: 5, in: .personal) }
        _ = try await journal.change(.save, title: "Paint", priority: 4, minutes: 5, in: .personal)
        let plan = try await journal.read(.personal)
        XCTAssertEqual(plan.agenda(availableMinutes: 60).selected.map(\.title), ["Paint"] + titles)
        XCTAssertEqual(plan.agenda().selected.map(\.title), ["Paint", "Water", "Pick"])
    }

    func testPutAwaySurvivesTransferWithoutFinishingOrPromotingTheIdea() async throws {
        let journal = PlayGoalJournal()
        let idea = try await journal.change(.save, title: "Pear tree", priority: 5, minutes: 8,
                                            note: "Reading corner", bookmark: "Look for a lamp", in: .personal)
        let other = try await journal.change(.save, title: "Fish", minutes: 2, in: .personal)
        let paused = try await journal.change(.pause, title: idea.title, in: .personal)
        XCTAssertTrue(paused.isPutAway)
        XCTAssertFalse(paused.completed)
        let bytes = try await journal.exportPlan(in: .personal)
        let destination = PlayGoalJournal()
        let preview = try await destination.previewPlan(bytes, in: .personal)
        _ = try await destination.restore(preview)
        let plan = try await destination.read(.personal)
        XCTAssertEqual(plan.findGoals("pear corner lamp"), [paused])
        XCTAssertNil(plan.latestOpenBookmark)
        let visit = plan.forVisit(estimates: [idea.id: 1])
        XCTAssertEqual(visit.goals, plan.goals)
        XCTAssertEqual(visit.agenda(firstGoalID: idea.id).selected, [other])
        XCTAssertTrue(visit.agenda(skipping: [idea.id]).skipped.isEmpty)
        XCTAssertNil(visit.bookmarkOffer(in: visit.agenda()))
        let restored = try await destination.change(.reopen, title: idea.title, in: .personal)
        XCTAssertEqual(restored, idea)
        let reopened = try await destination.read(.personal)
        XCTAssertEqual(reopened.agenda().selected, [idea, other])
        let conflict = String(decoding: bytes, as: UTF8.self)
            .replacingOccurrences(of: #""completed":false"#, with: #""completed":true"#)
        do {
            _ = try await destination.previewPlan(Data(conflict.utf8), in: .personal)
            XCTFail("A transfer cannot both complete and put away the same goal")
        } catch PlayPlanFileError.unreadable {}
    }

    func testSavedSightingSurvivesTransferAndChangingTheBookmark() async throws {
        let report = CreatureGuide.Sighting(habitat: "InlandRiver", shadow: .small,
            conditions: .init(season: .spring, weather: .rain, hour: 0, biome: .hexia))
        var goal = report.goal()
        goal.title = "Look near the bridge"
        let journal = PlayGoalJournal()
        try await journal.save(goal, in: .personal)
        _ = try await journal.change(.save, title: goal.title, bookmark: "Try the other bank", in: .personal)
        let bytes = try await journal.exportPlan(in: .personal)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let destination = PlayGoalJournal(file: file)
        let preview = try await destination.previewPlan(bytes, in: .personal)
        _ = try await destination.restore(preview)
        let reopened = try await PlayGoalJournal(file: file).read(.personal)
        let match = try XCTUnwrap(reopened.findGoals("bridge bank rain Hexia").first)
        XCTAssertEqual(match.sighting, report)
        XCTAssertEqual(match.bookmark?.text, "Try the other bank")
        XCTAssertTrue(reopened.collectionNotes.isEmpty)
        var detached = match
        detached.sighting = nil
        let edited = try await destination.save(detached, in: .personal)
        XCTAssertTrue(edited.findGoals("Hexia").isEmpty)
        XCTAssertEqual(edited.latestOpenBookmark?.bookmark, match.bookmark)
        let invalid = String(decoding: bytes, as: UTF8.self)
            .replacingOccurrences(of: #""hour":0"#, with: #""hour":24"#)
        do {
            _ = try await destination.previewPlan(Data(invalid.utf8), in: .personal)
            XCTFail("An invalid clock hour should not reach the clue picker")
        } catch PlayPlanFileError.unreadable {}
    }

    func testBookmarkRecencySurvivesEditsCompletionAndRelaunchWithoutChangingTheVisit() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let journal = PlayGoalJournal(file: file)
        let day = Date(timeIntervalSinceReferenceDate: 700_000_000)
        var corner = PlayGoal(title: "Reading corner", priority: 5)
        corner.setNote("Near the café")
        corner.setBookmark("Seat placed.\nChoose a lamp.", at: day)
        var pond = PlayGoal(title: "Pond", priority: 1)
        pond.setBookmark("Find a frog", at: day.addingTimeInterval(60))
        try await journal.save(corner, in: .personal)
        try await journal.save(pond, in: .personal)
        corner.setBookmark("  Seat placed.\nChoose a lamp.  ", at: day.addingTimeInterval(120))
        let plan = try await journal.save(corner, in: .personal)
        XCTAssertEqual(plan.latestOpenBookmark, pond)
        XCTAssertEqual(plan.agenda().selected.first?.id, corner.id)
        XCTAssertEqual(plan.findGoals("cafe lamp"), [corner])
        let finished = try await journal.setCompleted(true, id: pond.id, in: .personal)
        XCTAssertEqual(finished.latestOpenBookmark, corner)
        let loaded = try await PlayGoalJournal(file: file).read(.personal)
        XCTAssertEqual(loaded, finished)
        XCTAssertEqual(loaded.findGoals("frog").first?.completed, true)
        let reopened = try await journal.setCompleted(false, id: pond.id, in: .personal)
        XCTAssertEqual(reopened.latestOpenBookmark, pond)
    }

    func testResumeOffersAChoiceWithoutSpendingTimeOrOverridingASkip() async throws {
        let journal = PlayGoalJournal()
        let usual = try await journal.change(.save, title: "Pick fruit", priority: 5, minutes: 4, in: .personal)
        let idea = try await journal.change(.save, title: "Reading corner", minutes: 15,
                                            bookmark: "Look for a lamp", in: .personal)
        let plan = try await journal.read(.personal)
        let short = plan.agenda(availableMinutes: 12)
        let offer = try XCTUnwrap(plan.bookmarkOffer(in: short))
        XCTAssertEqual(offer.goal.id, idea.id)
        XCTAssertTrue(offer.needsTime)
        XCTAssertEqual(short.selected, [usual])
        XCTAssertNil(plan.bookmarkOffer(in: plan.agenda(skipping: [idea.id])))
        XCTAssertNil(plan.bookmarkOffer(in: short, preferring: usual.id))
        XCTAssertNil(plan.bookmarkOffer(in: plan.agenda(firstGoalID: idea.id)))

        let trial = plan.forVisit(estimates: [idea.id: 10])
        let preview = try XCTUnwrap(trial.bookmarkOffer(in: trial.agenda(availableMinutes: 12)))
        XCTAssertFalse(preview.needsTime)
        XCTAssertTrue(preview.preview.contains("would replace “Pick fruit”"), preview.preview)
        let resumed = trial.agenda(availableMinutes: 12, firstGoalID: idea.id)
        XCTAssertEqual(resumed.selected.map(\.id), [idea.id])
        XCTAssertEqual(resumed.remainingMinutes, 2)
        let unchanged = try await journal.read(.personal)
        XCTAssertEqual(unchanged, plan)
    }

    func testClearingOneReviewedPlanKeepsTheDeviceAndOtherJournalAfterRelaunch() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let journal = PlayGoalJournal(file: file)
        let role = PlanetReading.Role(uid: "1", server: "fixture")
        let card = PlayGoalScope(journalID: UUID(), role: role)
        let files = PlayGoalScope(journalID: UUID(), role: role)
        let empty = try await journal.read(card)
        let personal = try await journal.change(.save, title: "Device goal", in: .personal)
        let imported = try await journal.change(.save, title: "From Files", in: files)
        _ = try await journal.change(.save, title: "Visit Rue", in: card)
        let reviewed = try await journal.read(card)
        let edited = try await journal.setMinutes(15, in: card)
        do { try await journal.clear(card, matching: reviewed); XCTFail("Cleared an edited plan") }
        catch PlayGoalJournal.InputError.changedPlan {}
        try await journal.clear(card, matching: edited)
        let reopened = PlayGoalJournal(file: file)
        let removed = try await reopened.read(card)
        let kept = try await reopened.read(files)
        let device = try await reopened.read(.personal)
        XCTAssertEqual(removed, empty)
        XCTAssertEqual(kept.goals, [imported])
        XCTAssertEqual(device.goals, [personal])
    }

    func testPlanFileRestoresIntoTheSamePlanetOnAnotherInstallation() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = PlayGoalJournal()
        let role = PlanetReading.Role(uid: "7", server: "fixture")
        let first = PlayGoalScope(journalID: UUID(), role: role)
        let second = PlayGoalScope(journalID: UUID(), role: role)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sample-recipe", withExtension: "json", subdirectory: "Fixtures"))
        let recipe = try XCTUnwrap(decoder.decode([SavedRecipe].self, from: Data(contentsOf: url)).first)
        let goal = try await source.change(.save, title: "Bake for tomorrow", priority: 5, minutes: 10, recipe: recipe,
                                           bookmark: "Flour ready. Find fruit.", in: first)
        try await source.countIngredient(goalID: goal.id, itemID: "crop.1", quantity: 10, in: first)
        try await source.recordDough(23, replacing: nil, in: first)
        try await source.setMinutes(15, in: first)
        try await source.setCollectionFocus(.leastComplete, in: first)
        let expected = try await source.setVisited(true, name: "Orchard Friend", in: first)
        try await source.change(.save, title: "Personal reminder", in: .personal)
        let export = directory.appendingPathComponent("plan.json")
        let bytes = try await source.exportPlan(in: first)
        try bytes.write(to: export)
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("Personal reminder"))
        let journalFile = directory.appendingPathComponent("destination.json")
        let destination = PlayGoalJournal(file: journalFile)
        let unrelated = try await destination.change(.save, title: "Device reminder", in: .personal)
        let preview = try await destination.previewPlan(from: export, in: second)
        XCTAssertTrue(preview.current.goals.isEmpty)
        XCTAssertEqual(preview.incoming, expected)
        _ = try await destination.restore(preview)
        _ = try await destination.restore(preview)
        let reopened = PlayGoalJournal(file: journalFile)
        let restored = try await reopened.read(second)
        XCTAssertEqual(restored, expected)
        XCTAssertEqual(restored.latestOpenBookmark?.bookmark?.text, "Flour ready. Find fruit.")
        XCTAssertEqual(restored.dough?.quantity, 23)
        XCTAssertEqual(restored.agenda().remainingMinutes, 5)
        XCTAssertEqual(restored.goals.first?.recipe?.largestCountedBatch(in: restored), 2)
        let device = try await reopened.read(.personal)
        XCTAssertEqual(device.goals, [unrelated])
        for wrong in [PlayGoalScope.personal, .init(journalID: UUID(), role: .init(uid: "7", server: "another"))] {
            do { _ = try await destination.previewPlan(bytes, in: wrong); XCTFail("Accepted the wrong plan") }
            catch PlayPlanFileError.wrongPlan(let actual) { XCTAssertEqual(actual, role) }
        }
    }

    func testRestoringAPlanRefusesInterveningEditsAndInvalidInput() async throws {
        let source = PlayGoalJournal()
        let destination = PlayGoalJournal()
        _ = try await source.change(.save, title: "Plant the garden", in: .personal)
        let bytes = try await source.exportPlan(in: .personal)
        let preview = try await destination.previewPlan(bytes, in: .personal)
        let newer = try await destination.change(.save, title: "Water the seedlings", in: .personal)
        do { _ = try await destination.restore(preview); XCTFail("Replaced an intervening edit") }
        catch PlayPlanFileError.planChanged {}
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        var plan = try XCTUnwrap(object["plan"] as? [String: Any])
        plan["minutes"] = -1
        object["plan"] = plan
        let malformed = try JSONSerialization.data(withJSONObject: object)
        do { _ = try await destination.previewPlan(malformed, in: .personal); XCTFail("Accepted an invalid budget") }
        catch PlayPlanFileError.unreadable {}
        let kept = try await destination.read(.personal)
        XCTAssertEqual(kept.goals, [newer])
        let reviewed = try await destination.previewPlan(bytes, in: .personal)
        let restored = try await destination.restore(reviewed)
        XCTAssertEqual(restored.goals.map(\.title), ["Plant the garden"])
    }

    func testReopenedPlanKeepsOneSharedBudgetAndSeparatesUnestimatedAndFinishedGoals() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("goals.json")
        let store = PlayGoalJournal(file: file)
        let first = PlayGoal(title: "Harvest", priority: 5, minutes: 8)
        let long = PlayGoal(title: "Visit friends", priority: 5, minutes: 10)
        let short = PlayGoal(title: "Plant flowers", priority: 3, minutes: 5)
        let unknown = PlayGoal(title: "Finish recipe", priority: 5)
        for goal in [long, unknown, short, first] { try await store.save(goal, in: .personal) }
        try await store.setMinutes(15, in: .personal)
        let restored = PlayGoalJournal(file: file)
        let plan = try await restored.read(.personal)
        let agenda = plan.agenda()
        XCTAssertEqual(agenda.selected, [first, short])
        XCTAssertEqual(agenda.remainingMinutes, 2)
        XCTAssertEqual(agenda.outsideBudget, [long])
        XCTAssertEqual(agenda.needsEstimate, [unknown])
        XCTAssertNil(agenda.longerVisit)
        XCTAssertEqual(agenda.addingGoal?.goal, long)
        XCTAssertEqual(agenda.addingGoal?.minutes, 23)
        XCTAssertEqual(plan.agenda(availableMinutes: 22).selected, [first, long])
        XCTAssertEqual(plan.agenda(availableMinutes: 23).selected, [first, long, short])
        XCTAssertNil(plan.agenda(availableMinutes: 23).addingGoal)
        XCTAssertNil(plan.agenda(availableMinutes: 4).addingGoal)
        let shortVisit = plan.agenda(availableMinutes: 5)
        XCTAssertEqual(shortVisit.selected, [short])
        XCTAssertEqual(shortVisit.longerVisit?.goal, first)
        XCTAssertEqual(shortVisit.longerVisit?.extra, 3)
        XCTAssertEqual(shortVisit.addingGoal?.minutes, 13)
        XCTAssertEqual(shortVisit.otherVisits.count, 1)
        let friends = try XCTUnwrap(shortVisit.otherVisits.first)
        XCTAssertEqual(friends.goal, long)
        XCTAssertEqual(friends.minutes, 23)
        XCTAssertEqual(friends.extra, 18)
        XCTAssertTrue(plan.agenda(availableMinutes: 5, skipping: [long.id]).otherVisits.isEmpty)
        let day = plan.forVisit(estimates: [long.id: 1440]).agenda(availableMinutes: 5)
        XCTAssertTrue(day.otherVisits.isEmpty)
        XCTAssertEqual(plan.agenda(availableMinutes: shortVisit.longerVisit?.minutes).selected.first, first)
        let revised = plan.forVisit(estimates: [long.id: 6]).agenda(availableMinutes: 5, skipping: [first.id])
        XCTAssertEqual(revised.longerVisit?.goal.id, long.id)
        XCTAssertEqual(revised.longerVisit?.extra, 1)
        XCTAssertEqual(revised.addingGoal?.minutes, 11)
        XCTAssertEqual(plan.agenda(availableMinutes: 4).longerVisit?.goal, short)
        XCTAssertEqual(plan.agenda(availableMinutes: 5).longerVisit?.minutes, 8)
        let preferred = plan.agenda(availableMinutes: 8, firstGoalID: long.id)
        XCTAssertEqual(preferred.selected, [first])
        XCTAssertEqual(preferred.longerVisit?.minutes, 10)
        XCTAssertEqual(preferred.longerVisit?.goal, long)
        XCTAssertEqual(preferred.addingGoal?.minutes, 18)
        XCTAssertTrue(preferred.firstChoiceNotice(long.id)?.contains("needs more time") == true)
        let changed = plan.agenda(firstGoalID: long.id)
        XCTAssertEqual(changed.selected, [long, short])
        XCTAssertEqual(changed.firstChoiceNotice(long.id),
                       "For this visit, “Visit friends” takes the place of “Harvest”. That leaves 2 fewer minutes free.")
        XCTAssertEqual(plan.firstChoicePreview(long.id, in: agenda),
                       "For this visit, “Visit friends” would replace “Harvest”. You’d have 0 min free instead of 2.")
        XCTAssertEqual(plan.firstChoicePreview(first.id, in: changed),
                       "For this visit, “Harvest” would replace “Visit friends”. You’d have 2 min free instead of 0.")
        XCTAssertEqual(plan.firstChoicePreview(long.id, in: preferred), preferred.firstChoiceNotice(long.id))
        XCTAssertTrue(plan.firstChoicePreview(unknown.id, in: agenda)?.contains("needs a time estimate") == true)
        let temporary = plan.forVisit(estimates: [long.id: 6])
        let limited = temporary.agenda(availableMinutes: 9, skipping: [short.id])
        XCTAssertEqual(temporary.firstChoicePreview(first.id, in: limited),
                       "For this visit, “Harvest” would replace “Visit friends”. You’d have 1 min free instead of 3.")
        XCTAssertTrue(temporary.firstChoicePreview(short.id, in: limited)?.contains("is skipped") == true)
        let shorter = plan.forVisit(estimates: [long.id: 6]).agenda(skipping: [short.id], firstGoalID: long.id)
        XCTAssertEqual(shorter.firstChoiceNotice(long.id), "Already first in your usual order.")
        XCTAssertNil(agenda.firstChoiceNotice(nil))
        XCTAssertEqual(plan.agenda(availableMinutes: preferred.addingGoal?.minutes, firstGoalID: long.id).selected,
                       [long, first])
        let done = try await restored.setCompleted(true, id: first.id, in: .personal)
        XCTAssertEqual(done.agenda().selected, [long, short])
        XCTAssertTrue(done.goals.contains { $0.id == first.id && $0.completed })
        let reopened = try await restored.setCompleted(false, id: first.id, in: .personal)
        XCTAssertEqual(reopened.agenda().selected, [first, short])
        let removed = try await restored.delete(first.id, in: .personal)
        XCTAssertFalse(removed.goals.contains { $0.id == first.id })
        let other = try await restored.read(.init(journalID: UUID(), role: .init(uid: "1", server: "fixture")))
        XCTAssertTrue(other.goals.isEmpty)
    }
}
