import Foundation

/// One private play plan to carry between installations. Local journal UUIDs stay on the device.
struct PlayPlanFile: Codable {
    static let latestVersion = 12

    let format: String
    let exportedAt: Date
    let role: PlanetReading.Role?
    let plan: PlayGoals
}

public enum PlayPlanFileError: LocalizedError {
    case unreadable, wrongPlan(PlanetReading.Role?), planChanged
    case readingsOnly(String)

    public var errorDescription: String? {
        switch self {
        case .unreadable: "Choose a Dear Little Planet play-plan file with valid goals and counts."
        case .wrongPlan(let role):
            role.map { "Open the play plan for planet \($0.uid) on \($0.server) to import this file." }
                ?? "Open My play plan on the journal home screen to import this device plan."
        case .planChanged: "This plan changed while the file was open. Import the file again to review the current plan."
        case .readingsOnly(let filename):
            "Saved only \(filename) in this app’s Files folder. The plan could not be saved. Check free space and export the plan separately."
        }
    }
}

/// Both sides of the replacement, bound to the local journal the player selected.
public struct PlayPlanRestore: Sendable {
    let scope: PlayGoalScope
    public let current: PlayGoals
    public let incoming: PlayGoals
    public let exportedAt: Date
    let journalPages: MemoryBook.RestorePreview?
    let memories: MemoryBook
    let restoresQuickGiftNotes: Bool

    /// The note set explicitly supplied by a native backup. Older files leave this absent.
    public var quickGiftNotesInFile: [String: EasyGifts.Note]? {
        restoresQuickGiftNotes ? incoming.quickGiftNotes : nil
    }

    /// Notes whose saved text or dates will be removed or replaced by this restore.
    public var quickGiftNotesBeingReplaced: [String: EasyGifts.Note] {
        guard let notes = quickGiftNotesInFile else { return [:] }
        return (current.quickGiftNotes ?? [:]).filter { notes[$0.key] != $0.value }
    }

    public var keepsCurrentQuickGiftNotes: Bool {
        !restoresQuickGiftNotes && current.quickGiftNotes?.isEmpty == false
    }

    init(scope: PlayGoalScope, current: PlayGoals, incoming: PlayGoals, exportedAt: Date,
         journalPages: MemoryBook.RestorePreview? = nil, memories: MemoryBook = .device,
         restoresQuickGiftNotes: Bool = false) {
        self.scope = scope
        self.current = current
        self.incoming = incoming
        self.exportedAt = exportedAt
        self.journalPages = journalPages
        self.memories = memories
        self.restoresQuickGiftNotes = restoresQuickGiftNotes
    }
}

extension PlayGoalJournal {
    /// Save a matched pair using the two existing import formats. Never replace a previous export.
    public func saveTransfer(in scope: PlayGoalScope, readings: [PlanetReading], to directory: URL,
                             at date: Date = .now) throws -> (readings: URL, plan: URL) {
        guard let role = scope.role else { throw PlanetHistory.ImportError.noPlanetReadings }
        let progress = try PlanetReading.exportProgress(for: role, in: readings)
        let plan = try exportPlan(in: scope, at: date)
        let stamp = date.ISO8601Format().replacingOccurrences(of: ":", with: "-")
        let prefix = "Petit Planet " + stamp
        let readingsURL = directory.appendingPathComponent(prefix + " readings." + SharedFileFormat.readings.filenameExtension)
        let planURL = directory.appendingPathComponent(prefix + " play plan." + SharedFileFormat.plan.filenameExtension)
        try progress.write(to: readingsURL, options: .withoutOverwriting)
        do {
            try plan.write(to: planURL, options: .withoutOverwriting)
        } catch {
            throw PlayPlanFileError.readingsOnly(readingsURL.lastPathComponent)
        }
        return (readingsURL, planURL)
    }

