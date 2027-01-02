import Foundation

/// A dated observation of one exact recipe, independent of collection intentions.
public struct RecipeBookEntry: Codable, Equatable, Sendable {
    public enum Mark: String, Codable, Sendable { case learned, locked }
    public let uid: String
    public let server: String
    public let recipeID: String
    public let name: String
    public let mark: Mark
    public let observedAt: String

    enum CodingKeys: String, CodingKey {
        case uid, server, name, mark
        case recipeID = "recipe_id", observedAt = "observed_at"
    }

    public init(uid: String, server: String, recipeID: String, name: String, mark: Mark, observedAt: String) {
        self.uid = uid
        self.server = server
        self.recipeID = recipeID
        self.name = name
        self.mark = mark
        self.observedAt = observedAt
    }

    public var instant: Date? { PlanetReading.instant(observedAt) }

    public func valid(for role: PlanetReading.Role) -> Bool {
        uid == role.uid && server == role.server &&
        recipeID.range(of: #"^recipe\.[0-9]+$"#, options: .regularExpression) != nil &&
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && instant != nil
    }

    /// The write-time allowance matches the portable journal's clock-skew policy.
    public var isFutureObservation: Bool {
        instant.map { $0 > Date.now.addingTimeInterval(120) } ?? false
    }
}

private extension RecipeIngredient {
    func matches(_ word: String) -> Bool { id == word || (name != id && name.localizedStandardContains(word)) }
}

/// A player's estimate and priority. Completing a goal keeps its history available to reopen.
public struct PlayGoal: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var title: String
    public private(set) var note: String?

    /// The player's own stopping point, independent of guide notes and schedule priority.
    public struct Bookmark: Codable, Equatable, Sendable {
        public let text: String
        public let savedAt: Date
    }
    public private(set) var bookmark: Bookmark?
    public var priority: Int
    public var minutes: Int?
    // Absent in older plans. A put-away goal stays searchable without using time or supplies.
    private var paused: Bool?
    public var isPutAway: Bool {
        get { paused == true }
        set { paused = newValue && !completed ? true : nil }
    }
    public var isOpen: Bool { !completed && !isPutAway }

    /// Accept the stored title or its displayed game-language form when addressing an exact saved goal.
    public func matchesTitle(_ title: String, names: GameNames) -> Bool {
        self.title.caseInsensitiveCompare(title) == .orderedSame || names.goal(self).caseInsensitiveCompare(title) == .orderedSame
    }

    public var completed: Bool {
        didSet {
            if oldValue != completed {
                paused = nil
                portableFinishedAt = nil
                finishedAt = completed ? .now : nil
                packingFinishedAt = recipe != nil || giftVisit != nil ? finishedAt : nil
            }
        }
    }
    /// Old plans have no completion time. Never date them from the moment they were opened.
    private(set) var packingFinishedAt: Date?
    private var finishedAt: Date?
    /// Earlier plans dated only packing goals. A finish without a date stays undated.
    public var finishDate: Date? { completed ? portableFinishedAt.flatMap(PlanetReading.instant) ?? finishedAt ?? packingFinishedAt : nil }
    // Desktop IDs are slugs. Keep their original spelling and timestamp precision across native saves.
    var portableID: String?
    var portableFinishedAt: String?
    var decoratingLook: PortableDecoratingLook?
    public var recipe: SavedRecipe?
    /// Crafts planned each time this recipe goal is packed. Absent in older plans, which plan one craft.
    private var crafts: Int?
    public static let batchLimit = 999
    public var batchSize: Int { recipe == nil ? 1 : crafts ?? 1 }
    var validBatch: Bool { crafts.map { (2...Self.batchLimit).contains($0) && recipe != nil } ?? true }
    /// A batch only belongs to a recipe. Removing the recipe also removes its batch.
    mutating func dropBatchWithoutRecipe() { if recipe == nil { crafts = nil } }

    /// One craft is the default and is stored as absent, so unchanged goals keep their older encoding.
    public mutating func setBatchSize(_ value: Int) {
        crafts = value > 1 ? min(value, Self.batchLimit) : nil
    }
    public var giftVisit: SavedGiftVisit?
    public internal(set) var moveIn: MoveInWish?
    /// What the player saw in game, independent of the local completion checkmark.
    public fileprivate(set) var neighborRequest: NeighborRequest?

    init(request: NeighborRequest, id: UUID) {
        self.init(id: id, title: request.goalTitle, completed: request.status == .completed)
        neighborRequest = request
    }
    /// Requirements copied deliberately from a journal screenshot, with optional player-confirmed identities.
    public var setup: SavedSetup?
    /// Keep the observation separate from the player's editable "where I left it" text.
    public var sighting: CreatureGuide.Sighting?
    /// The player's identification of this story, independent of any later edits to their collection.
    public private(set) var identifiedCreature: String?

    public mutating func linkDiscovery(_ entry: CollectionNote) {
        guard entry.category == .creatures, entry.state == .discovered else { return }
        identifiedCreature = entry.name
    }

    public mutating func clearIdentification() {
        identifiedCreature = nil
    }

    public struct SightingReport: Codable, Equatable, Identifiable, Sendable {
        public let id: UUID
        public let sighting: CreatureGuide.Sighting
        public let savedAt: Date
    }
    private var additionalSightings: [SightingReport]?
    public var sightingReports: [SightingReport] { additionalSightings ?? [] }

    /// Keep a distinct report without changing the original clue or its bookmark.
    public mutating func recordSighting(_ clues: CreatureGuide.Sighting, at date: Date = .now) {
        guard clues.valid else { return }
        additionalSightings = sightingReports + [SightingReport(id: UUID(), sighting: clues, savedAt: date)]
    }

    public mutating func removeSightingReport(_ id: UUID) {
        let remaining = sightingReports.filter { $0.id != id }
        additionalSightings = remaining.isEmpty ? nil : remaining
    }

    var validSightings: Bool {
        sighting?.valid != false && sightingReports.allSatisfy { $0.sighting.valid }
            && Set(sightingReports.map(\.id)).count == sightingReports.count
    }

    /// What the player tried or thought at the time, preserved independently of any identification.
    public struct StoryEntry: Codable, Equatable, Identifiable, Sendable {
        public enum Kind: String, Codable, CaseIterable, Identifiable, Sendable {
            case attempt, guess

            public var id: Self { self }
            public var title: String {
                switch self {
                case .attempt: "Attempt"
                case .guess: "Guess"
                }
            }

            public func title(copy: AdviceLanguage) -> String { copy.core(title) }
        }

        public let id: UUID
        public let kind: Kind
        public let text: String
        public let savedAt: Date
    }
    private var recordedStory: [StoryEntry]?
    public var storyEntries: [StoryEntry] { recordedStory ?? [] }

    /// Append the player's own words. Empty input leaves the story untouched.
    public mutating func recordStory(_ kind: StoryEntry.Kind, text: String, at date: Date = .now) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        recordedStory = storyEntries + [StoryEntry(id: UUID(), kind: kind, text: trimmed, savedAt: date)]
    }

    public mutating func removeStoryEntry(_ id: UUID) {
        let remaining = storyEntries.filter { $0.id != id }
        recordedStory = remaining.isEmpty ? nil : remaining
    }

    var validStoryEntries: Bool {
        storyEntries.allSatisfy { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            && Set(storyEntries.map(\.id)).count == storyEntries.count
    }
    /// The original page in the same journal, if it is still available.
    public var journalPageID: UUID?
    private var supportingJournalPages: [UUID]?
    public var supportingJournalPageIDs: [UUID] { supportingJournalPages ?? [] }

    /// Keep a later journal page with the story without copying its content.
    public mutating func addSupportingJournalPage(_ id: UUID) {
        guard id != journalPageID, !supportingJournalPageIDs.contains(id) else { return }
        supportingJournalPages = supportingJournalPageIDs + [id]
    }

    public mutating func removeSupportingJournalPage(_ id: UUID) {
        let remaining = supportingJournalPageIDs.filter { $0 != id }
        supportingJournalPages = remaining.isEmpty ? nil : remaining
    }

    var validJournalPageLinks: Bool {
        Set(supportingJournalPageIDs).count == supportingJournalPageIDs.count
            && !supportingJournalPageIDs.contains { $0 == journalPageID }
    }

    public var packingItems: [RecipeIngredient] {
        if let giftVisit { return [giftVisit.item] }
        return recipe?.ingredientChoices ?? []
    }

    /// What an open goal asked the player to pack. A rename is harmless, a new gift is a different choice.
    public enum PackingTarget: Hashable, Sendable {
        case recipe(slug: String)
        case gift(neighbor: String, item: String)
    }

    public var packingTarget: PackingTarget? {
        guard isOpen else { return nil }
        if let giftVisit { return .gift(neighbor: giftVisit.neighborSlug, item: giftVisit.giftID) }
        return recipe.map { .recipe(slug: $0.slug) }
    }

    public var marketIDs: [String: String]? { giftVisit?.marketIDs ?? recipe?.marketIDs }

    /// Keep a saved request, setup, recipe or gift recognizable after the player renames the goal.
    public var savedPlanDetail: String? { savedPlanDetail(names: .init()) }

    public func savedPlanDetail(names: GameNames, copy: AdviceLanguage = .tool) -> String? {
        if let moveIn {
            if copy == .player {
                return copy.core("Move-in wish · %@ · %@", names.playerName(moveIn.id, fallback: moveIn.name), copy.stamp(moveIn.savedAt))
            }
            return "Move-in wish · \(names.name(moveIn.id, fallback: moveIn.name)) · \(moveIn.savedAt.formatted(date: .abbreviated, time: .omitted))"
        }
        if let request = neighborRequest {
            return [request.kind.label(copy: copy), request.status.label(copy: copy), request.provenance(copy: copy)].joined(separator: " · ")
        }
        if let setup {
            return copy.coreCount("Setup · %1$lld requirements", setup.items.count)
        }
        if let gift = giftVisit {
            if copy == .player {
                return copy.core("Gift for %@ · %@", names.neighbor(gift),
                                 names.playerName(gift.giftID, fallback: gift.giftName))
            }
            let name = names.name(gift.giftID, fallback: gift.giftName)
            let item = name == gift.giftID ? gift.giftID : "\(name) [\(gift.giftID)]"
            return "Gift for \(names.neighbor(gift)) · " + item
        }
        guard let recipe, title != recipe.defaultGoalTitle, title != recipe.title else { return nil }
        return copy.core("Recipe · %@", copy == .player ? names.playerRecipe(recipe) : names.recipe(recipe))
    }

    /// Show why a recipe surfaced without claiming the player needs this particular substitute.
    public func ingredientMatch(_ query: String, names: GameNames = .init(), copy: AdviceLanguage = .tool) -> String? {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return nil }
        return ingredientMatch(names: names, copy: copy) { item in words.contains { item.matches($0) || names.matches(item.id, query: $0) } }
    }

    /// Only list alternatives that have a confirmed link to this market grade.
    public func ingredientMatch(marketID: String, names: GameNames = .init(), copy: AdviceLanguage = .tool) -> String? {
        ingredientMatch(names: names, copy: copy) { marketIDs?[$0.id] == marketID }
    }

    private func ingredientMatch(names: GameNames, copy: AdviceLanguage, _ matches: (RecipeIngredient) -> Bool) -> String? {
        guard let recipe else { return nil }
        let lines = (recipe.requirements ?? []).compactMap { slot -> String? in
            let items = slot.choices.filter(matches)
            guard let first = items.first else { return nil }
            let name = copy == .player ? names.playerName(first.id, fallback: first.name) : names.name(first.id, fallback: first.name)
            let label = copy == .player || name == first.id ? name : "\(name) [\(first.id)]"
            let quantity = slot.quantity.map { "\($0) × " } ?? copy.core("Check quantity · ")
            let requirement = quantity + names.requirement(slot)
            let check = slot.requiresGradeCheck == true ? copy.core(" · Check grade") : ""
            if items.count > 1 {
                return copy.coreCount("%2$@ · %1$lld matching options", items.count, requirement) + check
            }
            if slot.partial || slot.choices.count > 1 {
                return copy.core("%@ as an option for %@", label, requirement) + check
            }
            return label + " · " + requirement + check
        }
        return lines.isEmpty ? nil : copy.core("Recipe options · %@", lines.joined(separator: "\n"))
    }

    /// Only a published market link ties a counted grade to an ingredient or gift.
    public func canUseCrop(_ marketID: String) -> Bool {
        guard let marketIDs else { return false }
        return packingItems.contains { marketIDs[$0.id] == marketID }
    }

    public init(id: UUID = UUID(), title: String, priority: Int = 3, minutes: Int? = nil, completed: Bool = false) {
        self.id = id
        self.title = title
        self.priority = priority
        self.minutes = minutes
        self.completed = completed
    }

    /// Saving an unchanged editor must not move this goal ahead of a more recent bookmark.
    public mutating func setBookmark(_ text: String, at date: Date = .now) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard bookmark?.text != trimmed else { return }
        bookmark = trimmed.isEmpty ? nil : Bookmark(text: trimmed, savedAt: date)
    }

    /// An empty editor clears the note; keep the player's internal spacing and line breaks.
    public mutating func setNote(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        note = trimmed.isEmpty ? nil : trimmed
    }
}

public enum PlayGoalChange: String, Sendable {
    case save, pause, finish, reopen
    case recordSighting = "record_sighting"
    case recordStory = "record_story"
    case linkDiscovery = "link_discovery"
    case clearIdentification = "clear_identification"
}

/// A player's own recurring or one-day promise. Completion applies to one occurrence.
public struct PersonalVisitStep: Codable, Equatable, Identifiable, Sendable {
    public enum Repeat: String, Codable, CaseIterable, Identifiable, Sendable {
        case today, daily, weekly

        public var id: Self { self }
        public var label: String {
            switch self {
            case .today: "Just today"
            case .daily: "Every day"
            case .weekly: "Every week"
            }
        }
    }

    public let id: UUID
    public var title: String
    public var minutes: Int
    public var repeats: Repeat
    public let addedAt: Date
    public fileprivate(set) var completedAt: Date?