    public func exportPlan(in scope: PlayGoalScope, at date: Date = .now) throws -> Data {
        var plan = try read(scope)
        plan.bagChanges = nil
        plan.notifyingGrades = nil
        plan.notifiedPeriods = nil
        // Older receivers must reject a backup containing reports they cannot restore.
        let format = if plan.quickGiftNotes != nil { "petit-play-plan-v12" }
            else if plan.earlierDough != nil { "petit-play-plan-v11" }
            else if !plan.bondReports.isEmpty { "petit-play-plan-v10" }
            else if plan.hasMoveInRecords || plan.usesDatedReports { "petit-play-plan-v9" }
            else if plan.usesEverydayAnswers { "petit-play-plan-v8" }
            else if !plan.cropFields.isEmpty { "petit-play-plan-v7" }
            else if plan.goals.contains(where: { $0.neighborRequest != nil }) { "petit-play-plan-v6" }
            else if !plan.neighborChats.isEmpty { "petit-play-plan-v5" }
            else if !plan.snowfallReports.isEmpty { "petit-play-plan-v4" }
            else if !plan.cookingReports.isEmpty { "petit-play-plan-v3" }
            else if !plan.giftReports.isEmpty { "petit-play-plan-v2" }
            else { "petit-play-plan-v1" }
        let file = PlayPlanFile(format: format, exportedAt: date, role: scope.role, plan: plan)
        return try JSONEncoder().encode(file)
    }

    public func previewPlan(from url: URL, in scope: PlayGoalScope) throws -> PlayPlanRestore {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try previewPlan(Data(contentsOf: url), in: scope)
    }

    public func previewPlan(_ data: Data, in scope: PlayGoalScope) throws -> PlayPlanRestore {
        guard let file = try? JSONDecoder().decode(PlayPlanFile.self, from: data),
              let version = (1...PlayPlanFile.latestVersion).first(where: { file.format == "petit-play-plan-v\($0)" }),
              file.plan.earlierDough == nil || version >= 11,
              file.plan.bondReports.isEmpty || version >= 10,
              !file.plan.hasMoveInRecords || version >= 9,
              file.plan.quickGiftNotes == nil || version >= 12,
              file.plan.bagChanges == nil,
              file.plan.notifyingGrades == nil, file.plan.notifiedPeriods == nil,
              !file.plan.usesDatedReports || version >= 9,
              !file.plan.usesEverydayAnswers || version >= 8,
              file.plan.cropFields.isEmpty || version >= 7,
              version >= 6 || !file.plan.goals.contains(where: { $0.neighborRequest != nil }),
              file.plan.neighborChats.isEmpty || version >= 5,
              file.plan.snowfallReports.isEmpty || version >= 4,
              file.plan.cookingReports.isEmpty || version >= 3,
              file.plan.hasValidRecords else { throw PlayPlanFileError.unreadable }
        guard file.role == scope.role else { throw PlayPlanFileError.wrongPlan(file.role) }
        if file.role == nil, file.plan.goals.contains(where: { $0.neighborRequest != nil }) { throw PlayPlanFileError.unreadable }
        guard Set(file.plan.recipeBookEntries.map(\.recipeID)).count == file.plan.recipeBookEntries.count,
              file.plan.recipeBookEntries.allSatisfy({ entry in file.role.map { entry.valid(for: $0) } ?? false }) else {
            throw PlayPlanFileError.unreadable
        }
        guard Set(file.plan.museumDonations.map(\.id)).count == file.plan.museumDonations.count,
              file.plan.museumDonations.allSatisfy({ entry in file.role.map { entry.valid(for: $0) } ?? false }) else {
            throw PlayPlanFileError.unreadable
        }
        if file.role != nil && !file.plan.watches.isEmpty { throw PlayPlanFileError.unreadable }
        if file.role == nil, !file.plan.cropBag.isEmpty || !file.plan.ingredientBag.isEmpty ||
            !file.plan.visits.isEmpty || !file.plan.collectionNotes.isEmpty || !file.plan.omnidexCounts.isEmpty || !file.plan.giftReports.isEmpty ||
            !file.plan.cookingReports.isEmpty || !file.plan.snowfallReports.isEmpty || !file.plan.bondReports.isEmpty ||
            !file.plan.neighborChats.isEmpty ||
            !file.plan.cropFields.isEmpty || file.plan.prioritizeReward != nil {
            throw PlayPlanFileError.unreadable
        }
        return try PlayPlanRestore(scope: scope, current: read(scope), incoming: file.plan, exportedAt: file.exportedAt,
                                   restoresQuickGiftNotes: file.plan.quickGiftNotes != nil)
    }
}

private extension PlayGoals {
    var usesDatedReports: Bool {
        !omnidexCounts.isEmpty || visits.contains { $0.day != nil } || collectionNotes.contains { $0.matchedID != nil }
    }

    /// Saved batch sizes, visit notes and the reward preference arrived together in format 8.
    var usesEverydayAnswers: Bool {
        prioritizeReward != nil || visits.contains { $0.note != nil } || goals.contains { $0.batchSize > 1 }
    }