    public init(title: String = "", minutes: Int = 5, repeats: Repeat = .today, at date: Date = .now) {
        id = UUID()
        self.title = title
        self.minutes = minutes
        self.repeats = repeats
        addedAt = date
    }

    var valid: Bool {
        !title.isEmpty && title == title.trimmingCharacters(in: .whitespacesAndNewlines) &&
            (0...1440).contains(minutes) && completedAt.map { $0 >= addedAt } != false
    }

    public func occurs(on date: Date, calendar: Calendar = .current) -> Bool {
        let day = calendar.startOfDay(for: date)
        let added = calendar.startOfDay(for: addedAt)
        guard let days = calendar.dateComponents([.day], from: added, to: day).day, days >= 0 else { return false }
        switch repeats {
        case .today: return days == 0
        case .daily: return true
        case .weekly: return days.isMultiple(of: 7)
        }
    }

    public func isCompleted(on date: Date, calendar: Calendar = .current) -> Bool {
        completedAt.map { calendar.isDate($0, inSameDayAs: date) } ?? false
    }
}

public struct PlayAgenda: Sendable {
    public let selected: [PlayGoal]
    public let skipped: [PlayGoal]
    public let needsEstimate: [PlayGoal]
    public let outsideBudget: [PlayGoal]
    /// Also pack for these open goals without assigning them any of this visit's time.
    public fileprivate(set) var keptForLater: [PlayGoal] = []
    public let remainingMinutes: Int?
    public fileprivate(set) var personalMinutes = 0
    public fileprivate(set) var personalSteps: [PersonalVisitStep] = []
    public var personalOverage: Int {
        budget.map { max(0, personalMinutes - $0) } ?? 0
    }
    public typealias ExtensionOption = (goal: PlayGoal, minutes: Int, extra: Int)
    /// Shortest longer budget that changes the first scheduled goal, keeping this visit’s edits.
    public let longerVisit: ExtensionOption?
    /// Shortest visit that also keeps every goal already in the plan.
    public let addingGoal: ExtensionOption?
    /// Alternatives to the featured offer, each retaining the currently scheduled goals.
    public let otherVisits: [ExtensionOption]

    fileprivate var usualOrder: [PlayGoal]?
    fileprivate var usualRemaining: Int?

    /// The full visit time before subtracting scheduled goals. Nil means the player set no budget.
    fileprivate var budget: Int?

    /// Explain what the first choice changed or why it couldn't lead this visit.
    public func firstChoiceNotice(_ id: UUID?, names: GameNames = .init(), language: AdviceLanguage = .tool) -> String? {
        guard let id else { return nil }
        func title(_ goal: PlayGoal) -> String { language == .player ? names.playerGoal(goal) : names.goal(goal) }
        if let goal = skipped.first(where: { $0.id == id }) {
            return language.core("“%@” is skipped. Bring it back to try it first.", title(goal))
        }
        if let goal = needsEstimate.first(where: { $0.id == id }) {
            return language.core("“%@” needs a time estimate for this visit.", title(goal))
        }
        if let goal = outsideBudget.first(where: { $0.id == id }) {
            return language.core("“%@” needs more time than this visit allows.", title(goal))
        }
        guard selected.first?.id == id, let usualOrder else { return nil }
        return compared(with: usualOrder, remaining: usualRemaining, names: names, language: language)
    }

    fileprivate func compared(with previous: [PlayGoal], remaining: Int?, preview: Bool = false, names: GameNames,
                              language: AdviceLanguage) -> String {
        let currentIDs = Set(selected.map(\.id))
        let previousIDs = Set(previous.map(\.id))
        if currentIDs == previousIDs {
            if preview {
                return selected == previous ? language.core("Already first in this plan.") : language.core("Same goals, in a different order.")
            }
            return selected.first?.id == previous.first?.id
                ? language.core("Already first in your usual order.") : language.core("Same goals as usual, in a different order.")
        }
        func title(_ goal: PlayGoal) -> String {
            "“" + (language == .player ? names.playerGoal(goal) : names.goal(goal)) + "”"
        }
        let added = selected.filter { !previousIDs.contains($0.id) }.map(title)
        let displaced = previous.filter { !currentIDs.contains($0.id) }.map(title)
        let group = remainingMinutes == nil ? language.core("your first three goals") : language.core("this visit")
        let newTitles = language.names(added)
        let oldTitles = language.names(displaced)
        var summary: String
        if added.isEmpty {
            summary = preview ? language.core("This would leave %@ out of %@.", oldTitles, group)
                : language.core("This leaves %@ out of %@.", oldTitles, group)
        } else if displaced.isEmpty {
            summary = preview ? language.core("You could also fit %@ into %@.", newTitles, group)
                : language.core("You can also fit %@ into %@.", newTitles, group)
        } else if preview {
            summary = language.core("For %@, %@ would replace %@.", group, newTitles, oldTitles)
        } else {
            summary = added.count == 1 ? language.core("For %@, %@ takes the place of %@.", group, newTitles, oldTitles)
                : language.core("For %@, %@ take the place of %@.", group, newTitles, oldTitles)
        }
        if let remainingMinutes, let original = remaining, original != remainingMinutes {
            if preview { return summary + language.core(" You’d have %@ min free instead of %@.", remainingMinutes, original) }
            let difference = abs(remainingMinutes - original)
            summary += remainingMinutes > original
                ? language.coreCount(" That leaves %1$lld more minutes free.", difference, one: " That leaves %1$lld more minute free.")
                : language.coreCount(" That leaves %1$lld fewer minutes free.", difference, one: " That leaves %1$lld fewer minute free.")
        }
        return summary
    }
}

/// The defaults a visit uses unless the player overrides them for that visit.
public struct PlayPreferences: Equatable, Sendable {
    /// Usual visit length. Nil leaves the budget open.
    public var minutes: Int?
    /// Nil uses the closest-to-finishing default.
    public var collectionFocus: CollectionFocus?
    /// Put the closest known Omnidex reward first. Nil leaves it off.
    public var prioritizeReward: Bool?

    public init(minutes: Int? = nil, collectionFocus: CollectionFocus? = nil, prioritizeReward: Bool? = nil) {
        self.minutes = minutes
        self.collectionFocus = collectionFocus
        self.prioritizeReward = prioritizeReward
    }
}

/// The same priority and shared-minute rules used by the desktop play planner.
public struct PlayGoals: Codable, Equatable, Sendable {
    /// A plan with nothing saved in it.
    public init() {}

    public fileprivate(set) var goals: [PlayGoal] = []
    public internal(set) var moveInReports: [MoveInProgress]?
    public internal(set) var moveInGalaxy: MoveInGalaxy?
    fileprivate var savedPersonalSteps: [PersonalVisitStep]?
    public var personalSteps: [PersonalVisitStep] { savedPersonalSteps ?? [] }

    public func personalSteps(on date: Date, calendar: Calendar = .current) -> [PersonalVisitStep] {
        personalSteps.filter { $0.occurs(on: date, calendar: calendar) }
    }
    public fileprivate(set) var minutes: Int?
    public fileprivate(set) var collectionFocus: CollectionFocus?
    /// Absent in older plans. Only a planet plan has Omnidex rewards to put first.
    public fileprivate(set) var prioritizeReward: Bool?
    public var preferences: PlayPreferences {
        PlayPreferences(minutes: minutes, collectionFocus: collectionFocus, prioritizeReward: prioritizeReward)
    }
    var savedOmnidexCounts: [OmnidexCount]?
    public var omnidexCounts: [OmnidexCount] { savedOmnidexCounts ?? [] }
    fileprivate var namedEntries: [CollectionNote]?
    public var collectionNotes: [CollectionNote] { namedEntries ?? [] }
    fileprivate var recipe_book_entries: [RecipeBookEntry]?
    public var recipeBookEntries: [RecipeBookEntry] { recipe_book_entries ?? [] }
    fileprivate var museum_donations: [MuseumDonation]?
    public var museumDonations: [MuseumDonation] { museum_donations ?? [] }
    public fileprivate(set) var checklist: DailyGuide.Checklist?
    // These notes travel only with the matching private native backup, separately from visit reports.
    var quickGiftNotes: [String: EasyGifts.Note]?
    public func quickGiftNote(for slug: String) -> EasyGifts.Note? { quickGiftNotes?[slug] }

    fileprivate var reportedVisits: [ReportedVisit]?
    public var visits: [ReportedVisit] { reportedVisits ?? [] }
    fileprivate var reportedNeighborChats: [NeighborChatReport]?
    public var neighborChats: [NeighborChatReport] { reportedNeighborChats ?? [] }
    fileprivate var reportedGifts: [ReportedGift]?
    public var giftReports: [ReportedGift] { reportedGifts ?? [] }
    fileprivate var savedCookingReports: [CookingReport]?
    public var cookingReports: [CookingReport] { savedCookingReports ?? [] }
    fileprivate var savedSnowfallReports: [SnowfallReport]?
    public var snowfallReports: [SnowfallReport] { savedSnowfallReports ?? [] }
    var savedBondReports: [NeighborBondReport]?
    public var bondReports: [NeighborBondReport] { savedBondReports ?? [] }
    fileprivate var savedCropFields: [CropFieldReport.Saved]?
    public var cropFields: [CropFieldReport.Saved] { savedCropFields ?? [] }
    // Change receipts are local to this journal. They never travel with a backup.
    var bagChanges: [UUID: BagChangeReceipt]?
    var reportedCrops: [BagCrop]?
    public var cropBag: [BagCrop] { reportedCrops ?? [] }
    var reportedIngredients: [BagCrop]?
    var earlierDough: [BagCrop]?
    public var ingredientBag: [BagCrop] { reportedIngredients ?? [] }

    /// Keep a later import in the journal, but leave it out of this visit's allocations.
    /// An older count for the same linked crop cannot stand in for the newer observation.
    func planningBag(at date: Date, copy: AdviceLanguage = .tool) -> (plan: Self, warning: String?) {
        let later = (recordedIngredients + cropBag).filter { $0.observedAt > date }
        guard !later.isEmpty else { return (self, nil) }
        let ids = Set(later.map { $0.catalogueItemID ?? $0.itemID })
        var plan = self
        plan.reportedIngredients = ingredientBag.filter { !ids.contains($0.itemID) }
        plan.reportedCrops = cropBag.filter { !ids.contains($0.catalogueItemID ?? $0.itemID) }
        let warning = copy.core("Check counts dated after this plan: %@.", copy.names(ids.sorted().map(stackLabel)))
        return (plan, warning)
    }

    /// Dated catalogue counts that still need a market identity for a sale.
    public var harvestCountsWithoutMarketGrade: [BagCrop] {
        let linked = Set(cropBag.compactMap(\.catalogueItemID))
        return ingredientBag.filter { stack in
            (stack.itemID.hasPrefix("crop.") || stack.itemID.hasPrefix("forage.")) && !linked.contains(stack.itemID)
        }
    }

    /// Use the public harvest grades for this estimate while keeping the journal's observations intact.
    public func forSale(using grades: [CropGrade]) -> Self {
        let counts = Dictionary(uniqueKeysWithValues: harvestCountsWithoutMarketGrade.map { ($0.itemID, $0) })
        guard !counts.isEmpty, !grades.isEmpty else { return self }
        var sale = self
        var crops = cropBag
        for grade in grades {
            guard let count = counts[grade.id] else { continue }
            if let index = crops.firstIndex(where: { $0.itemID == grade.itemID }) {
                if crops[index].catalogueItemID == nil { crops[index].catalogueItemID = grade.id }
            } else {
                crops.append(BagCrop(itemID: grade.itemID, name: grade.name, quantity: count.quantity,
                                     observedAt: count.observedAt, origin: count.origin, catalogueItemID: grade.id))
            }
        }
        sale.reportedCrops = crops
        return sale
    }

    /// Recorded ingredient stacks that carry only a catalogue ID, such as counts brought in from a portable file.
    public var unnamedStackIDs: Set<String> {
        Set(ingredientBag.filter { $0.name == nil && !$0.isPersonalItem }.map(\.itemID))
    }

    /// A copy that shows each unnamed recorded ingredient by its public name. Answers read the copy.
    /// The journal never receives it, so the saved stacks keep exactly what the player recorded.
    public func naming(_ names: [String: String]) -> Self {
        guard !names.isEmpty else { return self }
        var named = self
        named.reportedIngredients = ingredientBag.map { stack in
            guard stack.name == nil, let name = names[stack.itemID] else { return stack }
            return BagCrop(itemID: stack.itemID, name: name, quantity: stack.quantity, observedAt: stack.observedAt,
                           origin: stack.origin, iconSample: stack.iconSample, catalogueItemID: stack.catalogueItemID)
        }
        return named
    }

    /// A stack shown by its name with its catalogue ID, or by the ID alone when nothing names it.
    public func stackLabel(_ id: String) -> String {
        guard let name = ingredientBag.first(where: { $0.itemID == id })?.name, !name.isEmpty, name != id else { return id }
        return "\(name) [\(id)]"
    }

    /// Use counts the player gave for one answer. Each replaces the saved count of the same catalogue item,
    /// including a reported zero, and the result is never written to the journal.
    public func forThisCheck(_ counts: [String: Int], at date: Date = .now) -> Self {
        guard !counts.isEmpty else { return self }
        var check = self
        var ingredients = ingredientBag.filter { counts[$0.itemID] == nil }
        for (id, quantity) in counts.sorted(by: { $0.key < $1.key }) {
            let prior = ingredientBag.first { $0.itemID == id }
            ingredients.append(BagCrop(itemID: id, name: prior?.name, quantity: quantity, observedAt: date, origin: .thisCheck))
        }
        check.reportedIngredients = ingredients
        return check
    }

    static let doughID = "currency.200002"
    /// The same dated count used for this currency in the player's bag. Missing means unknown.
    public var dough: BagCrop? { ingredientBag.first { $0.itemID == Self.doughID } }

    /// Requirements that can be counted directly by catalogue ID without choosing a market grade.
    public var screenshotIngredients: [RecipeIngredient] {
        openPackingGoals.flatMap { goal in
            goal.packingItems.filter { item in
                item.id != Self.doughID && !item.id.hasPrefix("crop.") && !item.id.hasPrefix("forage.") &&
                    goal.marketIDs?[item.id] == nil
            }
        }
    }
    fileprivate var savedWatches: [PriceWatch]?
    public var watches: [PriceWatch] { savedWatches ?? [] }

    // Permission and delivery history belong to this phone, even when a target travels in a backup.
    var notifyingGrades: Set<String>?
    var notifiedPeriods: [String: Date]?

    public func notifies(_ watch: PriceWatch) -> Bool {
        notifyingGrades?.contains(watch.itemID) == true
    }

    public func notifiedPeriod(for watch: PriceWatch) -> Date? {
        notifiedPeriods?[watch.itemID]
    }

    mutating func setPortableRecords(book: [RecipeBookEntry], collection: [CollectionNote],
                                     ingredients: [BagCrop], visits: [ReportedVisit], donations: [MuseumDonation],
                                     gifts: [ReportedGift], cooking: [CookingReport], chats: [NeighborChatReport],
                                     snowfall: [SnowfallReport], bonds: [NeighborBondReport],
                                     cropFields: [CropFieldReport.Saved], goals: [PlayGoal]) {
        recipe_book_entries = book
        namedEntries = collection
        reportedIngredients = ingredients
        reportedVisits = visits
        reportedGifts = gifts.isEmpty ? nil : gifts
        savedCookingReports = cooking.isEmpty ? nil : cooking
        reportedNeighborChats = chats.isEmpty ? nil : chats
        savedSnowfallReports = snowfall.isEmpty ? nil : snowfall
        savedBondReports = bonds.isEmpty ? nil : bonds
        savedCropFields = cropFields.isEmpty ? nil : cropFields
        self.goals = goals
        museum_donations = donations.isEmpty && museum_donations == nil ? nil : donations
    }

    /// Find a thought or a listed ingredient without reordering the visit.
    public func findGoals(_ query: String = "", includeMoveIn: Bool = true, names: GameNames = .init()) -> [PlayGoal] {
        matchingGoals(query.split(whereSeparator: \.isWhitespace).map(String.init), includeMoveIn: includeMoveIn, names: names).sorted { first, second in
            (first.bookmark?.savedAt ?? .distantPast) > (second.bookmark?.savedAt ?? .distantPast)
        }
    }

    fileprivate func matchingGoals(_ words: [String], includeMoveIn: Bool = true, names: GameNames) -> [PlayGoal] {
        return goals.filter { goal in
            guard !words.isEmpty else { return true }
            let fields: [String?] = [goal.title, goal.note, goal.bookmark?.text, goal.sighting?.clues, goal.recipe?.title,
                                     goal.giftVisit?.neighborName, goal.identifiedCreature, goal.neighborRequest?.neighbor,
                                     goal.neighborRequest?.title, goal.neighborRequest?.objective,
                                     includeMoveIn ? goal.moveIn?.name : nil]
            let items = goal.packingItems
            return words.allSatisfy { word in
                fields.contains { $0?.localizedStandardContains(word) == true }
                    || names.matches(goal, query: word)
                    || goal.sightingReports.contains { $0.sighting.clues.localizedStandardContains(word) }
                    || goal.storyEntries.contains { $0.text.localizedStandardContains(word) }
                    || items.contains { $0.matches(word) }
                    || goal.setup?.items.contains { item in
                        item.name.localizedStandardContains(word) || item.selectedID == word ||
                            item.selectedName?.localizedStandardContains(word) == true
                    } == true
            }
        }
    }

    public var latestOpenBookmark: PlayGoal? {
        var newest: PlayGoal?
        for goal in goals where goal.isOpen {
            guard let savedAt = goal.bookmark?.savedAt else { continue }
            if let current = newest?.bookmark?.savedAt, current >= savedAt { continue }
            newest = goal
        }
        return newest
    }

    /// Offer a return to the newest open bookmark without overriding the player's visit choices.
    public func bookmarkOffer(in agenda: PlayAgenda, preferring first: UUID? = nil, names: GameNames = .init(),
                              language: AdviceLanguage = .tool)
        -> (goal: PlayGoal, bookmark: PlayGoal.Bookmark, preview: String, needsTime: Bool)? {
        guard !goals.contains(where: { $0.id == first && $0.isOpen }),
              let goal = latestOpenBookmark, let bookmark = goal.bookmark,
              agenda.selected.first?.id != goal.id,
              !agenda.skipped.contains(where: { $0.id == goal.id }),
              let preview = firstChoicePreview(goal.id, in: agenda, names: names, language: language) else { return nil }
        let needsTime = agenda.budget.map { (goal.minutes ?? .max) > $0 } ?? false
        return (goal, bookmark, preview, needsTime)
    }

    /// Project temporary durations into the planner and bag comparison without changing the journal.
    public func forVisit(estimates: [UUID: Int]) -> Self {
        guard !estimates.isEmpty else { return self }
        var visit = self
        for index in goals.indices where goals[index].isOpen {
            if let value = estimates[goals[index].id], (1...1440).contains(value) {
                visit.goals[index].minutes = value
            }
        }
        return visit
    }

    /// Skip open goals for this calculation only. The saved plan still owns their time and packing details.
    public func agenda(availableMinutes: Int? = nil, skipping ids: Set<UUID> = [], firstGoalID: UUID? = nil,
                       reserveGoalIDs: Set<UUID> = [], on date: Date = .now, calendar: Calendar = .current) -> PlayAgenda {
        let budget = availableMinutes ?? minutes
        let steps = personalSteps(on: date, calendar: calendar).filter { !$0.isCompleted(on: date, calendar: calendar) }
        let personalMinutes = steps.map(\.minutes).reduce(0, +)
        var visit = schedule(budget: budget, personalMinutes: personalMinutes, skipping: ids, firstGoalID: firstGoalID)
        visit.personalSteps = steps
        if !reserveGoalIDs.isEmpty {
            let scheduled = Set(visit.selected.map(\.id))
            visit.keptForLater = openPackingGoals.filter { reserveGoalIDs.contains($0.id) && !scheduled.contains($0.id) }
        }
        if let firstGoalID, visit.selected.first?.id == firstGoalID {
            let usual = schedule(budget: budget, personalMinutes: personalMinutes, skipping: ids, firstGoalID: nil,
                                 includeExtensions: false)
            visit.usualOrder = usual.selected
            visit.usualRemaining = usual.remainingMinutes
        }
        return visit
    }

    /// Compare a new first choice with the visit on screen, including its temporary estimates and skips.
    public func firstChoicePreview(_ id: UUID, in current: PlayAgenda, names: GameNames = .init(),
                                   language: AdviceLanguage = .tool) -> String? {
        let trial = schedule(budget: current.budget, personalMinutes: current.personalMinutes,
                             skipping: Set(current.skipped.map(\.id)), firstGoalID: id,
                             includeExtensions: false)
        guard trial.selected.first?.id == id else { return trial.firstChoiceNotice(id, names: names, language: language) }
        return trial.compared(with: current.selected, remaining: current.remainingMinutes, preview: true, names: names, language: language)
    }

    private func schedule(budget: Int?, personalMinutes: Int, skipping ids: Set<UUID>, firstGoalID: UUID?,
                          includeExtensions: Bool = true) -> PlayAgenda {
        let open = goals.filter { $0.isOpen }
        let skipped = open.filter { ids.contains($0.id) }
        // Equally important goals keep the order the player added them in.
        let added = Dictionary(open.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ranked = open.filter { !ids.contains($0.id) }.sorted {
            if $0.id != $1.id && ($0.id == firstGoalID || $1.id == firstGoalID) { return $0.id == firstGoalID }
            if $0.priority != $1.priority { return $0.priority > $1.priority }
            if budget != nil && $0.minutes != $1.minutes { return ($0.minutes ?? .max) < ($1.minutes ?? .max) }
            return added[$0.id, default: 0] < added[$1.id, default: 0]
        }
        guard let budget else {
            return PlayAgenda(selected: Array(ranked.prefix(3)), skipped: skipped, needsEstimate: [],
                                outsideBudget: [], remainingMinutes: nil, personalMinutes: personalMinutes,
                                longerVisit: nil, addingGoal: nil, otherVisits: [])
        }
        var remaining = max(0, budget - personalMinutes)
        var longer: PlayAgenda.ExtensionOption?
        var selected: [PlayGoal] = [], unknown: [PlayGoal] = [], outside: [PlayGoal] = []
        for goal in ranked {
            guard let duration = goal.minutes else { unknown.append(goal); continue }
            if duration > remaining {
                outside.append(goal)
                // Later picks cannot displace the first one. Keep rank order for equal durations.
                let needed = duration + personalMinutes
                if selected.isEmpty && needed <= 1440 && needed < (longer?.minutes ?? .max) {
                    longer = (goal, needed, needed - budget)
                }
                continue
            }
            selected.append(goal)
            remaining -= duration
        }
        let scheduled = Set(selected.map(\.id))
        // Comparing orders at a fixed budget never needs a longer visit for each deferred goal.
        let choices = (includeExtensions ? outside : []).compactMap { goal -> PlayAgenda.ExtensionOption? in
            guard let total = minutesToInclude(goal.id, keeping: scheduled, ranked: ranked) else { return nil }
            let needed = total + personalMinutes
            return needed <= 1440 ? (goal, needed, needed - budget) : nil
        }
        let addition = selected.isEmpty ? nil : choices.min { $0.minutes < $1.minutes }
        let featured = (addition ?? longer)?.goal.id
        return PlayAgenda(selected: selected, skipped: skipped, needsEstimate: unknown, outsideBudget: outside,
                            remainingMinutes: remaining, personalMinutes: personalMinutes, longerVisit: longer, addingGoal: addition,
                            otherVisits: choices.filter { $0.goal.id != featured }, budget: budget)
    }

    private func minutesToInclude(_ target: UUID, keeping scheduled: Set<UUID>, ranked: [PlayGoal]) -> Int? {
        var required = 0
        for goal in ranked.reversed() {
            guard let duration = goal.minutes else { continue }
            // An earlier goal that fits the time needed by later goals will always be taken.
            if goal.id == target || scheduled.contains(goal.id) || duration <= required {
                required += duration
                if required > 1440 { return nil }
            }
        }
        return required
    }
}

/// The personal device plan and each journal/planet plan own separate player records.
public struct PlayGoalScope: Codable, Hashable, Sendable {
    public static let personal = PlayGoalScope()
    public let journalID: UUID?
    public let role: PlanetReading.Role?

    private init() { journalID = nil; role = nil }
    public init(journalID: UUID, role: PlanetReading.Role) { self.journalID = journalID; self.role = role }
}

/// A restored copy can have the same goal ID as a goal in another journal.
public struct SavedGoalMatch: Identifiable, Sendable {
    public struct ID: Hashable, Sendable {
        let scope: PlayGoalScope
        let goalID: UUID
    }

    public let scope: PlayGoalScope
    public let goal: PlayGoal
    public var id: ID { ID(scope: scope, goalID: goal.id) }
}

/// A preview of one planet's matching collection notes, with the original filter for opening the list.
public struct SavedClueMatch: Identifiable, Sendable {
    public let scope: PlayGoalScope
    public let search: CollectionSearch
    public let latest: CollectionNote
    public let count: Int
    public var id: PlayGoalScope { scope }
}

/// All windows in the app use one writer. A sample or test can supply an in-memory journal.
public actor PlayGoalJournal {
    public static let device: PlayGoalJournal = {
        #if targetEnvironment(simulator)
        // A simulator journey needs a real file that survives relaunch without sharing other tests' goals.
        if let value = ProcessInfo.processInfo.environment["JOURNAL_TEST_PLAY_PLAN"],
           let journey = UUID(uuidString: value) {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("PlanetJournalUITests", isDirectory: true)
                .appendingPathComponent(journey.uuidString, isDirectory: true)
            return PlayGoalJournal(file: directory.appendingPathComponent("play-goals.json"))
        }
        #endif
        let directory = URL.applicationSupportDirectory.appendingPathComponent("PlanetJournal", isDirectory: true)
        return PlayGoalJournal(file: directory.appendingPathComponent("play-goals.json"))
    }()
    public enum InputError: Error { case changedPlan, invalidGoal, invalidMinutes, missingGoal, ambiguousGoal, invalidVisit, invalidBagCount, missingGradeTable, supersededCount, invalidWatch, changedChecklist, invalidChecklist, invalidCollectionNote, invalidPersonalStep, invalidRecipeBook, conflictingRecipeBook, futureRecipeBook }
    private struct Entry: Codable { let scope: PlayGoalScope; var plan: PlayGoals }
    private let file: URL?
    private var entries: [Entry]?
    // Keep chat undo in the shared writer, outside the Codable plan and device backups.
    private var deletedGoals: [UUID: (scope: PlayGoalScope, goal: PlayGoal, index: Int, pages: [UUID: Date])] = [:]
    private var caught: [UUID: (scope: PlayGoalScope, changes: [(before: CollectionNote?, after: CollectionNote)])] = [:]
    private var forgottenNotes: [UUID: (scope: PlayGoalScope, note: CollectionNote, index: Int)] = [:]

    public init(file: URL? = nil) { self.file = file }

    private func load() throws -> [Entry] {
        if let entries { return entries }
        guard let file else { return [] }
        do {
            let loaded = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: file))
            entries = loaded
            return loaded
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
    }

    public func read(_ scope: PlayGoalScope) throws -> PlayGoals {
        try load().first { $0.scope == scope }?.plan ?? PlayGoals()
    }

    /// Save a confirmed batch atomically, retaining observations newer than the incoming cards.
    @discardableResult
    public func recordRecipeBook(_ entries: [RecipeBookEntry], in scope: PlayGoalScope,
                                 confirmConflict: Bool = false) throws -> Int {
        try recordRecipeBookMarks(entries, in: scope, confirmConflict: confirmConflict).count
    }