    var hasMoveInRecords: Bool {
        moveInGalaxy != nil || moveInReports != nil || goals.contains { $0.moveIn != nil }
    }

    var hasValidRecords: Bool {
        guard quickGiftNotes?.allSatisfy({ !$0.key.isEmpty && $0.value.valid }) != false else { return false }
        if let older = earlierDough {
            guard let dough, !older.isEmpty, Set(older.map(\.observedAt)).count == older.count,
                  older.allSatisfy({ $0.itemID == Self.doughID && $0.quantity >= 0 &&
                      $0.observedAt < dough.observedAt && $0.origin != .thisCheck }) else { return false }
        }
        guard moveInGalaxy?.valid != false, moveInReports?.allSatisfy({ $0.valid(at: .now) }) != false,
              goals.allSatisfy({ $0.moveIn.map { !$0.id.isEmpty && !$0.name.isEmpty && $0.savedAt <= .now } != false })
        else { return false }
        guard checklist?.valid != false, minutes.map({ (1...1440).contains($0) }) != false,
              Set(goals.map(\.id)).count == goals.count,
              visits.allSatisfy(\.validNote) else { return false }
        guard Set(personalSteps.map(\.id)).count == personalSteps.count,
              personalSteps.allSatisfy(\.valid) else { return false }
        guard Set(giftReports.map(\.key)).count == giftReports.count,
              giftReports.allSatisfy(\.valid) else { return false }
        guard Set(cookingReports.map(\.reportID)).count == cookingReports.count,
              cookingReports.allSatisfy(\.valid) else { return false }
        guard Set(snowfallReports.map(\.id)).count == snowfallReports.count,
              snowfallReports.allSatisfy(\.valid) else { return false }
        guard Set(bondReports.map(\.id)).count == bondReports.count,
              bondReports.allSatisfy(\.valid) else { return false }
        guard Set(neighborChats.map(\.id)).count == neighborChats.count,
              neighborChats.allSatisfy(\.valid) else { return false }
        guard Set(cropFields.map(\.id)).count == cropFields.count,
              cropFields.allSatisfy({ (try? $0.validate(at: .now)) != nil }) else { return false }
        guard Set(omnidexCounts.map(\.track)).count == omnidexCounts.count, omnidexCounts.allSatisfy(\.valid),
              Set(collectionNotes.map(\.id)).count == collectionNotes.count,
              collectionNotes.allSatisfy({ !$0.name.isEmpty && $0.name == $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }) else {
            return false
        }
        guard Set(watches.map(\.itemID)).count == watches.count,
              watches.allSatisfy({ !$0.itemID.isEmpty && !$0.name.isEmpty && $0.minimum > 0 }) else { return false }
        for bag in [cropBag, ingredientBag] {
            guard Set(bag.map(\.itemID)).count == bag.count,
                  bag.allSatisfy({ !$0.itemID.isEmpty && $0.quantity >= 0 && $0.origin != .thisCheck &&
                      ($0.iconSample == nil || $0.iconSample?.count == 240) }) else { return false }
        }
        guard ingredientBag.allSatisfy({ $0.catalogueItemID == nil }), cropBag.allSatisfy({ stack in
            guard let id = stack.catalogueItemID else { return true }
            return (id.hasPrefix("crop.") || id.hasPrefix("forage.")) && RecipeGuide.isGatheringItemID(id)
        }) else { return false }
        return goals.allSatisfy { goal in
            guard !goal.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  goal.bookmark?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true,
                  goal.identifiedCreature.map({ !$0.isEmpty && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines) }) != false,
                  goal.validSightings, goal.validStoryEntries, goal.validJournalPageLinks,
                  goal.validPortableDetails,
                  goal.setup?.valid != false,
                  goal.neighborRequest?.valid != false, goal.validBatch,
                  !(goal.completed && goal.isPutAway),
                  (1...5).contains(goal.priority), goal.minutes.map({ (1...1440).contains($0) }) != false,
                  goal.recipe == nil || goal.giftVisit == nil else { return false }
            if let grades = goal.marketIDs, Set(grades.values).count != grades.count { return false }
            if let gift = goal.giftVisit {
                guard !gift.giftID.isEmpty, gift.marketIDs?.keys.allSatisfy({ $0 == gift.giftID }) != false else { return false }
            }
            return (goal.recipe?.requirements ?? []).allSatisfy { slot in
                Set(slot.choices.map(\.id)).count == slot.choices.count && slot.choices.allSatisfy { !$0.id.isEmpty }
            }
        }
    }
}