    /// Return the exact marks written, excluding stale or repeated observations.
    public func recordRecipeBookMarks(_ entries: [RecipeBookEntry], in scope: PlayGoalScope,
                                      confirmConflict: Bool = false) throws -> [RecipeBookEntry] {
        guard let role = scope.role, !entries.isEmpty,
              Set(entries.map(\.recipeID)).count == entries.count,
              entries.allSatisfy({ $0.valid(for: role) }) else { throw InputError.invalidRecipeBook }
        guard !entries.contains(where: \.isFutureObservation) else { throw InputError.futureRecipeBook }
        var saved: [RecipeBookEntry] = []
        _ = try update(scope) { plan in
            var rows = plan.recipeBookEntries
            for entry in entries {
                if let index = rows.firstIndex(where: { $0.recipeID == entry.recipeID }) {
                    let old = rows[index]
                    guard let observed = entry.instant, let previous = old.instant else { throw InputError.invalidRecipeBook }
                    if observed < previous || (observed == previous && entry.mark == old.mark) { continue }
                    if observed == previous && !confirmConflict { throw InputError.conflictingRecipeBook }
                    rows[index] = entry
                } else { rows.append(entry) }
                saved.append(entry)
            }
            plan.recipe_book_entries = rows.sorted { $0.recipeID < $1.recipeID }
        }
        return saved
    }

    /// Forget the exact observation the player reviewed, leaving unrelated collection notes intact.
    public func removeRecipeBook(_ entry: RecipeBookEntry, in scope: PlayGoalScope) throws {
        _ = try update(scope) { plan in
            guard plan.recipeBookEntries.contains(entry) else { throw InputError.changedPlan }
            plan.recipe_book_entries = plan.recipeBookEntries.filter { $0 != entry }
        }
    }

    /// Keep a newer mark and refuse simultaneous contradictory evidence until explicitly resolved.
    @discardableResult
    public func recordMuseumDonations(_ entries: [MuseumDonation], in scope: PlayGoalScope,
                                      confirmConflict: Bool = false) throws -> Int {
        try recordMuseumDonationMarks(entries, in: scope, confirmConflict: confirmConflict).count
    }

    /// Return the exact marks written, excluding stale or repeated observations.
    public func recordMuseumDonationMarks(_ entries: [MuseumDonation], in scope: PlayGoalScope,
                                          confirmConflict: Bool = false) throws -> [MuseumDonation] {
        guard let role = scope.role, !entries.isEmpty,
              Set(entries.map(\.id)).count == entries.count,
              entries.allSatisfy({ $0.valid(for: role) && ($0.instant ?? .distantFuture) <= Date.now.addingTimeInterval(120) }) else {
            throw InputError.invalidCollectionNote
        }
        var saved: [MuseumDonation] = []
        _ = try update(scope) { plan in
            var marks = plan.museumDonations
            for entry in entries {
                if let index = marks.firstIndex(where: { $0.id == entry.id }) {
                    let old = marks[index]
                    guard let observed = entry.instant, let previous = old.instant else { throw InputError.invalidCollectionNote }
                    if observed < previous || (observed == previous && entry.mark == old.mark) { continue }
                    if observed == previous && !confirmConflict { throw InputError.changedPlan }
                    marks[index] = entry
                } else { marks.append(entry) }
                saved.append(entry)
            }
            plan.museum_donations = marks.sorted { $0.id < $1.id }
        }
        return saved
    }

    public func forgetMuseumDonation(_ entry: MuseumDonation, in scope: PlayGoalScope) throws {
        _ = try update(scope) { plan in
            guard plan.museumDonations.contains(entry) else { throw InputError.changedPlan }
            plan.museum_donations = plan.museumDonations.filter { $0 != entry }
        }
    }

    /// Only search plans still reachable from the device's journal home.
    public func findGoals(_ query: String, in scopes: Set<PlayGoalScope>, names: GameNames = .init()) throws -> [SavedGoalMatch] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        var matches: [SavedGoalMatch] = []
        for entry in try load() where scopes.contains(entry.scope) {
            for goal in entry.plan.matchingGoals(words, names: names) {
                matches.append(SavedGoalMatch(scope: entry.scope, goal: goal))
            }
        }
        return matches.sorted {
            ($0.goal.bookmark?.savedAt ?? .distantPast) > ($1.goal.bookmark?.savedAt ?? .distantPast)
        }
    }

    /// Find the plans that reference a page ID. The caller follows any recorded page move from each scope.
    public func goalsReferencingJournalPage(_ id: UUID) throws -> [SavedGoalMatch] {
        try load().flatMap { entry in
            entry.plan.goals.filter { $0.journalPageID == id || $0.supportingJournalPageIDs.contains(id) }
                .map { SavedGoalMatch(scope: entry.scope, goal: $0) }
        }
    }

    /// Keep a blank home search focused on goals. A phrase opens the same matches as My collection notes.
    public func findClues(_ query: String, in scopes: Set<PlayGoalScope>) throws -> [SavedClueMatch] {
        let phrase = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phrase.isEmpty else { return [] }
        let search = CollectionSearch(query: phrase)
        var matches: [SavedClueMatch] = []
        for entry in try load() where entry.scope.role != nil && scopes.contains(entry.scope) {
            let notes = search.matches(in: entry.plan.collectionNotes)
            if let latest = notes.max(by: { $0.reportedAt < $1.reportedAt }) {
                matches.append(SavedClueMatch(scope: entry.scope, search: search, latest: latest, count: notes.count))
            }
        }
        return matches.sorted { $0.latest.reportedAt > $1.latest.reportedAt }
    }

    /// A checkmark must still refer to the same selection if another window replaced the board.
    @discardableResult
    public func saveChecklist(_ next: DailyGuide.Checklist?, replacing previous: DailyGuide.Checklist?,
                              in scope: PlayGoalScope) throws -> PlayGoals {
        let saved = try update(scope) { plan in
            guard plan.checklist == previous else { throw InputError.changedChecklist }
            guard next?.valid != false else { throw InputError.invalidChecklist }
            plan.checklist = next
        }
        NotificationCenter.default.post(name: Self.checklistSaved, object: scope)
        return saved
    }

    /// The object is the scope of the plan whose checklist changed. A page may still hold the previous list.
    public static let checklistSaved = Notification.Name("petit.checklist-saved")

    /// Starmigo supplies no planet ID. Keep targets on the device plan and key by exact market grade.
    @discardableResult
    public func setWatch(itemID: String, minimum: Int?, display: HomeShopReading?) throws -> PlayGoals {
        try update(.personal) { plan in
            var targets = plan.watches.filter { $0.itemID != itemID }
            if let minimum {
                guard let watch = display?.priceWatch(itemID: itemID, minimum: minimum) else {
                    throw InputError.invalidWatch
                }
                targets.append(watch)
            } else {
                plan.notifyingGrades?.remove(itemID)
                // Removing and re-adding the same grade must not repeat a still-current alert.
                if (plan.notifiedPeriods?[itemID] ?? .distantPast) <= Date.now {
                    plan.notifiedPeriods?.removeValue(forKey: itemID)
                }
            }
            plan.savedWatches = targets.isEmpty ? nil : targets.sorted { ($0.name, $0.itemID) < ($1.name, $1.itemID) }
        }
    }

    /// A permission prompt can outlast the watch the player chose.
    public func setWatchNotifications(_ enabled: Bool, for watch: PriceWatch) throws -> PlayGoals {
        try update(.personal) { plan in
            guard plan.watches.contains(watch) else { throw InputError.invalidWatch }
            if enabled {
                var grades = plan.notifyingGrades ?? []
                grades.insert(watch.itemID)
                plan.notifyingGrades = grades
            } else {
                plan.notifyingGrades?.remove(watch.itemID)
            }
        }
    }

    /// Check the current target and reserve its home price period in one journal write.
    /// A refreshed board may expire earlier, but cannot create a second alert for the same period.
    public func claimPriceNotice(itemID: String, reading: HomeShopReading, at now: Date,
                                 settings: PriceNoticeSettings) throws -> PriceNotice? {
        guard settings.allowed else { return nil }
        let plan = try read(.personal)
        guard let watch = plan.watches.first(where: { $0.itemID == itemID }), plan.notifies(watch),
              let notice = PriceNotice(watch: watch, reading: reading, at: now),
              plan.notifiedPeriods?[itemID] != notice.periodEnd else { return nil }
        _ = try update(.personal) { plan in
            var periods = (plan.notifiedPeriods ?? [:]).filter { $0.value > now }
            periods[itemID] = notice.periodEnd
            plan.notifiedPeriods = periods
        }
        return notice
    }

    /// A failed submission may be retried on the next check, unless another period has since won.
    public func releasePriceNotice(_ notice: PriceNotice) throws {
        guard try read(.personal).notifiedPeriods?[notice.itemID] == notice.periodEnd else { return }
        _ = try update(.personal) { $0.notifiedPeriods?.removeValue(forKey: notice.itemID) }
    }

    /// The object is the restored plan's scope. A tapped file can replace a plan that another screen still shows.
    public static let planRestored = Notification.Name("petit.play-plan-restored")

    /// Apply only the replacement the player previewed. Other journals can change independently.
    public func restore(_ preview: PlayPlanRestore) async throws -> PlayGoals {
        if let pages = preview.journalPages {
            guard try read(preview.scope) == preview.current else { throw PlayPlanFileError.planChanged }
            // Write the reviewed pages first. If the plan changes during that write, a fresh
            // preview can reuse the saved pages without replacing the intervening edit.
            try await preview.memories.restore(pages, in: preview.scope)
        }
        let current = try read(preview.scope)
        if current == preview.incoming { return current }
        guard current == preview.current else { throw PlayPlanFileError.planChanged }
        defer { NotificationCenter.default.post(name: Self.planRestored, object: preview.scope) }
        return try update(preview.scope) { plan in
            var restored = preview.incoming
            if !preview.restoresQuickGiftNotes { restored.quickGiftNotes = current.quickGiftNotes }
            // A portable merge starts from this plan. A replacement has no local receipts.
            if restored.bagChanges == nil {
                restored.bagChanges = plan.bagChanges?.mapValues { $0.afterRestore() }
            }
            plan = restored
        }
    }

    /// Replace the count the player saw, without overwriting a newer edit in another window.
    @discardableResult
    public func recordDough(_ amount: Int?, replacing previous: BagCrop?, in scope: PlayGoalScope,
                            now: Date = .now, screenshotTakenAt: Date? = nil) throws -> PlayGoals {
        guard scope.role != nil, amount.map({ $0 >= 0 }) != false else { throw InputError.invalidBagCount }
        return try update(scope) { plan in
            guard plan.dough == previous else { throw InputError.supersededCount }
            if let amount {
                let count = try Self.stack(itemID: PlayGoals.doughID, name: "Dough", quantity: amount,
                                           previous: previous, now: now, screenshotTakenAt: screenshotTakenAt)
                plan.replaceDoughCounts(plan.doughCounts.filter { $0.observedAt != count.observedAt } + [count])
            } else {
                plan.replaceDoughCounts([])
            }
        }
    }

    /// Correct the amount at one observed time, or remove that observation.
    @discardableResult
    public func editDough(_ count: BagCrop, amount: Int?, in scope: PlayGoalScope) throws -> PlayGoals {
        guard scope.role != nil, amount.map({ $0 >= 0 }) != false else { throw InputError.invalidBagCount }
        return try update(scope) { plan in
            guard plan.doughCounts.contains(count) else { throw InputError.supersededCount }
            var counts = plan.doughCounts.filter { $0.observedAt != count.observedAt }
            if let amount {
                counts.append(BagCrop(itemID: PlayGoals.doughID, name: "Dough", quantity: amount,
                                      observedAt: count.observedAt))
            }
            plan.replaceDoughCounts(counts)
        }
    }

    /// Store an absolute count for a saved gift or recipe option. Nil returns it to unknown.
    @discardableResult
    public func countIngredient(goalID: UUID, itemID: String, quantity: Int?, in scope: PlayGoalScope,
                                now: Date = .now, screenshotTakenAt: Date? = nil) throws -> PlayGoals {
        try countIngredients([(goalID, itemID, quantity)], in: scope, now: now, screenshotTakenAt: screenshotTakenAt)
    }

    /// Apply all reviewed ingredient counts together. A stale or invalid row leaves the entire bag unchanged.
    @discardableResult
    public func countIngredients(_ counts: [(goalID: UUID, itemID: String, quantity: Int?)], in scope: PlayGoalScope,
                                 now: Date = .now, screenshotTakenAt: Date? = nil) throws -> PlayGoals {
        guard scope.role != nil, !counts.isEmpty else { throw InputError.invalidBagCount }
        return try update(scope) { plan in
            var seen = Set<String>()
            for (goalID, itemID, quantity) in counts {
                guard seen.insert(itemID).inserted, quantity.map({ $0 >= 0 }) != false,
                      let goal = plan.goals.first(where: { $0.id == goalID }),
                      let item = goal.packingItems.first(where: { $0.id == itemID }) else { throw InputError.invalidBagCount }
                let market = goal.marketIDs?[itemID]
                // A missing public grade table cannot tell whether this stack already has a shop count.
                if goal.marketIDs == nil && (itemID.hasPrefix("forage.") || itemID.hasPrefix("crop.")) {
                    throw InputError.missingGradeTable
                }
                try Self.setCount(item, market: market, quantity: quantity, in: &plan,
                                  now: now, screenshotTakenAt: screenshotTakenAt)
            }
        }
    }

    /// Count a listed favorite before choosing a gift. A newer bag edit takes precedence.
    public func countFavorite(_ choice: NeighborGuide.Favorite, quantity: Int?, in scope: PlayGoalScope,
                              now: Date = .now, screenshotTakenAt: Date? = nil) throws -> PlayGoals {
        guard scope.role != nil, quantity.map({ $0 >= 0 }) != false,
              !choice.id.isEmpty, choice.id != PlayGoals.doughID else { throw InputError.invalidBagCount }
        guard choice.canCount else { throw InputError.missingGradeTable }
        let item = RecipeIngredient(id: choice.id, name: choice.gift.title)
        return try update(scope) { plan in
            guard plan.count(for: item, marketID: choice.marketID) == choice.count else { throw InputError.changedPlan }
            try Self.setCount(item, market: choice.marketID, quantity: quantity, in: &plan,
                              now: now, screenshotTakenAt: screenshotTakenAt)
        }
    }

    private static func setCount(_ item: RecipeIngredient, market: String?, quantity: Int?,
                                 in plan: inout PlayGoals, now: Date, screenshotTakenAt: Date?) throws {
        var record = try quantity.map { units in
            try Self.stack(itemID: market ?? item.id, name: item.name, quantity: units,
                           previous: plan.count(for: item, marketID: market), now: now, screenshotTakenAt: screenshotTakenAt)
        }
        var pantry = plan.ingredientBag.filter { $0.itemID != item.id }
        if let market {
            record?.catalogueItemID = item.id
            var crops = plan.cropBag.filter { $0.itemID != market }
            if let record { crops.append(record) }
            plan.reportedCrops = crops.sorted { ($0.label, $0.itemID) < ($1.label, $1.itemID) }
        } else if let record {
            pantry.append(record)
        }
        plan.reportedIngredients = pantry
    }

    /// A player may correct a screenshot quantity, but an older image cannot supersede a newer count.
    private static func stack(itemID: String, name: String?, quantity: Int, previous: BagCrop?,
                              now: Date, screenshotTakenAt: Date?) throws -> BagCrop {
        if let screenshotTakenAt, screenshotTakenAt > now { throw InputError.invalidBagCount }
        if let screenshotTakenAt, let previous,
           previous.observedAt > screenshotTakenAt || (previous.observedAt == screenshotTakenAt && previous.origin == nil) {
            throw InputError.supersededCount
        }
        return BagCrop(itemID: itemID, name: name, quantity: quantity, observedAt: screenshotTakenAt ?? now,
                       origin: screenshotTakenAt == nil ? nil : .screenshot, iconSample: previous?.iconSample,
                       catalogueItemID: previous?.catalogueItemID)
    }

    /// Save a player's count for an exact market grade in this planet's journal.
    @discardableResult
    public func recordCrop(itemID: String, name: String?, quantity: Int, in scope: PlayGoalScope,
                           now: Date = .now, screenshotTakenAt: Date? = nil) throws -> PlayGoals {
        try recordCrops([(itemID, name, quantity)], in: scope, now: now, screenshotTakenAt: screenshotTakenAt)
    }

    /// Apply a single observation together. Missing grades stay untouched, even when the player confirms zero elsewhere.
    @discardableResult
    public func recordCrops(_ counts: [(itemID: String, name: String?, quantity: Int)], in scope: PlayGoalScope,
                            now: Date = .now, screenshotTakenAt: Date? = nil) throws -> PlayGoals {
        guard scope.role != nil, !counts.isEmpty else { throw InputError.invalidBagCount }
        return try update(scope) { plan in
            var changes: [String: BagCrop] = [:]
            for (itemID, name, quantity) in counts {
                let id = itemID.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !id.isEmpty, changes[id] == nil, quantity >= 0 else { throw InputError.invalidBagCount }
                let previous = plan.cropBag.first { $0.itemID == id }
                let label = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? previous?.name
                changes[id] = try Self.stack(itemID: id, name: label.flatMap { $0.isEmpty ? nil : $0 },
                                             quantity: quantity, previous: previous, now: now, screenshotTakenAt: screenshotTakenAt)
            }
            let unchanged = plan.cropBag.filter { changes[$0.itemID] == nil }
            plan.reportedCrops = (unchanged + changes.values).sorted { ($0.label, $0.itemID) < ($1.label, $1.itemID) }
        }
    }

    @discardableResult
    public func forgetCrop(itemID: String, in scope: PlayGoalScope) throws -> PlayGoals {
        guard scope.role != nil else { throw InputError.invalidBagCount }
        let id = itemID.trimmingCharacters(in: .whitespacesAndNewlines)
        return try update(scope) { plan in plan.reportedCrops = plan.cropBag.filter { $0.itemID != id } }
    }

    /// Correct an exact visit or a date-only report without touching other visits that day.
    public func setDatedVisit(_ timing: NeighborReportTime, name: String, visited: Bool, note: String?,
                              in scope: PlayGoalScope) throws -> ReportedVisit? {
        guard scope.role != nil, let date = timing.earliest, date <= .now, !name.isEmpty else {
            throw InputError.invalidVisit
        }
        let day = timing.dayBounds == nil ? nil : timing
        let key = ReportedVisit.nameKey(name)
        var reports = try read(scope).visits
        let index = reports.firstIndex {
            ReportedVisit.nameKey($0.name) == key && $0.reportedAt == date && $0.day == day
        }
        var result: ReportedVisit?
        if visited {
            var entry = index.map { reports[$0] } ?? ReportedVisit(name: name, reportedAt: date, day: day)
            if let note {
                guard let text = ReportedVisit.normalizedNote(note) else { throw InputError.invalidVisit }
                entry.note = text
            }
            if let index { reports[index] = entry }
            else { reports.append(entry) }
            result = entry
        } else if let index {
            reports.remove(at: index)
        } else {
            return nil
        }
        _ = try update(scope) { $0.reportedVisits = reports }
        return result
    }

    /// Mark or undo today's player report. A repeat keeps the original report time.
    @discardableResult
    public func setVisited(_ visited: Bool, name: String, in scope: PlayGoalScope,
                           now: Date = .now, calendar: Calendar = .current) throws -> PlayGoals {
        let display = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard scope.role != nil, !display.isEmpty else { throw InputError.invalidVisit }
        let plan = try read(scope)
        let key = ReportedVisit.nameKey(display)
        let matchesToday: (ReportedVisit) -> Bool = {
            ReportedVisit.nameKey($0.name) == key && calendar.isDate($0.reportedAt, inSameDayAs: now)
        }
        if plan.visits.contains(where: matchesToday) == visited { return plan }
        return try update(scope) { plan in
            var reports = plan.visits
            if visited { reports.append(ReportedVisit(name: display, reportedAt: now)) }
            else { reports.removeAll(where: matchesToday) }
            plan.reportedVisits = reports
        }
    }

    /// Keep the player's words with today's visit, recording the visit when it isn't marked yet.
    /// Empty text clears the note and keeps the visit.
    @discardableResult
    public func setVisitNote(_ text: String, name: String, in scope: PlayGoalScope,
                             now: Date = .now, calendar: Calendar = .current) throws -> PlayGoals {
        let display = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard scope.role != nil, !display.isEmpty, let note = ReportedVisit.normalizedNote(text) else { throw InputError.invalidVisit }
        let key = ReportedVisit.nameKey(display)
        return try update(scope) { plan in
            var reports = plan.visits
            if let index = reports.lastIndex(where: {
                ReportedVisit.nameKey($0.name) == key && calendar.isDate($0.reportedAt, inSameDayAs: now)
            }) {
                reports[index].note = note
            } else {
                reports.append(ReportedVisit(name: display, reportedAt: now, note: note))
            }
            plan.reportedVisits = reports
        }
    }

    /// Save or remove a local note in the selected journal without creating a visit or gift report.
    public func setQuickGiftNote(_ text: String?, on date: Date, zone: TimeZone, for slug: String,
                                 replacing previous: EasyGifts.Note?, in scope: PlayGoalScope) throws -> EasyGifts.Note? {
        let words = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !slug.isEmpty, words.map({ (1...ReportedVisit.noteLimit).contains($0.count) }) != false,
              date.timeIntervalSinceReferenceDate.isFinite else { throw InputError.invalidVisit }
        let note = words.map { EasyGifts.Note(text: $0, date: .day(containing: date, in: zone)) }
        _ = try update(scope) { plan in
            var notes = plan.quickGiftNotes ?? [:]
            guard notes[slug] == previous else { throw InputError.changedPlan }
            notes[slug] = note
            // An emptied set records a deliberate removal for the next private backup.
            plan.quickGiftNotes = notes
        }
        return note
    }

    /// Save a confirmed chat in this planet's journal and require the old snapshot to correct it.
    public func recordNeighborChat(_ report: NeighborChatReport, replacing previous: NeighborChatReport? = nil,
                                   in scope: PlayGoalScope, now: Date = .now) throws -> PlayGoals {
        guard scope.role != nil, report.valid, report.timing.earliest.map({ $0 <= now }) == true,
              previous.map({ $0.id == report.id }) != false else { throw NeighborChatError.invalidReport }
        let plan = try read(scope)
        var reports = plan.neighborChats
        let index = reports.firstIndex { $0.id == report.id }
        let current = index.map { reports[$0] }
        if current == report { return plan }
        guard current == previous else { throw NeighborChatError.changedReport }
        if let index { reports[index] = report }
        else { reports.append(report) }
        return try update(scope) { $0.reportedNeighborChats = reports }
    }

    /// Forget a reviewed chat without removing any other reports or goals.
    public func forgetNeighborChat(_ report: NeighborChatReport, in scope: PlayGoalScope) throws -> PlayGoals {
        guard scope.role != nil else { throw NeighborChatError.invalidReport }
        let plan = try read(scope)
        var reports = plan.neighborChats
        guard let index = reports.firstIndex(where: { $0.id == report.id }) else { return plan }
        guard reports[index] == report else { throw NeighborChatError.changedReport }
        reports.remove(at: index)
        return try update(scope) { $0.reportedNeighborChats = reports.isEmpty ? nil : reports }
    }

    /// Saving the same Neighbor and precision-specific time corrects the actual gift report.
    public func recordGift(_ report: ReportedGift, in scope: PlayGoalScope, now: Date = .now) throws {
        guard scope.role != nil, report.valid,
              let earliest = report.timing.earliest, earliest <= now else { throw InputError.invalidVisit }
        let current = try read(scope)
        if current.giftReports.contains(report) { return }
        _ = try update(scope) { plan in
            var gifts = plan.giftReports
            if let index = gifts.firstIndex(where: { $0.key == report.key }) { gifts[index] = report }
            else { gifts.append(report) }
            plan.reportedGifts = gifts
        }
    }

    public func forgetGift(name: String, timing: ReportedGift.Timing, in scope: PlayGoalScope) throws -> Bool {
        let key = ReportedGift.Key(name: ReportedVisit.nameKey(name.trimmingCharacters(in: .whitespacesAndNewlines)), timing: timing)
        guard scope.role != nil, !key.name.isEmpty, timing.earliest != nil else { throw InputError.invalidVisit }
        let current = try read(scope)
        let remaining = current.giftReports.filter { $0.key != key }
        guard remaining.count != current.giftReports.count else { return false }
        _ = try update(scope) { $0.reportedGifts = remaining.isEmpty ? nil : remaining }
        return true
    }

    /// Keep confirmed reports per planet and replace a differing report only on an explicit correction.
    @discardableResult
    public func recordCooking(_ report: CookingReport, correct: Bool = false,
                              in scope: PlayGoalScope, now: Date = .now) throws -> Bool {
        guard scope.role != nil, report.valid, let date = report.instant,
              date <= now.addingTimeInterval(120) else { throw CookingReportError.invalidReport }
        var reports = try read(scope).cookingReports
        if let index = reports.firstIndex(where: { $0.reportID == report.reportID }) {
            if reports[index] == report { return true }
            guard correct else { return false }
            reports[index] = report
        } else {
            reports.append(report)
        }
        _ = try update(scope) { $0.savedCookingReports = reports }
        return true
    }

    /// Forget a single dated report without changing recipe book marks or other planets.
    public func forgetCooking(_ id: String, in scope: PlayGoalScope) throws -> Bool {
        guard scope.role != nil, CookingReport.validID(id) else { throw CookingReportError.invalidReport }
        let current = try read(scope).cookingReports
        let remaining = current.filter { $0.reportID != id }
        guard remaining.count != current.count else { return false }
        _ = try update(scope) { $0.savedCookingReports = remaining.isEmpty ? nil : remaining }
        return true
    }

    /// Keep a confirmed report in its planet. A retry of the same observation is idempotent.
    public func saveSnowfall(_ report: SnowfallReport, replacing previous: SnowfallReport? = nil,
                             in scope: PlayGoalScope, now: Date = .now) throws {
        guard scope.role != nil, report.valid, report.instant.map({ $0 <= now }) != false,
              previous.map({ $0.id == report.id && $0.neighbor == report.neighbor }) != false else {
            throw SnowfallReportError.invalidReport
        }
        var reports = try read(scope).snowfallReports
        let index = reports.firstIndex { $0.id == report.id }
        let current = index.map { reports[$0] }
        if current == report { return }
        guard current == previous else { throw SnowfallReportError.changedReport }
        if let index { reports[index] = report }
        else { reports.append(report) }
        _ = try update(scope) { $0.savedSnowfallReports = reports }
    }

    /// Remove only the reviewed report from the selected planet.
    public func forgetSnowfall(_ report: SnowfallReport, in scope: PlayGoalScope) throws -> Bool {
        guard scope.role != nil else { throw SnowfallReportError.invalidReport }
        var reports = try read(scope).snowfallReports
        guard let index = reports.firstIndex(where: { $0.id == report.id }) else { return false }
        guard reports[index] == report else { throw SnowfallReportError.changedReport }
        reports.remove(at: index)
        _ = try update(scope) { $0.savedSnowfallReports = reports.isEmpty ? nil : reports }
        return true
    }

    /// Save a new observation or correct the exact version the player reviewed.
    public func saveBond(_ report: NeighborBondReport, replacing previous: NeighborBondReport? = nil,
                         in scope: PlayGoalScope, now: Date = .now) throws {
        guard scope.role != nil, report.valid, let at = report.instant, at <= now.addingTimeInterval(120),
              previous.map({ $0.id == report.id }) != false else { throw NeighborBondError.invalidReport }
        var reports = try read(scope).bondReports
        let index = reports.firstIndex { $0.id == report.id }
        let current = index.map { reports[$0] }
        if current == report { return }
        guard current == previous else { throw NeighborBondError.changedReport }
        if let index { reports[index] = report }
        else { reports.append(report) }
        _ = try update(scope) { $0.savedBondReports = reports }
    }

    /// Forget the reviewed observation. An older independent reading can become the newest remaining one.
    public func forgetBond(_ report: NeighborBondReport, in scope: PlayGoalScope) throws {
        guard scope.role != nil else { throw NeighborBondError.invalidReport }
        var reports = try read(scope).bondReports
        guard let index = reports.firstIndex(where: { $0.id == report.id }) else { return }
        guard reports[index] == report else { throw NeighborBondError.changedReport }
        reports.remove(at: index)
        _ = try update(scope) { $0.savedBondReports = reports.isEmpty ? nil : reports }
    }

    /// Keep a confirmed layout in the selected planet and apply corrections to its exact reviewed reading.
    public func saveCropField(_ report: CropFieldReport.Saved, replacing previous: CropFieldReport.Saved? = nil,
                              in scope: PlayGoalScope, now: Date = .now) throws {
        guard scope.role != nil, previous.map({ $0.id == report.id }) != false else {
            throw CropFieldReport.InvalidReport.savedField
        }
        try report.validate(at: now)
        var saved = try read(scope).cropFields
        let index = saved.firstIndex { $0.id == report.id }
        let current = index.map { saved[$0] }
        if current == report { return }
        guard current == previous else { throw CropFieldReport.InvalidReport.changed }
        if let index { saved[index] = report } else { saved.append(report) }
        _ = try update(scope) { $0.savedCropFields = saved }
    }

    /// Forget a saved layout only if it still matches the report the player reviewed.
    public func forgetCropField(_ report: CropFieldReport.Saved, in scope: PlayGoalScope) throws -> Bool {
        guard scope.role != nil else { throw CropFieldReport.InvalidReport.savedField }
        var saved = try read(scope).cropFields
        guard let index = saved.firstIndex(where: { $0.id == report.id }) else { return false }
        guard saved[index] == report else { throw CropFieldReport.InvalidReport.changed }
        saved.remove(at: index)
        _ = try update(scope) { $0.savedCropFields = saved.isEmpty ? nil : saved }
        return true
    }

    /// Keep a confirmed observation on its own visit goal, using the reviewed report for corrections.
    public func recordNeighborRequest(_ report: NeighborRequest, goalID: UUID, replacing previous: NeighborRequest? = nil,
                                      in scope: PlayGoalScope, now: Date = .now) throws -> PlayGoal {
        guard scope.role != nil, report.valid, report.instant.map({ $0 <= now }) != false else {
            throw NeighborRequestError.invalidReport
        }
        let current = try read(scope).goals.first { $0.id == goalID }
        if let current, current.neighborRequest == report { return current }
        guard current?.neighborRequest == previous, current == nil || previous != nil else {
            throw NeighborRequestError.changedReport
        }
        var goal = current ?? PlayGoal(id: goalID, title: report.goalTitle)
        if previous?.goalTitle == goal.title { goal.title = report.goalTitle }
        goal.neighborRequest = report
        if previous?.status != report.status {
            goal.completed = report.status == .completed
        }
        _ = try update(scope) { plan in
            if let index = plan.goals.firstIndex(where: { $0.id == goalID }) { plan.goals[index] = goal }
            else { plan.goals.append(goal) }
        }
        return goal
    }

    /// Resolve a spoken title within this plan. Repeating an edit preserves the goal's identity.
    public func change(_ action: PlayGoalChange, title: String, id: UUID? = nil, priority: Int? = nil,
                       minutes: Int? = nil, recipe: SavedRecipe? = nil, note: String? = nil,
                       bookmark: String? = nil, sighting: CreatureGuide.Sighting? = nil,
                       discoveryName: String? = nil, storyKind: PlayGoal.StoryEntry.Kind? = nil,
                       crafts: Int? = nil, in scope: PlayGoalScope, names: GameNames = .init()) throws -> PlayGoal {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw InputError.invalidGoal }
        guard crafts.map({ action == .save && (1...PlayGoal.batchLimit).contains($0) }) != false else { throw InputError.invalidGoal }
        let plan = try read(scope)
        let goals = plan.goals
        guard action == .linkDiscovery || discoveryName == nil else { throw InputError.invalidGoal }
        guard action == .recordStory || storyKind == nil else { throw InputError.invalidGoal }
        // A guide re-save uses the default title. An explicitly named project can use the
        // same recipe as another goal without renaming it or taking over its bookmark.
        let guideMatches: [PlayGoal]
        if let recipe, id == nil, name == recipe.defaultGoalTitle {
            guideMatches = goals.filter { $0.recipe?.slug == recipe.slug }
        } else { guideMatches = [] }
        let matches = !guideMatches.isEmpty ? guideMatches : goals.filter { goal in
            if let id { return goal.id == id }
            if recipe != nil && goal.giftVisit != nil { return false }
            if let recipe, let existing = goal.recipe, existing.slug != recipe.slug { return false }
            return goal.matchesTitle(name, names: names)
        }
        guard matches.count <= 1 else { throw InputError.ambiguousGoal }
        guard matches.first != nil || (action == .save && id == nil) else { throw InputError.missingGoal }
        var goal = matches.first ?? PlayGoal(title: name)
        switch action {
        case .save:
            guard recipe == nil || goal.giftVisit == nil else { throw InputError.invalidGoal }
            // An edit using the displayed title must not freeze a translated label as player prose.
            if guideMatches.isEmpty && name != names.goal(goal) { goal.title = name }
            if let priority { goal.priority = priority }
            if let minutes { goal.minutes = minutes }
            if let note { goal.setNote(note) }
            if let sighting, sighting != goal.sighting {
                // Follow a correction only while the generated bookmark still describes the old clues.
                if goal.bookmark?.text == goal.sighting?.clues {
                    goal.setBookmark(sighting.clues)
                }
                goal.sighting = sighting
            }
            if let bookmark { goal.setBookmark(bookmark) }
            if let recipe {
                let followsRecipe = !guideMatches.isEmpty && goal.recipe?.defaultGoalTitle == goal.title
                goal.recipe = recipe.updating(goal.recipe)
                if followsRecipe, let defaultTitle = goal.recipe?.defaultGoalTitle { goal.title = defaultTitle }
            }
            if let crafts {
                guard goal.recipe != nil else { throw InputError.invalidGoal }
                goal.setBatchSize(crafts)
            }
        case .recordSighting:
            guard priority == nil, minutes == nil, recipe == nil, note == nil, bookmark == nil,
                  let sighting, sighting.valid else { throw InputError.invalidGoal }
            // A repeated chat call has no per-encounter ID. The native action can record identical clues deliberately.
            if goal.sightingReports.last?.sighting != sighting {
                goal.recordSighting(sighting)
            }
        case .recordStory:
            guard priority == nil, minutes == nil, recipe == nil, bookmark == nil, sighting == nil,
                  let storyKind, let text = note?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { throw InputError.invalidGoal }
            if goal.storyEntries.last?.text != text || goal.storyEntries.last?.kind != storyKind {
                goal.recordStory(storyKind, text: text)
            }
        case .linkDiscovery, .clearIdentification:
            guard scope.role != nil, priority == nil, minutes == nil, recipe == nil,
                  note == nil, bookmark == nil, sighting == nil else { throw InputError.invalidGoal }
            if action == .linkDiscovery {
                guard let discoveryName,
                      let entry = plan.collectionEntry(named: discoveryName, category: .creatures),
                      entry.state == .discovered else { throw InputError.invalidCollectionNote }
                goal.linkDiscovery(entry)
            } else {
                goal.clearIdentification()
            }
        case .finish, .pause, .reopen:
            guard priority == nil, minutes == nil, recipe == nil, note == nil, bookmark == nil,
                  sighting == nil else { throw InputError.invalidGoal }
            if action == .pause && goal.completed { throw InputError.invalidGoal }
            goal.completed = action == .finish
            goal.isPutAway = action == .pause
        }
        if goal != matches.first { try save(goal, in: scope) }
        return goal
    }

    @discardableResult
    public func savePublishedVignette(_ goal: PlayGoal, in scope: PlayGoalScope) throws -> PlayGoal {
        guard let setup = goal.setup, let referenceName = setup.referenceName, setup.valid else { throw InputError.invalidGoal }
        let matches = try read(scope).goals.filter { $0.title.caseInsensitiveCompare(goal.title) == .orderedSame }
        guard matches.count <= 1 else { throw InputError.ambiguousGoal }
        if let existing = matches.first {
            guard existing.setup?.referenceName == referenceName else { throw InputError.ambiguousGoal }
            return existing
        }
        _ = try save(goal, in: scope)
        return goal
    }

    @discardableResult
    public func save(_ goal: PlayGoal, in scope: PlayGoalScope) throws -> PlayGoals {
        var edited = goal
        edited.title = goal.title.trimmingCharacters(in: .whitespacesAndNewlines)
        edited.dropBatchWithoutRecipe()
        guard !edited.title.isEmpty, (1...5).contains(edited.priority),
              edited.validSightings, edited.validStoryEntries, edited.validJournalPageLinks,
              edited.setup?.valid != false, edited.validBatch,
              edited.neighborRequest.map({ $0.valid && scope.role != nil }) != false,
              edited.minutes.map({ (1...1440).contains($0) }) != false else { throw InputError.invalidGoal }
        return try update(scope) { plan in
            let index = plan.goals.firstIndex(where: { $0.id == edited.id })
            if let index, plan.goals[index].neighborRequest != edited.neighborRequest {
                throw NeighborRequestError.changedReport
            }
            if let name = edited.identifiedCreature,
               index.flatMap({ plan.goals[$0].identifiedCreature }) != name {
                guard scope.role != nil,
                      plan.collectionEntry(named: name, category: .creatures)?.state == .discovered else {
                    throw InputError.invalidCollectionNote
                }
            }
            if let index { plan.goals[index] = edited }
            else { plan.goals.append(edited) }
        }
    }

    @discardableResult
    public func setCollectionFocus(_ focus: CollectionFocus, in scope: PlayGoalScope) throws -> PlayGoals {
        try update(scope) { $0.collectionFocus = focus }
    }

    @discardableResult
    public func savePersonalStep(_ step: PersonalVisitStep, in scope: PlayGoalScope, editing: Bool = false) throws -> PlayGoals {
        try update(scope) { plan in
            var steps = plan.personalSteps
            var saved = step
            saved.title = step.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if let index = steps.firstIndex(where: { $0.id == step.id }) {
                guard editing else { throw InputError.invalidPersonalStep }
                saved.completedAt = steps[index].completedAt
                steps[index] = saved
            } else {
                guard !editing else { throw InputError.invalidPersonalStep }
                steps.append(saved)
            }
            guard saved.valid else { throw InputError.invalidPersonalStep }
            plan.savedPersonalSteps = steps
        }
    }

    @discardableResult
    public func setPersonalStepCompleted(_ completed: Bool, id: UUID, in scope: PlayGoalScope,
                                         at date: Date = .now, calendar: Calendar = .current) throws -> PlayGoals {
        try update(scope) { plan in
            var steps = plan.personalSteps
            guard let index = steps.firstIndex(where: { $0.id == id }), date >= steps[index].addedAt,
                  steps[index].occurs(on: date, calendar: calendar) else { throw InputError.invalidPersonalStep }
            steps[index].completedAt = completed ? date : nil
            plan.savedPersonalSteps = steps
        }
    }

    @discardableResult
    public func removePersonalStep(_ id: UUID, in scope: PlayGoalScope) throws -> PlayGoals {
        try update(scope) { plan in
            let remaining = plan.personalSteps.filter { $0.id != id }
            plan.savedPersonalSteps = remaining.isEmpty ? nil : remaining
        }
    }

    @discardableResult
    public func setMinutes(_ minutes: Int?, in scope: PlayGoalScope) throws -> PlayGoals {
        guard minutes.map({ (1...1440).contains($0) }) != false else { throw InputError.invalidMinutes }
        return try update(scope) { $0.minutes = minutes }
    }

    /// Change the usual visit settings in one write and return both versions, so the player can undo it.
    @discardableResult
    public func changePreferences(in scope: PlayGoalScope, _ change: @Sendable (inout PlayPreferences) -> Void) throws
        -> (before: PlayPreferences, after: PlayPreferences) {
        var before = PlayPreferences()
        var after = PlayPreferences()
        _ = try update(scope) { plan in
            before = plan.preferences
            var edited = before
            change(&edited)
            guard edited.minutes.map({ (1...1440).contains($0) }) != false else { throw InputError.invalidMinutes }
            plan.minutes = edited.minutes
            plan.collectionFocus = edited.collectionFocus
            plan.prioritizeReward = edited.prioritizeReward
            after = edited
        }
        return (before, after)
    }

    @discardableResult
    public func setCompleted(_ completed: Bool, id: UUID, in scope: PlayGoalScope) throws -> PlayGoals {
        try update(scope) { plan in
            guard let index = plan.goals.firstIndex(where: { $0.id == id }) else { throw InputError.missingGoal }
            guard !plan.goals[index].isPutAway else { throw InputError.invalidGoal }
            plan.goals[index].completed = completed
        }
    }

    /// Add a saved page from this journal to the current goal, including after a finish is undone.
    @discardableResult
    public func linkJournalPage(_ pageID: UUID, to goalID: UUID, in scope: PlayGoalScope) throws -> PlayGoals {
        let current = try read(scope)
        guard let index = current.goals.firstIndex(where: { $0.id == goalID }) else { throw InputError.missingGoal }
        var goal = current.goals[index]
        goal.addSupportingJournalPage(pageID)
        guard goal != current.goals[index] else { return current }
        return try update(scope) { $0.goals[index] = goal }
    }

    @discardableResult
    public func delete(_ id: UUID, in scope: PlayGoalScope) throws -> PlayGoals {
        try update(scope) { $0.goals.removeAll { $0.id == id } }
    }

    /// Delete only the version Sprout named. Keep page identities and dates, never page contents.
    public func deleteForUndo(_ goal: PlayGoal, in scope: PlayGoalScope, memories: MemoryBook?) async throws -> UUID {
        var pages: [UUID: Date] = [:]
        for id in goal.supportingJournalPageIDs + [goal.journalPageID].compactMap({ $0 }) {
            pages[id] = try await memories?.linkedPage(id, from: scope)?.page.recordedAt
        }
        guard let index = try read(scope).goals.firstIndex(of: goal) else { throw InputError.changedPlan }
        try delete(goal.id, in: scope)
        let receipt = UUID()
        deletedGoals[receipt] = (scope, goal, index, pages)
        return receipt
    }

    /// Check the receipt again after reading the book. Another window may have saved or cleared the plan.
    public func undoGoalDeletion(_ receipt: UUID, in scope: PlayGoalScope, memories: MemoryBook?) async throws
        -> (goal: PlayGoal, skipped: Int)? {
        guard let saved = deletedGoals[receipt], saved.scope == scope else { return nil }
        var visible = Set<UUID>()
        for (id, date) in saved.pages {
            if try await memories?.linkedPage(id, from: scope)?.page.recordedAt == date {
                visible.insert(id)
            }
        }
        guard deletedGoals[receipt] != nil else { return nil }
        var goal = saved.goal
        var skipped = 0
        if let original = goal.journalPageID, !visible.contains(original) {
            goal.journalPageID = nil
            skipped += 1
        }
        for id in goal.supportingJournalPageIDs where !visible.contains(id) {
            goal.removeSupportingJournalPage(id)
            skipped += 1
        }
        try update(scope) { $0.goals.insert(goal, at: min(saved.index, $0.goals.count)) }
        return (goal, skipped)
    }

    /// Omit the note when marking a discovery to keep the player's existing clue.
    @discardableResult
    public func recordCollection(_ name: String, category: CollectionNote.Category, state: CollectionNote.State,
                                 note: String? = nil, replacing previous: CollectionNote?, in scope: PlayGoalScope,
                                 catalogueID: String? = nil) throws -> CollectionNote {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard scope.role != nil, !title.isEmpty else { throw InputError.invalidCollectionNote }
        let plan = try read(scope)
        let stored = plan.collectionEntry(named: title, category: category)
        guard stored == previous, catalogueID == nil || previous?.linkedID == nil || previous?.linkedID == catalogueID,
              catalogueID == nil || !plan.collectionNotes.contains(where: {
                  $0.category == category && $0.catalogueID == catalogueID && $0 != previous
              }) else {
            throw InputError.invalidCollectionNote
        }
        let text = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? previous?.note ?? ""
        if let previous, state == previous.state && text == previous.note && (catalogueID == nil || catalogueID == previous.catalogueID) {
            return previous
        }
        let link = CollectionNote.link(previous, to: catalogueID)
        let entry = CollectionNote(category: category, name: previous?.name ?? title, state: state, note: text,
                                   reportedAt: .now,
                                   screenshotCapturedAt: previous?.state == state ? previous?.screenshotCapturedAt : nil,
                                   portableEntryID: link.portable, matchedID: link.matched)
        _ = try update(scope) { plan in
            plan.namedEntries = [entry] + plan.collectionNotes.filter { $0.id != entry.id }
        }
        return entry
    }

    /// Save a reviewed batch in one transaction. Other entries and existing clues stay with the planet.
    @discardableResult
    public func confirmLearnedDishes(_ dishes: [DishGuide.Dish], capturedAt: Date?, in scope: PlayGoalScope) throws -> Int {
        let now = Date.now
        guard scope.role != nil, !dishes.isEmpty, capturedAt.map({ $0 <= now }) ?? true else {
            throw InputError.invalidCollectionNote
        }
        var saved = 0
        _ = try update(scope) { plan in
            var seen = Set<String>()
            let additions = try dishes.compactMap { dish -> CollectionNote? in
                guard let title = dish.name, !title.isEmpty else { throw InputError.invalidCollectionNote }
                guard seen.insert(title.lowercased()).inserted else { return nil }
                let previous = plan.recipeCollectionEntry(named: title, recipeID: dish.id, uniqueName: true)
                guard previous?.state != .discovered else { return nil }
                if let sameName = plan.collectionEntry(named: title, category: .dishes), sameName != previous {
                    throw InputError.invalidCollectionNote
                }
                let link = CollectionNote.link(previous, to: dish.id)
                return CollectionNote(category: .dishes, name: previous?.name ?? title, state: .discovered,
                                      note: previous?.note ?? "", reportedAt: now, screenshotCapturedAt: capturedAt,
                                      portableEntryID: link.portable, matchedID: link.matched)
            }
            saved = additions.count
            let ids = Set(additions.map(\.id))
            plan.namedEntries = additions + plan.collectionNotes.filter { !ids.contains($0.id) }
        }
        return saved
    }

    /// Keep a newer player reading even when an older screenshot arrives later.
    public func recordOmnidexCount(_ report: OmnidexCount, in scope: PlayGoalScope) throws -> Bool {
        guard scope.role != nil, report.valid else { throw InputError.invalidCollectionNote }
        let current = try read(scope).omnidexCounts
        if let prior = current.first(where: { $0.track == report.track }), prior.observedAt > report.observedAt {
            return false
        }
        _ = try update(scope) { plan in
            plan.savedOmnidexCounts = [report] + current.filter { $0.track != report.track }
        }
        return true
    }

    /// Apply a confirmed page as one change, retaining the player's spelling and any earlier clues.
    public func recordPage(_ entries: [(name: String, id: String?)], category: CollectionNote.Category,
                           state: CollectionNote.State, in scope: PlayGoalScope) throws -> [String] {
        try recordPageReceipt(entries, category: category, state: state, in: scope).lines
    }

    /// Word a collection batch from the notes examined and saved by its single update.
    public func recordPageReceipt(_ entries: [(name: String, id: String?)], category: CollectionNote.Category,
                                  state: CollectionNote.State, in scope: PlayGoalScope) throws -> (lines: [String], display: [String]) {
        guard scope.role != nil else { throw InputError.invalidCollectionNote }
        let now = Date.now
        var notes = try read(scope).collectionNotes
        var changes: [(before: CollectionNote?, after: CollectionNote)] = []
        var lines: [String] = []
        var display: [String] = []
        let copy = AdviceLanguage.player
        for entry in entries {
            let key = RecipeGuide.catalogueNameKey(entry.name)
            let matches = notes.filter {
                $0.category == category && ((entry.id != nil && $0.catalogueID == entry.id) ||
                    RecipeGuide.catalogueNameKey($0.name) == key)
            }
            guard matches.count <= 1 else {
                lines.append("Choose which saved entry to update · " + entry.name)
                display.append(copy.core("Which saved entry for %@ should I change?", entry.name))
                continue
            }
            let prior = matches.first
            if let id = entry.id, let old = prior?.linkedID, old != id {
                lines.append("Check the saved ID for \(entry.name). Nothing changed for this name.")
                display.append(copy.core("Your saved entry for %@ points to a different item. I left it alone.", entry.name))
                continue
            }
            if let prior, prior.reportedAt > now || (prior.state == state && (entry.id == nil || prior.catalogueID == entry.id)) {
                lines.append("Kept · " + prior.description)
                display.append(copy.core("Kept · %@", prior.description(names: .init(), copy: copy)))
                continue
            }
            let link = CollectionNote.link(prior, to: entry.id)
            let new = CollectionNote(category: category, name: prior?.name ?? entry.name, state: state,
                                     note: prior?.note ?? "", reportedAt: now, portableEntryID: link.portable, matchedID: link.matched)
            notes.removeAll { $0.id == new.id }
            notes.insert(new, at: 0)
            changes.append((prior, new))
            lines.append("Saved · " + new.description)
            display.append(copy.core("Saved · %@", new.description(names: .init(), copy: copy)))
        }
        guard !changes.isEmpty else { return (lines, display) }
        _ = try update(scope) { $0.namedEntries = notes }
        let receipt = UUID()
        caught[receipt] = (scope, changes)
        lines.append("To undo this batch, use take_back_catch with undo_id \(receipt.uuidString).")
        display.append(copy.core("Ask me to take back this group of entries while the app is open. Later edits stay."))
        return (lines, display)
    }

    /// Reverse just the reports still identical to the ones in this receipt.
    public func undoCatch(_ receipt: UUID, in scope: PlayGoalScope) throws -> [String] {
        guard let saved = caught[receipt], saved.scope == scope else { return [] }
        var notes = try read(scope).collectionNotes
        var restored: [String] = []
        for change in saved.changes.reversed() {
            guard let index = notes.firstIndex(of: change.after) else { continue }
            if let prior = change.before { notes[index] = prior }
            else { notes.remove(at: index) }
            restored.append(change.after.name)
        }
        if !restored.isEmpty { _ = try update(scope) { $0.namedEntries = notes } }
        caught[receipt] = nil
        return restored
    }

    /// Add only the reviewed new names in one write. Never change an existing report or its clue.
    @discardableResult
    public func addCollectionPage(_ page: CollectionPage, state: CollectionNote.State, in scope: PlayGoalScope) throws -> PlayGoals {
        guard scope.role != nil, !page.names.isEmpty else { throw InputError.invalidCollectionNote }
        return try update(scope) { plan in
            let now = Date.now
            let additions = try page.names.map { name in
                guard plan.collectionEntry(named: name, category: page.category) == nil else {
                    throw InputError.invalidCollectionNote
                }
                return CollectionNote(category: page.category, name: name, state: state, note: "", reportedAt: now)
            }
            plan.namedEntries = additions + plan.collectionNotes
        }
    }

    public func removeCollectionNote(_ entry: CollectionNote, in scope: PlayGoalScope) throws {
        _ = try update(scope) { plan in
            guard plan.collectionNotes.contains(entry) else { throw InputError.invalidCollectionNote }
            plan.namedEntries = plan.collectionNotes.filter { $0.id != entry.id }
        }
    }

    /// Keep the original report time, screenshot date and portable identity for a single reversal.
    public func forgetForUndo(_ entry: CollectionNote, in scope: PlayGoalScope) throws -> UUID {
        guard let index = try read(scope).collectionNotes.firstIndex(of: entry) else {
            throw InputError.invalidCollectionNote
        }
        try removeCollectionNote(entry, in: scope)
        let receipt = UUID()
        forgottenNotes[receipt] = (scope, entry, index)
        return receipt
    }

    public func undoCollectionForget(_ receipt: UUID, in scope: PlayGoalScope) throws -> CollectionNote? {
        guard let saved = forgottenNotes[receipt], saved.scope == scope else { return nil }
        try update(scope) { plan in
            var notes = plan.collectionNotes
            notes.insert(saved.note, at: min(saved.index, notes.count))
            plan.namedEntries = notes
        }
        return saved.note
    }

    /// Remove the whole entry so a later import of this planet starts with an empty plan.
    public func clear(_ scope: PlayGoalScope, matching reviewed: PlayGoals) throws {
        guard try read(scope) == reviewed else { throw InputError.changedPlan }
        var all = try load()
        guard all.contains(where: { $0.scope == scope }) else { return }
        all.removeAll { $0.scope == scope }
        try persist(all)
        deletedGoals = deletedGoals.filter { $0.value.scope != scope }
        forgottenNotes = forgottenNotes.filter { $0.value.scope != scope }
    }

    /// Remember a selected public item or a personal label for this icon.
    public func identifySlot(_ slot: BackpackSlot, name: String, grade: CropGrade?, ingredient: RecipeIngredient? = nil,
                             catalogueItem: CatalogueReader.BackpackItem? = nil, quantity: Int,
                             replacing old: BagCrop?, choosingTaught chosen: BagCrop? = nil,
                             in scope: PlayGoalScope, takenAt: Date) throws -> PlayGoals {
        guard [grade != nil, ingredient != nil, catalogueItem != nil, chosen != nil].filter({ $0 }).count <= 1,
              chosen == nil || old == nil else { throw InputError.invalidBagCount }
        let taught = old ?? chosen
        let marketGrade = grade ?? catalogueItem?.marketGrade
        let selectedName = marketGrade?.name ?? ingredient?.name ?? catalogueItem?.name ?? name
        let label = (chosen?.label ?? (old?.isPersonalItem == false ? old?.label ?? name : selectedName))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard scope.role != nil, !label.isEmpty, quantity > 0 else { throw InputError.invalidBagCount }
        return try update(scope) { plan in
            let known = plan.cropBag + plan.ingredientBag
            guard slot.match(in: known) == old else { throw InputError.changedPlan }
            if let chosen, !slot.matchingCandidates(in: known).contains(chosen) { throw InputError.changedPlan }
            if let ingredient, !plan.screenshotIngredients.contains(ingredient) { throw InputError.changedPlan }
            let id = marketGrade?.itemID ?? ingredient?.id ?? catalogueItem?.id ?? taught?.itemID ?? ("personal." + UUID().uuidString)
            let personalLabel = old.flatMap { $0.itemID == id ? nil : $0 }
            if let personalLabel {
                guard personalLabel.isPersonalItem else { throw InputError.changedPlan }
                guard takenAt >= personalLabel.observedAt else { throw InputError.supersededCount }
            }
            let isCrop = marketGrade != nil || (taught.map { plan.cropBag.contains($0) } ?? false)
            let other = isCrop ? plan.ingredientBag : plan.cropBag
            guard !other.contains(where: { $0.itemID == id }) else { throw InputError.changedPlan }
            let previous = known.first { $0.itemID == id }
            var stack = try Self.stack(itemID: id, name: label, quantity: quantity, previous: previous,
                                       now: .now, screenshotTakenAt: takenAt)
            // A player may resolve this reading even though its icon also resembles another learned item.
            // Keep the earlier distinguishable sample in that case.
            stack.iconSample = chosen?.iconSample ?? slot.sample
            if let marketGrade { stack.catalogueItemID = marketGrade.id }
            if let personalLabel {
                plan.reportedIngredients = plan.ingredientBag.filter { $0.itemID != personalLabel.itemID }
            }
            if isCrop {
                plan.reportedCrops = (plan.cropBag.filter { $0.itemID != id } + [stack])
                    .sorted { ($0.label, $0.itemID) < ($1.label, $1.itemID) }
            } else {
                plan.reportedIngredients = plan.ingredientBag.filter { $0.itemID != id } + [stack]
            }
        }
    }

    /// What a batch of named stack counts did. A stack with a newer count keeps it and is only reported.
    public struct NamedCountResult: Sendable {
        public let recorded: [BagCrop]
        public let keptNewerCount: [String]
    }

    /// Record counts for public items the player named, each in the bag that holds its kind of item.
    /// One transaction: an invalid row leaves the whole bag unchanged.
    @discardableResult
    public func recordNamedStacks(_ stacks: [(item: CatalogueReader.BackpackItem, quantity: Int)], in scope: PlayGoalScope,
                                  now: Date = .now, screenshotTakenAt: Date? = nil) throws -> NamedCountResult {
        guard scope.role != nil, !stacks.isEmpty, stacks.allSatisfy({ $0.quantity >= 0 }) else { throw InputError.invalidBagCount }
        var recorded: [BagCrop] = []
        var keptNewer: [String] = []
        _ = try update(scope) { plan in
            var seen = Set<String>()
            for (item, quantity) in stacks {
                let market = item.marketGrade
                let id = market?.itemID ?? item.id
                guard seen.insert(id).inserted else { throw InputError.invalidBagCount }
                if id == PlayGoals.doughID {
                    let date = screenshotTakenAt ?? now
                    if let screenshotTakenAt, let old = plan.doughCounts.first(where: { $0.observedAt == screenshotTakenAt }),
                       old.origin == nil || old.quantity != quantity {
                        keptNewer.append(item.name)
                        continue
                    }
                    let stack = try Self.stack(itemID: id, name: item.name, quantity: quantity,
                                               previous: nil, now: now, screenshotTakenAt: screenshotTakenAt)
                    plan.replaceDoughCounts(plan.doughCounts.filter { $0.observedAt != date } + [stack])
                    recorded.append(stack)
                    continue
                }
                let isCrop = market != nil
                guard !(isCrop ? plan.ingredientBag : plan.cropBag).contains(where: { $0.itemID == id }) else {
                    throw InputError.changedPlan
                }
                let previous = (plan.cropBag + plan.ingredientBag).first { $0.itemID == id }
                var stack: BagCrop
                do {
                    stack = try Self.stack(itemID: id, name: market?.name ?? item.name, quantity: quantity,
                                           previous: previous, now: now, screenshotTakenAt: screenshotTakenAt)
                } catch InputError.supersededCount {
                    keptNewer.append(market?.name ?? item.name)
                    continue
                }
                if let market { stack.catalogueItemID = market.id }
                if isCrop {
                    plan.reportedCrops = (plan.cropBag.filter { $0.itemID != id } + [stack])
                        .sorted { ($0.label, $0.itemID) < ($1.label, $1.itemID) }
                } else {
                    plan.reportedIngredients = plan.ingredientBag.filter { $0.itemID != id } + [stack]
                }
                recorded.append(stack)
            }
        }
        return NamedCountResult(recorded: recorded, keptNewerCount: keptNewer)
    }

    public func forgetNamedStack(_ stack: BagCrop, in scope: PlayGoalScope) throws -> PlayGoals {
        try update(scope) { plan in
            guard stack.isPersonalItem, plan.namedStacks.contains(stack) else { throw InputError.changedPlan }
            plan.reportedIngredients = plan.ingredientBag.filter { $0.itemID != stack.itemID }
        }
    }

    /// Remove the match for future screenshots while keeping the recorded count.
    public func forgetBackpackIcon(_ stack: BagCrop, in scope: PlayGoalScope) throws -> PlayGoals {
        guard stack.iconSample != nil else { throw InputError.changedPlan }
        return try update(scope) { plan in
            var cleared = stack
            cleared.iconSample = nil
            if let index = plan.cropBag.firstIndex(of: stack) {
                var crops = plan.cropBag
                crops[index] = cleared
                plan.reportedCrops = crops
            } else if let index = plan.ingredientBag.firstIndex(of: stack) {
                var ingredients = plan.ingredientBag
                ingredients[index] = cleared
                plan.reportedIngredients = ingredients
            } else {
                throw InputError.changedPlan
            }
        }
    }

    public struct ScreenshotUpdate: Sendable {
        fileprivate let scope: PlayGoalScope
        fileprivate let before: [BagCrop]
        fileprivate let ingredients: Set<String>
        public let applied: [BagCrop]
    }

    public enum ScreenshotInventory: Sendable {
        case text(ScreenshotText)
        case slots([BackpackSlot])
    }

    public struct ScreenshotBatchPicture: Sendable {
        public let update: ScreenshotUpdate?
        public let repeatedStacks: [String]
    }

    /// Resolve every picture against the same bag before writing. Leave repeated stacks for review.
    public func applyScreenshotBatch(_ pictures: [ScreenshotInventory], grades: [CropGrade], takenAt: Date,
                                     in scope: PlayGoalScope, now: Date = .now) throws -> [ScreenshotBatchPicture] {
        guard scope.role != nil, takenAt <= now else { throw InputError.invalidBagCount }
        let plan = try read(scope)
        let proposals = pictures.map { picture in
            switch picture {
            case .text(let text): return screenshotUpdate(text, grades: grades, takenAt: takenAt, in: scope, plan: plan)
            case .slots(let slots): return slotUpdate(slots, takenAt: takenAt, in: scope, plan: plan)
            }
        }
        let known = plan.cropBag + plan.ingredientBag
        // An unreadable or ambiguous occurrence still conflicts with a clear occurrence of the same item.
        let occurrences = zip(pictures, proposals).map { picture, proposal -> [String: String] in
            var labels: [String: String] = [:]
            for row in proposal?.applied ?? [] { labels[row.itemID] = row.label }
            if case .slots(let slots) = picture {
                for row in slots.flatMap({ $0.matchingCandidates(in: known) }) { labels[row.itemID] = row.label }
            }
            return labels
        }
        var seen = Set<String>()
        var repeated = Set<String>()
        for id in occurrences.flatMap({ $0.keys }) where !seen.insert(id).inserted { repeated.insert(id) }
        let results = zip(proposals, occurrences).map { proposal, occurrence -> ScreenshotBatchPicture in
            let labels = repeated.compactMap { occurrence[$0] }.sorted()
            guard let proposal else { return .init(update: nil, repeatedStacks: labels) }
            let rows = proposal.applied.filter { !repeated.contains($0.itemID) }
            let before = proposal.before.filter { !repeated.contains($0.itemID) }
            let update = rows.isEmpty ? nil : ScreenshotUpdate(scope: scope, before: before,
                                                               ingredients: proposal.ingredients, applied: rows)
            return .init(update: update, repeatedStacks: labels)
        }
        let accepted = results.compactMap(\.update)
        if !accepted.isEmpty {
            let ingredients = accepted.reduce(into: Set<String>()) { ids, change in
                ids.formUnion(change.applied.lazy.map(\.itemID).filter { change.ingredients.contains($0) })
            }
            try replaceScreenshotRows(.init(scope: scope, before: accepted.flatMap(\.before),
                                            ingredients: ingredients, applied: accepted.flatMap(\.applied)), undo: false)
        }
        return results
    }

    /// Resolve a whole image against the same catalogue and plan. Repeated images replace counts, never add them.
    public func applyScreenshot(_ text: ScreenshotText, grades: [CropGrade], takenAt: Date,
                                in scope: PlayGoalScope, now: Date = .now) throws -> ScreenshotUpdate? {
        guard scope.role != nil, takenAt <= now, !grades.isEmpty else { return nil }
        guard let update = screenshotUpdate(text, grades: grades, takenAt: takenAt, in: scope, plan: try read(scope))
        else { return nil }
        try replaceScreenshotRows(update, undo: false)
        return update
    }

    private func screenshotUpdate(_ text: ScreenshotText, grades: [CropGrade], takenAt: Date,
                                  in scope: PlayGoalScope, plan: PlayGoals) -> ScreenshotUpdate? {
        guard !grades.isEmpty else { return nil }
        var matches: [String: Set<String>] = [:]
        var names: [String: String] = [:]
        var catalogueIDs: [String: String] = [:]
        for grade in grades {
            matches[grade.name.lowercased(), default: []].insert(grade.itemID)
            names[grade.itemID] = grade.name
            catalogueIDs[grade.itemID] = grade.id
        }
        var ingredients = Set<String>()
        for item in plan.screenshotIngredients {
            ingredients.insert(item.id)
            matches[item.name.lowercased(), default: []].insert(item.id)
            names[item.id] = item.name
        }
        var applied: [BagCrop] = []
        var before: [BagCrop] = []
        for (key, units) in text.automaticStacks() {
            guard let ids = matches[key], ids.count == 1, let id = ids.first,
                  !applied.contains(where: { $0.itemID == id }) else { continue }
            let ingredient = ingredients.contains(id)
            let other = ingredient ? plan.cropBag : plan.ingredientBag
            guard !other.contains(where: { $0.itemID == id }) else { continue }
            let bag = ingredient ? plan.ingredientBag : plan.cropBag
            let previous = bag.first { $0.itemID == id }
            if let previous {
                guard previous.observedAt < takenAt else { continue }
                before.append(previous)
            }
            applied.append(BagCrop(itemID: id, name: names[id], quantity: units,
                                   observedAt: takenAt, origin: .automaticScreenshot,
                                   iconSample: previous?.iconSample,
                                   catalogueItemID: ingredient ? nil : catalogueIDs[id] ?? previous?.catalogueItemID))
        }
        guard !applied.isEmpty else { return nil }
        return ScreenshotUpdate(scope: scope, before: before, ingredients: ingredients, applied: applied)
    }

    /// Only very close icon repeats with an independently readable number may change a learned stack.
    public func applySlots(_ slots: [BackpackSlot], takenAt: Date, in scope: PlayGoalScope) throws -> ScreenshotUpdate? {
        guard scope.role != nil, takenAt <= Date.now else { return nil }
        guard let update = slotUpdate(slots, takenAt: takenAt, in: scope, plan: try read(scope)) else { return nil }
        try replaceScreenshotRows(update, undo: false)
        return update
    }

    private func slotUpdate(_ slots: [BackpackSlot], takenAt: Date,
                            in scope: PlayGoalScope, plan: PlayGoals) -> ScreenshotUpdate? {
        let known = plan.cropBag + plan.ingredientBag
        let ingredients = Set(plan.ingredientBag.map(\.itemID))
        let ambiguousIDs = ingredients.intersection(plan.cropBag.map(\.itemID))
        var matches: [String: [BackpackSlot]] = [:]
        for slot in slots {
            for candidate in slot.matchingCandidates(in: known) {
                matches[candidate.itemID, default: []].append(slot)
            }
        }
        var before: [BagCrop] = []
        var applied: [BagCrop] = []
        for row in known {
            guard !ambiguousIDs.contains(row.itemID) else { continue }
            guard row.observedAt < takenAt, let found = matches[row.itemID], found.count == 1,
                  let slot = found.first, slot.match(in: known) == row,
                  let units = slot.automaticQuantity else { continue }
            before.append(row)
            applied.append(BagCrop(itemID: row.itemID, name: row.name, quantity: units, observedAt: takenAt,
                                   origin: .automaticScreenshot, iconSample: row.iconSample,
                                   catalogueItemID: row.catalogueItemID))
        }
        guard !applied.isEmpty else { return nil }
        return ScreenshotUpdate(scope: scope, before: before, ingredients: ingredients, applied: applied)
    }

    public func undoScreenshot(_ change: ScreenshotUpdate) throws {
        try replaceScreenshotRows(change, undo: true)
    }

    private func replaceScreenshotRows(_ change: ScreenshotUpdate, undo: Bool) throws {
        let ids = Set(change.applied.map(\.itemID))
        _ = try update(change.scope) { plan in
            if undo {
                let current = (plan.cropBag + plan.ingredientBag).filter { ids.contains($0.itemID) }
                guard current.count == ids.count, current.allSatisfy({ change.applied.contains($0) })
                else { throw InputError.changedPlan }
            }
            let rows = undo ? change.before : change.applied
            let crops = plan.cropBag.filter { !ids.contains($0.itemID) }
                + rows.filter { !change.ingredients.contains($0.itemID) }
            plan.reportedCrops = crops.sorted { ($0.label, $0.itemID) < ($1.label, $1.itemID) }
            plan.reportedIngredients = plan.ingredientBag.filter { !ids.contains($0.itemID) }
                + rows.filter { change.ingredients.contains($0.itemID) }
        }
    }

    func update(_ scope: PlayGoalScope, change: (inout PlayGoals) throws -> Void) throws -> PlayGoals {
        var all = try load()
        let index = all.firstIndex { $0.scope == scope }
        var plan = index.map { all[$0].plan } ?? PlayGoals()
        try change(&plan)
        if let index { all[index].plan = plan } else { all.append(Entry(scope: scope, plan: plan)) }
        try persist(all)
        // All saves, including imports and undo itself, retire receipts for the same identity.
        deletedGoals = deletedGoals.filter { _, saved in
            saved.scope != scope || !plan.goals.contains { goal in
                goal.id == saved.goal.id || (goal.portableID != nil && goal.portableID == saved.goal.portableID)
            }
        }
        caught = caught.compactMapValues { saved in
            guard saved.scope == scope else { return saved }
            let remaining = saved.changes.filter { plan.collectionNotes.contains($0.after) }
            return remaining.isEmpty ? nil : (scope: scope, changes: remaining)
        }
        forgottenNotes = forgottenNotes.filter { _, saved in
            saved.scope != scope || !plan.collectionNotes.contains { note in
                note.id == saved.note.id || (note.portableEntryID != nil && note.portableEntryID == saved.note.portableEntryID)
            }
        }
        return plan
    }

    private func persist(_ all: [Entry]) throws {
        if let file {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(all).write(to: file, options: .atomic)
        }
        entries = all
    }
}

extension PlayGoals {
    /// A copy that uses counts the player just said, replacing saved counts for the same items. Answers use it
    /// once and drop it. It is never saved. `only` leaves the saved bag out of the answer.
    public func saying(_ said: SaidCounts, only: Bool = false, at now: Date) -> Self {
        var plan = self
        if only {
            // “Only my wheat” still means the wheat they saved.
            plan.reportedIngredients = ingredientBag.filter { said.named.contains($0.catalogueItemID ?? $0.itemID) }
            plan.reportedCrops = cropBag.filter { said.named.contains($0.catalogueItemID ?? $0.itemID) }
        }
        return plan.forThisCheck(said.counts, at: now).naming(said.names)
    }
}
