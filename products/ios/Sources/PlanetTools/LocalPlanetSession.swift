import Foundation
import MCP
import PlanetCore

/// One local MCP connection to the planet and readings the player opened.
public struct LocalPlanetSession: Sendable {
    public let client: Client
    /// The offline answer steps backward by the same number of comparisons as the tool.
    public static let timelinePageSize = 5
    /// Chat opens with the same page of player reports as the offline answer.
    public static let collectionPageSize = 5
    private let server: Server
    private let scope: PlayGoalScope
    private let readings: ReadingState
    // The local read can return presentation cards to the app without adding a field to the MCP result.
    private struct NativePresentation {
        var cards: [AnswerCard] = []
        var text: String?
        var usedOriginal = false

        mutating func setPlayerText(_ display: String?, requested: Bool) {
            text = display
            usedOriginal = requested && display == nil
        }
    }

    private let nativeAdvice: (@Sendable (CallTool.Parameters, inout NativePresentation) async throws -> CallTool.Result)?
    /// Reads the app can show in the player's language. A failed display lookup may safely run one again.
    static let playerWordedReads: Set<String> = [
        "plan_play_session", "get_home_crop_bids", CropBagTools.sale.name, BeforeResetLookup.tool.name, "plan_neighbor_round",
        NeighborGiftRoundLookup.tool.name, NeighborGiftHistory.list.name, NeighborChatLookup.plan.name,
        NeighborChatLookup.history.name, "get_recorded_wallet", CatchAndGiveLookup.catchTool.name, ShoppingLookup.tool.name,
        CatchAndGiveLookup.outingTool.name,
        "next_collection_visit", MuseumLookup.list.name, MuseumLookup.plan.name, DecoratingLookup.tool.name,
        OutfitAndCraftLookup.outfit.name, CollectionTools.list.name, BagReviewLookup.earnings.name, RecipeLookup.tool.name,
        RecipeLookup.gathering.name, PlayGoalTools.list.name, PantryLookup.tool.name, PantryLookup.discover.name,
        "list_cooking_reports", "plan_cooking_progress", "resolve_quest_dish", "compare_neighbor_rosters",
        CatalogueLookup.events.name, CatalogueLookup.calendar.name, "find_seed_listings", "find_shop_stock",
        "get_shop_stock_changes", "get_resident_roster", "list_neighbor_visits", "get_collection_progress",
        "latest_planet_reading", NeighborLookup.tool.name, PlayPreferenceTools.read.name, "compare_planet_readings",
        ReadingReport.timeline.name, "get_reading_coverage", CatalogueLookup.guides.name, CatalogueLookup.tool.name,
        CatalogueLookup.entry.name, CatalogueLookup.matchNames.name, CatalogueLookup.news.name, CatalogueLookup.redeemCodes.name,
        FarmingLookup.compareBids.name, DailyLookup.search.name, DailyLookup.tool.name, MyWeekLookup.tool.name,
        BiggerProjectLookup.tool.name, FurnitureLookup.tool.name, AchievementLookup.tool.name, FriendVisitLookup.tool.name,
        CropGradeLookup.tool.name, MemoLookup.tool.name, "check_price_watches", MoveInLookup.plan.name,
        CatchAndGiveLookup.giftTool.name, NeighborBondLookup.tool.name, PlayGoalTools.tasks.name, NeighborRequestLookup.list.name,
        CollectionTools.listBook.name, JournalSearch.tool.name, CropBagTools.list.name, NeighborBondJournal.list.name,
        SnowfallLookup.reports.name, CropBreedingLookup.history.name, OmnidexLookup.list.name, "get_saved_web_check_in",
        "check_web_check_in_now", VoyageLookup.tool.name, FriendVisitLookup.special.name, CreatureOutingTool.tool.name,
        CreatureOutingTool.sighting.name, CreatureHomesLookup.tool.name, FoundThingLookup.tool.name, FarmingLookup.shopping.name,
        FarmingLookup.planting.name, FarmingLookup.tool.name, CropBreedingLookup.tool.name, FarmingLookup.homeBidAssessment.name,
        "get_crop_price_history", FarmingLookup.compareCrops.name, ShoppingLookup.weeks.name, CropBagTools.normalPrices.name,
        BagReviewLookup.tool.name, OutfitAndCraftLookup.crafts.name, CraftingSessionLookup.tool.name,
        GoalShoppingLookup.tool.name, CatalogueLookup.uses.name,
        NeighborLookup.birthdays.name, NeighborGiftRoundLookup.wardrobe.name, MuseumLookup.preview.name, OmnidexLookup.tool.name,
        CollectionTools.compareBook.name, CatalogueLookup.chefProgress.name, HairDyeLookup.tool.name, "get_web_check_in_calendar",
        DailyLookup.launchRewards.name, JournalOutingTool.tool.name, SnowfallLookup.keepsake.name, SnowfallLookup.invitation.name,
        JournalRecap.tool.name, ReadingReport.returning.name, CatalogueLookup.reference.name, JournalBookRequest.tool.name,
        ArborLookup.tool.name, FlowerBreedingLookup.tool.name, CatalogueLookup.vignette.name, CatalogueLookup.vignetteCandidates.name,
    ]
    /// Changes write once. Their receipt is worded from that one result and never by running them again.
    static let playerWordedChanges: Set<String> = [
        PlayGoalTools.change.name, PlayGoalTools.delete.name, PlayGoalTools.undoDelete.name,
        "save_vignette_goal", "record_cooking_report", "forget_cooking_report",
        NeighborChatLookup.record.name, NeighborChatLookup.forget.name,
        NeighborGiftHistory.record.name, NeighborGiftHistory.forget.name, NeighborLookup.plan.name,
        "update_play_preferences",
        CollectionTools.forget.name, CollectionTools.undoForget.name,
        JournalPageTools.remember.name, JournalPageTools.correct.name, JournalPageTools.forget.name, JournalPageTools.undo.name,
        BagChangeTools.change.name, BagChangeTools.undo.name,
        "change_price_watch",
        PlayGoalTools.addTask.name, PlayGoalTools.setTask.name, DailyLookup.save.name,
        NeighborRequestLookup.record.name,
        CollectionTools.catchNames.name, CollectionTools.page.name, CollectionTools.undoCatch.name,
        CollectionTools.addNames.name, CollectionTools.record.name,
        CollectionTools.recordBook.name, CollectionTools.forgetBook.name,
        MuseumLookup.record.name, MuseumLookup.forget.name,
        MoveInLookup.remember.name, MoveInLookup.save.name,
        "refresh_market", "refresh_planet_card",
        CropBagTools.change.name, CropBagTools.named.name,
        NeighborBondJournal.record.name, NeighborBondJournal.forget.name, SnowfallLookup.record.name, SnowfallLookup.forget.name,
        CropBreedingLookup.record.name, CropBreedingLookup.forget.name,
        OmnidexLookup.record.name, NeighborLookup.count.name,
        "set_neighbor_visited",
    ]

    private static let earlierKey = "planet-journal/earlier-reading"
    private static let latestKey = "planet-journal/latest-reading"
    private static let collectionKey = "planet-journal/collection"
    private static let wantedKey = "planet-journal/wanted-category"
    private static let nextOffsetKey = "planet-journal/next-offset"
    private static let outingQueryKey = "planet-journal/outing-query"
    private static let goalKey = "planet-journal/goal"
    private static let pageKey = "planet-journal/pages"
    private static let neighborPagesKey = "planet-journal/neighbor-pages"
    private static let historyPagesKey = "planet-journal/history-pages"
    private static let placeStoryKey = "planet-journal/place-story-page"
    private static let placeStoryNameKey = "planet-journal/place-story-name"
    private static let pageSaveKey = "planet-journal/saved-at"
    private static let bookKey = "planet-journal/book"
    private static let sightingKey = "planet-journal/sighting"
    private static let priceChangeKey = "planet-journal/price-change-unix"
    /// Answer cards travel beside the text as device-only metadata. A model receives the text alone.
    private static let cardKey = "planet-journal/cards"

    public struct CardRefreshResult: Sendable {
        public let receipt: String
        public let readings: [PlanetReading]?
        public let displayReceipt: String?
        public init(receipt: String, readings: [PlanetReading]? = nil, displayReceipt: String? = nil) {
            self.receipt = receipt
            self.readings = readings
            self.displayReceipt = displayReceipt
        }
    }

    /// Refresh may prepend a newer observation during a chat. Evidence refers to the exact source and time,
    /// never to an index that could now point at a different reading.
    private actor ReadingState {
        private var selected: [PlanetReading]
        init(_ selected: [PlanetReading]) { self.selected = selected }
        func snapshot() -> [PlanetReading] { selected }
        func replace(_ updated: [PlanetReading], role: PlanetReading.Role) -> Bool {
            guard !updated.isEmpty, updated.allSatisfy({ $0.role == role }) else { return false }
            let sorted = updated.sorted(by: LocalPlanetSession.newestFirst)
            if let current = selected.first, let latest = sorted.first, latest.observedAt < current.observedAt { return false }
            selected = sorted
            return true
        }
    }

    private static func newestFirst(_ a: PlanetReading, _ b: PlanetReading) -> Bool {
        a.observedAt == b.observedAt ? a.source < b.source : a.observedAt > b.observedAt
    }

    private static func readingReference(_ reading: PlanetReading) -> Value {
        .object(["source": .string(reading.source), "time": .string(String(reading.observedAt.timeIntervalSinceReferenceDate))])
    }

    private static func findReading(_ value: Value?, in readings: [PlanetReading]) -> PlanetReading? {
        guard let value, case .object(let fields) = value, case .string(let source) = fields["source"],
              case .string(let time) = fields["time"] else { return nil }
        let matches = readings.filter { $0.source == source && String($0.observedAt.timeIntervalSinceReferenceDate) == time }
        return matches.count == 1 ? matches.first : nil
    }

    private static func readingMetadata(_ report: ReadingReport, readings: [PlanetReading], includePriceChange: Bool = false) -> Metadata? {
        var fields: [String: Value] = [:]
        if let from = report.earlierIndex, readings.indices.contains(from) { fields[earlierKey] = readingReference(readings[from]) }
        if let to = report.latestIndex, readings.indices.contains(to) { fields[latestKey] = readingReference(readings[to]) }
        if let next = report.nextOffset { fields[nextOffsetKey] = .int(next) }
        if includePriceChange, let priceChange = report.nextPriceChange, let second = priceSecond(priceChange) {
            fields[priceChangeKey] = .int(second)
        }
        return fields.isEmpty ? nil : Metadata(additionalFields: fields)
    }

    private static func priceSecond(_ date: Date) -> Int? {
        Int(exactly: date.timeIntervalSince1970.rounded(.up))
    }

    private static func replyMetadata(_ category: String? = nil, wanted: CollectionNote.Category? = nil,
                                      priceChange: Date? = nil, links: [PlayGoal] = [], names: GameNames = .init(),
                                      cards: [AnswerCard] = [], nextOffset: Int? = nil) -> Metadata? {
        var fields: [String: Value] = [:]
        if let encoded = AnswerCard.encoded(cards) { fields[cardKey] = .string(encoded) }
        if let nextOffset { fields[nextOffsetKey] = .int(nextOffset) }
        func entry(_ goal: PlayGoal) -> Value {
            var saved: [String: Value] = ["id": .string(goal.id.uuidString), "title": .string(names.goal(goal)),
                                          "open": .bool(goal.isOpen)]
            switch goal.packingTarget {
            case .recipe(let slug): saved["recipe"] = .string(slug)
            case .gift(let neighbor, let item):
                saved["neighbor"] = .string(neighbor)
                saved["gift"] = .string(item)
            case nil: break
            }
            return .object(saved)
        }
        if links.count > 1 { fields[goalKey] = .array(links.map(entry)) }
        else if let goal = links.first { fields[goalKey] = entry(goal) }
        if let category { fields[collectionKey] = .string(category) }
        if let wanted { fields[wantedKey] = .string(wanted.rawValue) }
        if let priceChange, let second = priceSecond(priceChange) {
            fields[priceChangeKey] = .int(second)
        }
        return fields.isEmpty ? nil : Metadata(additionalFields: fields)
    }

    /// Saved observations behind an answer. Keep them on device, outside the model's text.
    public struct ReadingEvidence: Hashable, Sendable {
        public let earlier: PlanetReading?
        public let latest: PlanetReading
    }

    /// Produced only by a timed journal read. Replay keeps the original choices on this device.
    public struct PriceCheck: Hashable, Sendable {
        public let date: Date
        fileprivate let scope: PlayGoalScope
        fileprivate let operation: String
        fileprivate let argumentsJSON: String
    }

    /// A single saved goal identified by this journal. Its title labels the link, never the lookup.
    public struct GoalLink: Hashable, Sendable, Identifiable {
        public let id: UUID
        public let title: String
        public let scope: PlayGoalScope
        public let isOpen: Bool
        public let packingTarget: PlayGoal.PackingTarget?

        fileprivate init?(_ value: Value, scope: PlayGoalScope) {
            guard case .object(let saved) = value, case .string(let rawID) = saved["id"],
                  let id = UUID(uuidString: rawID), case .string(let title) = saved["title"] else { return nil }
            self.id = id
            self.title = title
            self.scope = scope
            let open = saved["open"] == .bool(true)
            isOpen = open
            if open, scope.role != nil, case .string(let slug) = saved["recipe"] {
                packingTarget = .recipe(slug: slug)
            } else if open, scope.role != nil, case .string(let neighbor) = saved["neighbor"],
                      case .string(let item) = saved["gift"] {
                packingTarget = .gift(neighbor: neighbor, item: item)
            } else { packingTarget = nil }
        }
    }

    /// Keep each search together, including the order in which it allocated shared gifts.
    public struct BagLink: Hashable, Sendable {
        public let scope: PlayGoalScope
        public let goals: [GoalLink]

        public var targets: [UUID: PlayGoal.PackingTarget] {
            Dictionary(uniqueKeysWithValues: goals.map { ($0.id, $0.packingTarget) }).compactMapValues { $0 }
        }
    }

    /// A recalled page, addressed within the book that owns it.
    public struct JournalPageLink: Hashable, Sendable {
        public let pageID: UUID
        public let scope: PlayGoalScope
        public let previewFirstPicture: Bool
    }

    /// Only the local operation selects a destination. Text from players and models stays text.
    public struct Reply: Hashable, Sendable {
        public let operation: String
        public let text: String
        public let collection: CollectionNote.Category?
        public let wantedCategory: CollectionNote.Category?
        public let search: CollectionSearch?
        public let nextOffset: Int?
        public let outing: CreatureOutingSelection?
        public let sighting: CreatureGuide.Sighting?
        public let priceCheck: PriceCheck?
        public var nextPriceChange: Date? { priceCheck?.date }
        public let observations: [ReadingEvidence]
        public let goal: GoalLink?
        public let matchingBag: BagLink?
        public let pageIDs: [UUID]
        public let journalPageLinks: [JournalPageLink]
        /// A recalled page that anchors an exact place in this journal.
        public let placeStoryPageID: UUID?
        /// The currently matched place name, paired with the page anchor above.
        public let placeStoryName: String?
        /// Local save receipt only. A search result or an ID in answer text cannot invite a picture.
        public let pageSavedAt: Date?
        public let book: JournalBookRequest?
        /// The looked-up answer for the app to lay out. Built by the operation, never from a model's words.
        public let cards: [AnswerCard]
        fileprivate let localizedCards: [AnswerCard]
        fileprivate let localizedText: String?

        /// The written reading displayed to the player. Tool and model consumers use text.
        public var displayText: String { localizedText ?? text }

        /// A transient version for the screen and explicit copy. Saved text uses the canonical cards.
        public var displayCards: [AnswerCard] { localizedCards.isEmpty ? cards : localizedCards }

        /// A named want may fall outside the category suggested by the Planet Card.
        public var collections: Set<CollectionNote.Category> {
            Set([collection, wantedCategory].compactMap { $0 })
        }
    }

    public struct Question: Identifiable, Sendable {
        public let id: String
        public let title: String
        public let detail: String
    }

    /// A snapshot of the operations advertised by this particular MCP connection.
    public struct Catalogue: Sendable {
        let tools: [Tool]
        fileprivate let session: LocalPlanetSession

        public var index: String {
            tools.map { "\($0.name) — \($0.description ?? $0.title ?? $0.name)" }.joined(separator: "\n")
        }

        /// The selector needs a short cue for every operation. Full descriptions travel with the selected schemas.
        public var selectionIndex: String {
            tools.map { tool in
                let cue: String
                switch tool.name {
                case "plan_achievements": cue = "Close or easy achievements tonight, named goals, next tier and points"
                case "plan_starsea_voyage": cue = "Which islet is worth visiting tonight? Star Anchor, chart, what to bring"
                case "find_what_to_catch": cue = "Missing fish together tonight, one place and time, bugs or shore catches"
                case "identify_what_i_found": cue = "What is this thing I found? Name it from color, shape or a picture, worth keeping or not"
                case "plan_earn_dough": cue = "Earn the most Dough tonight, what sells best now, spare bag, catches, gathering and cooking"
                case "review_bag_space": cue = "Full bag, what to keep or spare, what’s my rarest thing, what’s worth the most per item"
                case "plan_friend_visit": cue = "A friend is coming over, get my planet ready, or what to bring when I visit a friend"
                case "plan_bigger_project": cue = "Days off, a weekend or holiday, something bigger to work towards, split over days. What do I unlock next on my planet?"
                case "plan_my_week": cue = "A checklist for this week to tick off, what not to miss, events ending and birthdays"
                case "find_what_is_special": cue = "The most special thing about my planet, what to show someone"
                case ReadingReport.timeline.name: cue = "How did my progress change? What did my planet look like a year ago? Earlier journal pages"
                case "plan_neighbor_bonds": cue = "Whose friendship to raise first? What do I unlock from Glenn next? Bond Memos, BFF outfits and Secret Recipes"
                case "search_game_guides": cue = "Guide tips, Bond, progression, events, first days, what to spend a currency on"
                case "list_neighbor_visits": cue = "Earlier visits, visit notes and what I wrote about one Neighbor"
                case "get_greenmarket_weeks": cue = "When to sell a crop, when today’s prices change and its featured weeks"
                case "lookup_crop_grade": cue = "Is this a good price for a crop? What it is worth, and its grades"
                case "browse_shops": cue = "What a shop sells, prices, what I can afford, whether to upgrade Glenn’s stall"
                case "find_dishes_from_my_bag": cue = "What can I cook, recipes one ingredient away, one thing to get for the most dishes, what to eat before fishing, Chef Level"
                case "find_crafts_from_my_bag": cue = "What can I craft, furniture for the garden, best crafts to sell for Dough, sell materials or craft"
                case "plan_neighbor_gift_round": cue = "Who can I give something to today, even without a roster?"
                default: cue = tool.title ?? tool.description?.components(separatedBy: ". ").first ?? ""
                }
                return cue.isEmpty ? tool.name : "\(tool.name) · \(cue)"
            }.joined(separator: "\n")
        }

        /// A question must work on its first tap. Tools needing input stay in the full catalogue.
        public var questions: [Question] {
            // This check needs a named Neighbor or a saved report, so it can't answer from a tap alone.
            readQuestions(includeCatchAndGive: true) { _ in true }.filter { $0.id != SnowfallLookup.invitation.name && $0.id != JournalRecap.tool.name }
        }

        /// Offer a compact typed read only when the reply adapter can pass its full argument set.
        public var typedReadQuestions: [Question] {
            // These are the wire keys accepted by the typed reply overload below.
            let replyArguments: Set<String> = [
                "query", "goal_id", "market_id", "available_minutes", "collection_focus", "lowest_favor_first",
                "since", "source", "offset", "target_dough", "home_only", "skip_buyer_codes", "crop_units",
                "keep", "reserve_visit", "reserve_goal_ids", "skip_goal_ids", "visit_estimates", "first_goal_id", "harvest",
                "include_weeks",
            ]
            return readQuestions { schema in
                guard schema["additionalProperties"] == .bool(false) else { return false }
                guard let properties = schema["properties"] else { return true }
                guard case .object(let fields) = properties else { return false }
                return replyArguments.isSuperset(of: fields.keys)
            }
        }

        /// These have a useful local answer even if optional public reference is unavailable.
        private static let localUntilAsked: Set<String> = ["plan_play_session", "get_home_crop_bids", CropBagTools.sale.name,
                                                         ReadingReport.returning.name, "get_recorded_wallet", GoalShoppingLookup.tool.name]

        private func readQuestions(includeCatchAndGive: Bool = false, accepting accept: ([String: Value]) -> Bool) -> [Question] {
            tools.filter { tool in
                let publicQuestion = includeCatchAndGive && tool.name == CatchAndGiveLookup.outingTool.name
                guard tool.annotations.readOnlyHint == true,
                      tool.annotations.openWorldHint == false || Self.localUntilAsked.contains(tool.name) || publicQuestion,
                      case .object(let schema) = tool.inputSchema, accept(schema) else { return false }
                if case .array(let required) = schema["required"] { return required.isEmpty }
                return true
            }
                .map { Question(id: $0.name, title: $0.title ?? $0.name, detail: $0.description ?? "") }
        }

        public func contains(_ id: String) -> Bool { tools.contains { $0.name == id } }

        /// A failed response can be replayed by the player only when no change may have started.
        public func isReadOnly(_ id: String) -> Bool {
            tools.first(where: { $0.name == id })?.annotations.readOnlyHint == true
        }

        /// Re-evaluate the open display and current plan without another model call.
        public func recheck(_ check: PriceCheck) async throws -> Reply {
            guard session.scope == check.scope,
                  tools.contains(where: { $0.name == check.operation && $0.annotations.readOnlyHint == true }) else {
                throw MCPError.invalidParams("Reopen the original plan to check these prices.")
            }
            return try await reply(check.operation, argumentsJSON: check.argumentsJSON)
        }

        /// Omit operations already described by native tools for this request. Discovery still sees every schema.
        public func schemas(for ids: [String], excluding native: Set<String> = [], brief: Bool = false) throws -> String {
            let selected = Set(ids).subtracting(native)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return try tools.filter { selected.contains($0.name) }.map { tool in
                let schema = brief ? "Arguments, * is required: " + ArgumentOutline.text(tool.inputSchema)
                    : String(decoding: try encoder.encode(tool.inputSchema), as: UTF8.self)
                return "\(tool.name): \(tool.description ?? "")\n\(schema)"
            }.joined(separator: "\n")
        }

        /// Execute a newly discovered operation on the same planet that advertised it.
        public func perform(_ id: String, argumentsJSON: String) async throws -> String {
            try await reply(id, argumentsJSON: argumentsJSON).text
        }

        /// Preserve the navigation hint when chat discovers an operation during the turn.
        public func reply(_ id: String, argumentsJSON: String) async throws -> Reply {
            guard contains(id) else {
                throw MCPError.invalidParams("This operation is unavailable in the open plan.")
            }
            let arguments = try JSONDecoder().decode([String: Value].self, from: Data(argumentsJSON.utf8))
            try Task.checkCancellation()
            return try await session.callForReply(id, arguments: arguments)
        }
    }

    public func catalogue() async throws -> Catalogue {
        let result = try await client.listTools()
        return Catalogue(tools: result.tools, session: self)
    }

    /// Discover the operations offered by this session through MCP.
    public func questions() async throws -> [Question] {
        let copy = AdviceLanguage.player
        // Every visit can start with this one, so it leads the list.
        let listed = try await catalogue().questions
        return (listed.filter { $0.id == "plan_play_session" } + listed.filter { $0.id != "plan_play_session" }).map {
            if $0.id == "get_recorded_wallet" {
                return Question(id: $0.id, title: copy.tools("When could I afford the next house?"), detail: $0.detail)
            }
            let title = $0.title == $0.id ? "Journal question" : $0.title
            return Question(id: $0.id, title: copy.tools(title), detail: $0.detail)
        }
    }

    /// Read the text answer for one of this journal's local operations.
    public func answer(_ name: String, availableMinutes: Int? = nil, collectionFocus: String? = nil,
                       cropUnits: Int? = nil, harvest: [HarvestStack]? = nil, targetDough: Int? = nil,
                       keep: [String: Int]? = nil,
                       reserveVisit: Bool? = nil, since: String? = nil, source: String? = nil,
                       skipGoalIDs: [String]? = nil, visitEstimates: [String: Int]? = nil,
                       firstGoalID: String? = nil, reserveGoalIDs: [String]? = nil) async throws -> String {
        try await reply(name, availableMinutes: availableMinutes, collectionFocus: collectionFocus,
                        cropUnits: cropUnits, harvest: harvest, targetDough: targetDough, keep: keep,
                        reserveVisit: reserveVisit, since: since, source: source, skipGoalIDs: skipGoalIDs,
                        visitEstimates: visitEstimates, firstGoalID: firstGoalID, reserveGoalIDs: reserveGoalIDs).text
    }

    /// Read a journal answer and its optional guide shortcut from the same observation.
    public func reply(_ name: String, availableMinutes: Int? = nil, collectionFocus: String? = nil,
                      cropUnits: Int? = nil, harvest: [HarvestStack]? = nil, targetDough: Int? = nil,
                      keep: [String: Int]? = nil,
                      reserveVisit: Bool? = nil, since: String? = nil, source: String? = nil,
                      skipGoalIDs: [String]? = nil, visitEstimates: [String: Int]? = nil,
                      firstGoalID: String? = nil, reserveGoalIDs: [String]? = nil,
                      goalQuery: String? = nil, goalID: String? = nil, marketID: String? = nil,
                      travel: SaleTravel = .init(), lowestFavorFirst: Bool? = nil,
                      reportOffset: Int? = nil, prioritizeReward: Bool? = nil, includeWeeks: Bool? = nil,
                      rewardLanguage: String? = nil) async throws -> Reply {
        var arguments: [String: Value] = [:]
        arguments["query"] = goalQuery.map(Value.string)
        arguments["goal_id"] = goalID.map(Value.string)
        arguments["market_id"] = marketID.map(Value.string)
        arguments["available_minutes"] = availableMinutes.map(Value.int)
        arguments["collection_focus"] = collectionFocus.map(Value.string)
        arguments["lowest_favor_first"] = lowestFavorFirst.map(Value.bool)
        arguments["prioritize_reward"] = prioritizeReward.map(Value.bool)
        if name == "plan_play_session" { arguments["language"] = rewardLanguage.map(Value.string) }
        if includeWeeks == true, harvest != nil || name == CropBagTools.sale.name { arguments["include_weeks"] = .bool(true) }
        arguments["since"] = since.map(Value.string)
        arguments["source"] = source.map(Value.string)
        arguments["offset"] = reportOffset.map(Value.int)
        arguments["target_dough"] = targetDough.map(Value.int)
        if travel.homeOnly { arguments["home_only"] = .bool(true) }
        if !travel.skipped.isEmpty { arguments["skip_buyer_codes"] = .array(travel.skipped.sorted().map(Value.string)) }
        arguments["crop_units"] = cropUnits.map(Value.int)
        arguments["keep"] = keep.map { .object($0.mapValues(Value.int)) }
        arguments["reserve_visit"] = reserveVisit.map(Value.bool)
        arguments["reserve_goal_ids"] = reserveGoalIDs.map { .array($0.map(Value.string)) }
        arguments["skip_goal_ids"] = skipGoalIDs.map { .array($0.map(Value.string)) }
        arguments["visit_estimates"] = visitEstimates.map { .object($0.mapValues(Value.int)) }
        arguments["first_goal_id"] = firstGoalID.map(Value.string)
        arguments["harvest"] = harvest.map { stacks in
            .array(stacks.map { .object(["crop": .string($0.crop), "quantity": .int($0.quantity)]) })
        }
        return try await callForReply(name, arguments: arguments)
    }

    /// Older comparisons keep the source and date selection of the open answer.
    public func progressTimeline(source: String? = nil, since: Date? = nil, offset: Int = 0) async throws -> Reply {
        var arguments: [String: Value] = ["offset": .int(offset)]
        arguments["source"] = source.map(Value.string)
        arguments["since"] = since.map { .string($0.ISO8601Format()) }
        return try await callForReply(ReadingReport.timeline.name, arguments: arguments)
    }

    /// Search this device's dated shop displays without asking a model.
    public func findShopStock(query: String) async throws -> Reply {
        let phrase = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await callForReply("find_shop_stock", arguments: phrase.isEmpty ? [:] : ["query": .string(phrase)])
    }

    /// Read current notes for the selected planet, even when the search started on the journal home screen.
    public func collectionReports(matching search: CollectionSearch, offset: Int = 0) async throws -> Reply {
        try await collectionReports(query: search.query, state: search.state, category: search.category,
                                    after: search.after, offset: offset, limit: Self.collectionPageSize)
    }

    /// Search this planet's latest reports before slicing the result for the offline answer.
    public func collectionReports(query: String, state: CollectionNote.State?, category: CollectionNote.Category?,
                                  after: Date?, offset: Int, limit: Int) async throws -> Reply {
        var args: [String: Value] = ["offset": .int(offset), "limit": .int(limit)]
        let phrase = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !phrase.isEmpty { args["query"] = .string(phrase) }
        args["state"] = state.map { .string($0.rawValue) }
        args["category"] = category.map { .string($0.rawValue) }
        args["since"] = after.map { .string($0.ISO8601Format()) }
        return try await callForReply(CollectionTools.list.name, arguments: args)
    }

    /// Apply a deliberate player request through MCP and return the persisted goal.
    public func changeGoal(action: String, title: String, id: String? = nil, priority: Int? = nil,
                           minutes: Int? = nil, recipeSlug: String? = nil, note: String? = nil,
                           bookmark: String? = nil, crafts: Int? = nil) async throws -> String {
        try await changeGoalReply(action: action, title: title, id: id, priority: priority, minutes: minutes,
                                  recipeSlug: recipeSlug, note: note, bookmark: bookmark, crafts: crafts).text
    }

    /// Retain the saved destination for the on-device conversation.
    public func changeGoalReply(action: String, title: String, id: String? = nil, priority: Int? = nil,
                                minutes: Int? = nil, recipeSlug: String? = nil, note: String? = nil,
                                bookmark: String? = nil, sightingJSON: String? = nil, discoveryName: String? = nil,
                                storyKind: String? = nil, crafts: Int? = nil) async throws -> Reply {
        var arguments: [String: Value] = ["action": .string(action), "title": .string(title)]
        arguments["crafts"] = crafts.map(Value.int)
        arguments["goal_id"] = id.map(Value.string)
        arguments["priority"] = priority.map(Value.int)
        arguments["estimated_minutes"] = minutes.map(Value.int)
        arguments["recipe_slug"] = recipeSlug.map(Value.string)
        arguments["note"] = note.map(Value.string)
        arguments["bookmark"] = bookmark.map(Value.string)
        arguments["discovery_name"] = discoveryName.map(Value.string)
        arguments["story_kind"] = storyKind.map(Value.string)
        if let sightingJSON {
            arguments["sighting"] = try JSONDecoder().decode(Value.self, from: Data(sightingJSON.utf8))
        }
        return try await callForReply(PlayGoalTools.change.name, arguments: arguments)
    }

    public func lookupCropGrade(_ query: String) async throws -> String {
        try await call(CropGradeLookup.tool.name, arguments: ["query": .string(query)])
    }

    public func lookupNeighbor(query: String? = nil, slug: String? = nil, candidateIDs: [String]? = nil,
                               giftGiven: String? = nil, giftReaction: String? = nil) async throws -> String {
        var arguments: [String: Value] = [:]
        arguments["query"] = query.map(Value.string)
        arguments["slug"] = slug.map(Value.string)
        arguments["candidate_ids"] = candidateIDs.map { .array($0.map(Value.string)) }
        arguments["gift_given"] = giftGiven.map(Value.string)
        arguments["gift_reaction"] = giftReaction.map(Value.string)
        return try await call(NeighborLookup.tool.name, arguments: arguments)
    }

    public func planGiftVisit(neighborSlug: String, giftID: String) async throws -> String {
        try await giftVisitReply(neighborSlug: neighborSlug, giftID: giftID).text
    }

    /// Show the exact visit saved by the local operation, even when it reused an existing goal.
    public func giftVisitReply(neighborSlug: String, giftID: String) async throws -> Reply {
        try await callForReply(NeighborLookup.plan.name, arguments: ["slug": .string(neighborSlug), "gift_id": .string(giftID)])
    }

    public func setNeighborVisited(_ name: String, visited: Bool, note: String? = nil,
                                   visitedOn: String? = nil, visitedAt: String? = nil) async throws -> String {
        var arguments: [String: Value] = ["name": .string(name), "visited": .bool(visited)]
        arguments["note"] = note.map(Value.string)
        arguments["visited_on"] = visitedOn.map(Value.string)
        arguments["visited_at"] = visitedAt.map(Value.string)
        return try await call("set_neighbor_visited", arguments: arguments)
    }

    /// Record a player report in one operation. Recipe and gift counts use their own single-goal path.
    public func changeBag(action: String, itemID: String, name: String? = nil, quantity: Int? = nil,
                          recipeGoalID: String? = nil, additionalCounts: [(String, String?, Int)] = []) async throws -> String {
        var args: [String: Value] = ["action": .string(action), "item_id": .string(itemID)]
        args["quantity"] = quantity.map(Value.int)
        args["name"] = name.map(Value.string)
        args["recipe_goal_id"] = recipeGoalID.map(Value.string)
        if !additionalCounts.isEmpty {
            args["additional_counts"] = .array(additionalCounts.map { key, label, units in
                var row: [String: Value] = ["item_id": .string(key), "quantity": .int(units)]
                row["name"] = label.map(Value.string)
                return .object(row)
            })
        }
        return try await call(CropBagTools.change.name, arguments: args)
    }

    private func call(_ name: String, arguments: [String: Value]?) async throws -> String {
        try await callForReply(name, arguments: arguments).text
    }

    func callForReply(_ name: String, arguments: [String: Value]?) async throws -> Reply {
        var presentation = NativePresentation()
        let result: CallTool.Result
        if let nativeAdvice, Self.playerWordedReads.contains(name) || Self.playerWordedChanges.contains(name) {
            result = try await nativeAdvice(.init(name: name, arguments: arguments), &presentation)
        } else {
            let reply = try await client.callTool(name: name, arguments: arguments)
            result = .init(content: reply.content, isError: reply.isError)
        }
        guard result.isError != true else { throw MCPError.internalError("The planet operation failed.") }
        var lines: [String] = []
        var collection: CollectionNote.Category?
        var wantedCategory: CollectionNote.Category?
        let search = name == CollectionTools.list.name ? try CollectionTools.selection(arguments ?? [:]).search : nil
        var nextOffset: Int?
        var outing: CreatureOutingSelection?
        var nextPriceChange: Date?
        var goal: GoalLink?
        var matchingBag: BagLink?
        var pageIDs: [UUID] = []
        var journalPageLinks: [JournalPageLink] = []
        var placeStoryPageID: UUID?
        var placeStoryName: String?
        var pageSavedAt: Date?
        var book: JournalBookRequest?
        var savedSighting: CreatureGuide.Sighting?
        var observations: [ReadingEvidence] = []
        var cards: [AnswerCard] = []
        let snapshot = await readings.snapshot()
        if name == CreatureOutingTool.tool.name {
            outing = try CreatureOutingTool.selection(arguments ?? [:], role: scope.role, readings: snapshot)
        }
        for case .text(let text, _, let metadata) in result.content {
            lines.append(text)
            if case .string(let encoded) = metadata?[Self.cardKey] { cards += AnswerCard.decoded(encoded) }
            if name == JournalBookRequest.tool.name, case .string(let proposal) = metadata?[Self.bookKey] {
                book = try JSONDecoder().decode(JournalBookRequest.self, from: Data(proposal.utf8))
            }
            if name == JournalPageTools.remember.name, case .string(let stamp) = metadata?[Self.pageSaveKey],
               let seconds = Double(stamp) {
                pageSavedAt = Date(timeIntervalSinceReferenceDate: seconds)
            }
            if case .array(let ids) = metadata?[Self.pageKey] {
                for case .string(let value) in ids {
                    if let id = UUID(uuidString: value) { pageIDs.append(id) }
                }
            }
            let pageLinksKey: String? = switch name {
            case "list_neighbor_visits": Self.neighborPagesKey
            case ReadingReport.timeline.name: Self.historyPagesKey
            default: nil
            }
            if let pageLinksKey, case .array(let rows) = metadata?[pageLinksKey] {
                journalPageLinks = rows.compactMap { row in
                    guard case .object(let fields) = row, case .string(let raw) = fields["id"],
                          let id = UUID(uuidString: raw), case .bool(let personal) = fields["personal"] else { return nil }
                    return JournalPageLink(pageID: id, scope: personal ? .personal : scope,
                                           previewFirstPicture: fields["preview_picture"] == .bool(true))
                }
            }
            if name == JournalSearch.tool.name, case .string(let value) = metadata?[Self.placeStoryKey] {
                placeStoryPageID = UUID(uuidString: value)
            }
            if name == JournalSearch.tool.name, case .string(let value) = metadata?[Self.placeStoryNameKey] {
                placeStoryName = value
            }
            if case .string(let value) = metadata?[Self.sightingKey] {
                savedSighting = try JSONDecoder().decode(CreatureGuide.Sighting.self, from: Data(value.utf8))
            }
            if let value = metadata?[Self.goalKey] {
                if case .array(let entries) = value {
                    let links = entries.compactMap { GoalLink($0, scope: scope) }
                    // Dropping one goal could turn a shortage into a misleading all-clear.
                    if links.count == entries.count, links.count > 1, Set(links.map(\.id)).count == links.count,
                       links.allSatisfy({ $0.packingTarget != nil }) {
                        matchingBag = BagLink(scope: scope, goals: links)
                    }
                } else {
                    goal = GoalLink(value, scope: scope)
                }
            }
            if case .string(let category) = metadata?[Self.collectionKey] {
                collection = CollectionNote.Category(rawValue: category)
            }
            if case .string(let category) = metadata?[Self.wantedKey] {
                wantedCategory = CollectionNote.Category(rawValue: category)
            }
            if case .int(let next) = metadata?[Self.nextOffsetKey] { nextOffset = next }
            if case .int(let second) = metadata?[Self.priceChangeKey] {
                nextPriceChange = Date(timeIntervalSince1970: TimeInterval(second))
            }
            if ["get_reading_coverage", "latest_planet_reading", "refresh_planet_card"].contains(name),
               let latest = Self.findReading(metadata?[Self.latestKey], in: snapshot) {
                observations.append(ReadingEvidence(earlier: nil, latest: latest))
            }
            if ["compare_planet_readings", ReadingReport.timeline.name, ReadingReport.returning.name].contains(name),
               let earlier = Self.findReading(metadata?[Self.earlierKey], in: snapshot),
               let latest = Self.findReading(metadata?[Self.latestKey], in: snapshot) {
                observations.append(ReadingEvidence(earlier: earlier, latest: latest))
            }
            if case .string(let query) = metadata?[Self.outingQueryKey] {
                outing = CreatureOutingSelection(query: query, conditions: .init())
            }
        }
        let sighting = name == CreatureOutingTool.sighting.name ? try CreatureOutingTool.clues(arguments ?? [:]) : savedSighting
        let check = try nextPriceChange.map { date in
            var inputs = arguments ?? [:]
            // Reprice without repeating optional public gathering or calendar lookups.
            if name == RecipeLookup.tool.name { inputs.removeValue(forKey: "find_stops") }
            inputs.removeValue(forKey: "include_weeks")
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return PriceCheck(date: date, scope: scope, operation: name,
                              argumentsJSON: String(decoding: try encoder.encode(inputs), as: UTF8.self))
        }
        let text = lines.joined(separator: "\n")
        let shown = presentation.usedOriginal
            ? AdviceLanguage.player.tools("This answer is available in its original wording.") + "\n\n" + text
            : presentation.text
        return Reply(operation: name, text: text, collection: collection,
                     wantedCategory: wantedCategory, search: search, nextOffset: nextOffset,
                     outing: outing, sighting: sighting, priceCheck: check, observations: observations,
                     goal: goal, matchingBag: matchingBag, pageIDs: pageIDs, journalPageLinks: journalPageLinks,
                     placeStoryPageID: placeStoryPageID, placeStoryName: placeStoryName,
                     pageSavedAt: pageSavedAt, book: book, cards: cards,
                     localizedCards: presentation.cards, localizedText: shown)
    }

    public static func open(for role: PlanetReading.Role, readings: [PlanetReading],
                            goals: PlayGoalJournal = PlayGoalJournal(), journalID: UUID = UUID(), recipes: RecipeGuide = .shared) async throws -> Self {
        try await open(in: .init(journalID: journalID, role: role), readings: readings, goals: goals, recipes: recipes)
    }

    static let visitMinutesSchema: Value = [
        "type": "integer", "minimum": 1, "maximum": 1440,
        "description": "Time available for this visit. Omit to use the saved budget."
    ]

    static let firstGoalSchema: Value = [
        "type": "string", "format": "uuid",
        "description": "Open ID from list_play_goals to try first this visit. Skips and available minutes still apply."
    ]

    static func firstGoal(_ value: Value?, in plan: PlayGoals) throws -> UUID? {
        guard let value else { return nil }
        guard case .string(let key) = value, let id = UUID(uuidString: key),
              plan.goals.contains(where: { $0.id == id && $0.isOpen }) else {
            throw MCPError.invalidParams("Choose an open first goal from list_play_goals.")
        }
        return id
    }

    static let skippedGoalsSchema: Value = [
        "type": "array", "items": ["type": "string", "format": "uuid"],
        "description": "Open IDs from list_play_goals to omit from this visit and its automatic packing. Leaves the journal unchanged."
    ]

    static let visitEstimatesSchema: Value = [
        "type": "object", "additionalProperties": ["type": "integer", "minimum": 1, "maximum": 1440],
        "description": "Minutes per open goal ID from list_play_goals, only for this calculation. Use player estimates."
    ]

    static func visitPlan(_ plan: PlayGoals, estimates: Value?) throws -> PlayGoals {
        guard let estimates else { return plan }
        guard case .object(let values) = estimates else {
            throw MCPError.invalidParams("Supply minutes by open goal ID.")
        }
        let open = Set(plan.goals.filter { $0.isOpen }.map(\.id))
        var durations: [UUID: Int] = [:]
        for (key, value) in values {
            guard let id = UUID(uuidString: key), open.contains(id), durations[id] == nil,
                  case .int(let count) = value, (1...1440).contains(count) else {
                throw MCPError.invalidParams("Use each open goal ID once with an estimate of 1 to 1440 minutes.")
            }
            durations[id] = count
        }
        return plan.forVisit(estimates: durations)
    }

    static func openGoalIDs(_ value: Value?, in plan: PlayGoals) throws -> Set<UUID> {
        guard let value else { return [] }
        guard case .array(let values) = value else { throw MCPError.invalidParams("Supply a list of goal IDs.") }
        let open = Set(plan.goals.filter { $0.isOpen }.map(\.id))
        return try Set(values.map { value -> UUID in
            guard case .string(let text) = value, let id = UUID(uuidString: text), open.contains(id) else {
                throw MCPError.invalidParams("Use open goal IDs from list_play_goals for this visit.")
            }
            return id
        })
    }

    static func doughTarget(_ value: Value?) throws -> Int? {
        guard let value else { return nil }
        guard case .int(let amount) = value, amount > 0 else {
            throw MCPError.invalidParams("Give a positive whole Dough target.")
        }
        return amount
    }

    static func visitMinutes(_ value: Value?) throws -> Int? {
        guard let value else { return nil }
        guard case .int(let count) = value, (1...1440).contains(count) else {
            throw MCPError.invalidParams("Available minutes must be a whole number from 1 to 1440.")
        }
        return count
    }

    /// A personal plan can be opened before a player has connected or imported a planet.
    /// A shop journal supplies the latest saved display to each market operation during chat.
    /// Progress history can read its older pages without opening the full journal tool catalogue.
    public static func open(in scope: PlayGoalScope, readings: [PlanetReading], goals: PlayGoalJournal, recipes: RecipeGuide = .shared,
                            homeShop: HomeShopReading? = nil, neighbors: NeighborGuide = .shared,
                            gradeReader: CatalogueReader = .shared, samplePrices: Bool = false, deviceMoveIn: Bool = true,
                            checkIn: WebCheckInJournal? = nil, memories: MemoryBook? = nil,
                            pageWriter: MemoryBook? = nil, historyMemories: MemoryBook? = nil,
                            shopJournal: HomeShopJournal? = nil,
                            priceNoticeSettings: (@Sendable () async -> PriceNoticeSettings)? = nil,
                            marketRefresh: (@Sendable () async -> String)? = nil,
                            cardRefresh: (@Sendable () async -> CardRefreshResult)? = nil,
                            checkInRefresh: (@Sendable () async -> (text: String, display: String))? = nil,
                            resetAdviceLanguage: AdviceLanguage = .tool, displayAdviceCards: Bool = false,
                            catchServer: (@Sendable () -> BeforeResetGuide.Server?)? = nil) async throws -> Self {
        try await connect(in: scope, readings: readings, goals: goals, recipes: recipes, homeShop: homeShop,
                          neighbors: neighbors, gradeReader: gradeReader, samplePrices: samplePrices, guidesOnly: false,
                          deviceMoveIn: deviceMoveIn && !samplePrices,
                          checkIn: scope == .personal && !samplePrices ? checkIn : nil,
                          memories: samplePrices ? nil : memories, pageWriter: samplePrices ? nil : pageWriter,
                          historyMemories: samplePrices ? nil : (historyMemories ?? memories),
                          shopJournal: samplePrices ? nil : shopJournal,
                          priceNoticeSettings: samplePrices ? nil : priceNoticeSettings,
                          marketRefresh: samplePrices ? nil : marketRefresh, cardRefresh: samplePrices ? nil : cardRefresh,
                          checkInRefresh: scope == .personal && !samplePrices && checkIn != nil ? checkInRefresh : nil,
                          resetAdviceLanguage: resetAdviceLanguage, displayAdviceCards: displayAdviceCards, catchServer: catchServer)
    }

    /// Public lookups use an empty in-memory plan, without a handle to any saved journal or shop.
    public static func openGuides(gradeReader: CatalogueReader = .shared, recipes: RecipeGuide = .shared, webSession: URLSession = .shared,
                                  displayAdviceCards: Bool = false,
                                  catchServer: (@Sendable () -> BeforeResetGuide.Server?)? = nil) async throws -> Self {
        try await connect(in: .personal, readings: [], goals: PlayGoalJournal(), recipes: recipes, homeShop: nil,
                          neighbors: .shared, gradeReader: gradeReader, samplePrices: false, guidesOnly: true,
                          webSession: webSession, displayAdviceCards: displayAdviceCards, catchServer: catchServer)
    }

    private static func connect(in scope: PlayGoalScope, readings: [PlanetReading], goals: PlayGoalJournal, recipes: RecipeGuide,
                                homeShop: HomeShopReading?, neighbors: NeighborGuide, gradeReader: CatalogueReader,
                                samplePrices: Bool, guidesOnly: Bool, deviceMoveIn: Bool = false, webSession: URLSession = .shared,
                                checkIn: WebCheckInJournal? = nil, memories: MemoryBook? = nil,
                                pageWriter: MemoryBook? = nil, historyMemories: MemoryBook? = nil,
                                shopJournal: HomeShopJournal? = nil,
                                priceNoticeSettings: (@Sendable () async -> PriceNoticeSettings)? = nil,
                                marketRefresh: (@Sendable () async -> String)? = nil,
                                cardRefresh: (@Sendable () async -> CardRefreshResult)? = nil,
                                checkInRefresh: (@Sendable () async -> (text: String, display: String))? = nil,
                                resetAdviceLanguage: AdviceLanguage = .tool, displayAdviceCards: Bool = false,
                                catchServer: (@Sendable () -> BeforeResetGuide.Server?)? = nil) async throws -> Self {
        let useDisplayCards = displayAdviceCards
        let readingState = ReadingState(readings.filter { $0.role == scope.role }.sorted(by: Self.newestFirst))
        let pageReceipts = JournalPageReceipts()
        let server = Server(name: "Petit Planet", version: "0.1", capabilities: .init(tools: .init()))
        let schema: Value = ["type": "object", "properties": .object([:]), "additionalProperties": false]
        var planProperties: [String: Value] = ["language": CatalogueLanguage.schema, "available_minutes": visitMinutesSchema, "skip_goal_ids": skippedGoalsSchema,
                              "visit_estimates": visitEstimatesSchema, "first_goal_id": firstGoalSchema,
                              "prioritize_reward": ["type": "boolean",
                                  "description": "Put the closest known Omnidex reward first for this visit. Omit to use the plan’s saved choice."],
                              "subgroup_counts": OmnidexLookup.subgroupCounts]
        if scope.role != nil {
            planProperties["reserve_goal_ids"] = CropBagTools.reservedGoals
            planProperties["lowest_favor_first"] = ["type": "boolean",
                "description": "Suggest a spare Neighbor visit by lowest recorded favor, unknown levels last. Keep scheduled goals in order."]
            planProperties["collection_focus"] = ["type": "string", "enum": ["nearest_finish", "least_complete"],
                "description": "Override the usual collection focus for this visit."]
        }
        let planSchema: Value = ["type": "object", "additionalProperties": false, "properties": .object(planProperties)]
        let planTool =
            Tool(name: "plan_play_session", title: "What should I do next?",
                 description: "Fit the current plan’s open goals into the available minutes. A planet can add collection advice and say what to do with its counted bag. Use available_minutes for a one-time budget. Includes the time to fit each extra goal. Set prioritize_reward for a nearly complete Omnidex reward. One-visit subgroup_counts imply it.",
                 inputSchema: planSchema, annotations: .init(readOnlyHint: true, openWorldHint: true))
        let planetTools = NeighborChatLookup.tools + [NeighborRequestLookup.list, NeighborRequestLookup.record,
            Tool(name: "get_recorded_wallet", title: "How much Dough did I count?",
                 description: "Read this planet’s dated Dough history and net change after spending. For ‘When could I afford the next house?’ or ‘Wann kann ich mir das nächste Haus leisten?’, give each larger house’s listed cost, Home Rating and date at the saved pace. For another target give its full cost as target_dough.",
                 inputSchema: ["type": "object", "additionalProperties": false, "properties": [
                    "language": CatalogueLanguage.schema, "target_dough": ["type": "integer", "minimum": 0]]],
                 annotations: .init(readOnlyHint: true, openWorldHint: true)),
            CollectionTools.catchNames, CollectionTools.page, CollectionTools.undoCatch,
            OmnidexLookup.record, OmnidexLookup.list, CollectionTools.list, CollectionTools.record, CollectionTools.addNames, CollectionTools.listBook,
            CollectionTools.recordBook, CollectionTools.compareBook, CollectionTools.forgetBook, CollectionTools.forget,
            CollectionTools.undoForget, CreatureOutingTool.tool,
            MuseumLookup.list, MuseumLookup.preview, MuseumLookup.record, MuseumLookup.forget, MuseumLookup.plan,
            NeighborLookup.birthdays, NeighborLookup.fromBag, NeighborLookup.count, RecipeLookup.gathering, CraftingSessionLookup.tool,
            NeighborGiftHistory.record, NeighborGiftHistory.list, NeighborGiftHistory.forget, NeighborGiftRoundLookup.tool,
            Tool(name: "plan_neighbor_round", title: "Who should I visit next?",
                 description: "Order listed Neighbors by recorded visits, or set lowest_favor_first for low Card levels first. For a gift task, give gifted_since with an offset to check actual gift reports since the round started. Visit marks do not confirm gifts.",
                 inputSchema: ["type": "object", "additionalProperties": false,
                               "properties": ["lowest_favor_first": ["type": "boolean"],
                                              "gifted_since": ["type": "string"]]],
                 annotations: .init(readOnlyHint: true, openWorldHint: false)),
            Tool(name: "set_neighbor_visited", title: "Record or undo a Neighbor visit",
                 description: "Record or correct a Neighbor visit. For a dated report, accept the player’s name even without a current roster. Use visited_on for yesterday or a local date YYYY-MM-DD when the time is unknown, or visited_at for an exact time with offset. Omit both for today. With visited true, note keeps the player’s words. Omit it to keep the note or use empty text to clear it. Undoing the visit removes its note. This records neither a gift nor an in-game action.",
                 inputSchema: ["type": "object", "additionalProperties": false, "required": ["name", "visited"],
                               "properties": ["name": ["type": "string"], "visited": ["type": "boolean"],
                                              "visited_on": ["type": "string", "description": "yesterday or YYYY-MM-DD in the device time zone"],
                                              "visited_at": ["type": "string", "format": "date-time"],
                                              "note": ["type": "string", "maxLength": .int(ReportedVisit.noteLimit)]]],
                 annotations: .init(readOnlyHint: false, idempotentHint: true, openWorldHint: false)),
            Tool(name: "list_neighbor_visits", title: "What did I note on my visits?",
                 description: "Read this planet's reported Neighbor visits and notes, optionally for one name. A named search on the first page also counts and previews journal pages that mention them when local recall is available. Follow next offset for more visits. Visits are player reports, not game history.",
                 inputSchema: ["type": "object", "additionalProperties": false,
                               "properties": ["name": ["type": "string", "minLength": 1],
                                              "offset": ["type": "integer", "minimum": 0]]],
                 annotations: .init(readOnlyHint: true, openWorldHint: false)),
            Tool(name: "get_resident_roster", title: "Which Neighbors were listed?",
                 description: "Read resident names and reported favor levels from this planet's latest saved roster, with source, date and unnamed entries. Missing levels are unknown. Current presence may have changed.",
                 inputSchema: schema, annotations: .init(readOnlyHint: true, openWorldHint: false)),
            Tool(name: "compare_neighbor_rosters", title: "Who changed on my resident list?",
                 description: "Compare names and changes in favor levels reported on both dated rosters. Supply since to compare with the last roster saved at or before that time.",
                 inputSchema: ["type": "object", "additionalProperties": false,
                               "properties": ["since": ["type": "string", "format": "date-time"]]],
                 annotations: .init(readOnlyHint: true, openWorldHint: false)),
            Tool(name: "next_collection_visit", title: "Which collection should I visit?",
                 description: "Suggest an unfinished Omnidex category using this planet’s usual collection focus and saved progress.",
                 inputSchema: schema, annotations: .init(readOnlyHint: true, openWorldHint: false)),
            Tool(name: "get_collection_progress", title: "How is my Omnidex coming along?",
                 description: "Read the dated categories for this planet and separate player reports. For named discoveries by kind, use list_omnidex_counts.",
                 inputSchema: schema, annotations: .init(readOnlyHint: true, openWorldHint: false)),
            Tool(name: "compare_planet_readings", title: "What changed on my planet?",
                 description: "Compare the latest two readings or use the last reading at or before since as a baseline. Compare the separate record-card Omnidex progress labels when reported. Supply an exact source to compare like with like and find unfinished collections with unchanged counts.",
                 inputSchema: ["type": "object", "additionalProperties": false,
                               "properties": ["since": ["type": "string", "format": "date-time"], "source": ["type": "string"]]],
                 annotations: .init(readOnlyHint: true, openWorldHint: false)),
            ReadingReport.timeline,
            Tool(name: "get_reading_coverage", title: "How fresh are my planet readings?",
                 description: "See which sections are available for this planet and the latest saved source and date for each. Includes device-wide Starmigo dates and deadlines when a shop is available. Does not check sign-in or refresh the game.",
                 inputSchema: schema, annotations: .init(readOnlyHint: true, openWorldHint: false)),
            Tool(name: "latest_planet_reading", title: "What’s in my latest planet reading?",
                 description: "Read the latest saved profile, planet and galaxy names when available, resident and Omnidex counters with their source and date. Includes registration, last login and status at observation when reported. Never infer current presence.",
                 inputSchema: schema, annotations: .init(readOnlyHint: true, openWorldHint: false))
        ] + CookingLookup.tools
        let calendar = Tool(name: "get_web_check_in_calendar", title: "What are this month’s web rewards?",
            description: "Read HoYoLAB’s public web check-in sequence. Use reward for an item by English name and days_claimed for a player-supplied count. Cannot claim rewards." +
                (checkIn == nil ? "" : " Without an explicit count, estimate from the device’s last reviewed account reading if the month matches."),
            inputSchema: ["type": "object", "additionalProperties": false, "properties": [
                "reward": ["type": "string", "minLength": 1],
                "days_claimed": ["type": "integer", "minimum": 0]]],
            annotations: .init(readOnlyHint: true, openWorldHint: true))
        let guides = [calendar, DailyLookup.launchRewards, DailyLookup.search, DailyLookup.tool, BeforeResetLookup.tool,
                      SnowfallLookup.keepsake, SnowfallLookup.invitation, VoyageLookup.tool, MemoLookup.tool, AchievementLookup.tool, NeighborBondLookup.tool, NeighborGiftRoundLookup.wardrobe,
                      ArborLookup.tool, CropGradeLookup.tool, FarmingLookup.tool, CropBreedingLookup.tool, FlowerBreedingLookup.tool, HairDyeLookup.tool,
                      FarmingLookup.compareCrops,
                      FarmingLookup.shopping, FarmingLookup.planting, FarmingLookup.compareBids,
                      CatalogueLookup.entry, CatalogueLookup.matchNames, CatalogueLookup.chefProgress, ShoppingLookup.tool, ShoppingLookup.weeks,
                      CatalogueLookup.tool, CatalogueLookup.uses, CatalogueLookup.guides, CatalogueLookup.calendar, CatalogueLookup.events, CatalogueLookup.news, CatalogueLookup.redeemCodes, CatalogueLookup.reference, RecipeLookup.tool, FurnitureLookup.tool, DecoratingLookup.tool, NeighborLookup.tool, EasyGiftLookup.tool, OmnidexLookup.tool, CreatureOutingTool.sighting,
                      CatchAndGiveLookup.catchTool, CatchAndGiveLookup.giftTool, CatchAndGiveLookup.outingTool, CreatureHomesLookup.tool,
                      OutfitAndCraftLookup.outfit, OutfitAndCraftLookup.crafts, BagReviewLookup.tool, BagReviewLookup.earnings, FriendVisitLookup.tool,
                      BiggerProjectLookup.tool, MyWeekLookup.tool, FoundThingLookup.tool]
            + [CropBagTools.normalPrices]
            + (guidesOnly ? [ReadingReport.returning] : [])
        let accountTools: [Tool] = checkIn == nil ? [] : [
            Tool(name: "get_saved_web_check_in", title: "Did I check in on HoYoLAB?",
                 description: "Read the last saved web check-in status, count and timestamp offline. This is account-level history. " +
                    (checkInRefresh == nil ? "For a fresh reading open Web check-in rewards on the device." : "Use check_web_check_in_now when current status matters."),
                 inputSchema: schema, annotations: .init(readOnlyHint: true, openWorldHint: false))
        ]
        // API chat may write a new page without gaining recall or editing access to the book.
        let memoryTools: [Tool]
        if memories != nil {
            memoryTools = [JournalSearch.tool, FriendVisitLookup.special, JournalOutingTool.tool, JournalBookRequest.tool] + JournalPageTools.all
        } else {
            memoryTools = pageWriter == nil ? [] : [JournalPageTools.remember]
        }
        let reportTools = scope.role == nil ? [] : SnowfallLookup.journalTools + CropBreedingLookup.journalTools + NeighborBondJournal.tools
        let moveInTools = deviceMoveIn ? MoveInLookup.tools : []
        let sharedTools = guides + accountTools + memoryTools + reportTools + moveInTools + [NeighborLookup.plan, planTool, ReadingReport.returning, JournalRecap.tool, PlayGoalTools.list, GoalShoppingLookup.tool, PlayGoalTools.tasks,
                                   PlayGoalTools.addTask, DailyLookup.save, PlayGoalTools.setTask, PlayGoalTools.change,
                                   PlayGoalTools.delete, PlayGoalTools.undoDelete,
                                   CatalogueLookup.vignette, CatalogueLookup.saveVignette, CatalogueLookup.vignetteCandidates,
                                   PlayPreferenceTools.read, PlayPreferenceTools.update(onPlanet: scope.role != nil)]
        let canReadShop = homeShop != nil || shopJournal != nil
        let watchTools = scope == .personal ? [
            Tool(name: "get_reading_coverage", title: "How fresh are my personal readings?",
                 description: "Check saved Starmigo bids, comparison deadlines, shelves, boards and available web check-in dates. No planet ID, network refresh or sign-in check.",
                 inputSchema: schema, annotations: .init(readOnlyHint: true, openWorldHint: false)),
            Tool(name: "check_price_watches", title: canReadShop ? "Which price targets have been met?" : "What price targets have I saved?",
                 description: "List device price targets and whether each will notify. With an open shop, check bids or try one unsaved target by supplying both an exact grade ID and minimum Dough per unit. Does not change watches.",
                 inputSchema: ["type": "object", "additionalProperties": false,
                    "properties": ["item_id": ["type": "string", "minLength": 1],
                                   "minimum": ["type": "integer", "minimum": 1]]],
                 annotations: .init(readOnlyHint: true, openWorldHint: false)),
            Tool(name: "change_price_watch", title: "Change a device price target",
                 description: "Only when requested, set or remove a target using the exact grade ID from check_price_watches or get_home_crop_bids. Only setting requires an open shop and minimum Dough per unit. The player controls notifications on the saved watch in Market.",
                 inputSchema: ["type": "object", "additionalProperties": false, "required": ["action", "item_id"],
                    "properties": ["action": ["type": "string", "enum": ["set", "remove"]],
                                   "item_id": ["type": "string", "minLength": 1],
                                   "minimum": ["type": "integer", "minimum": 1]]],
                 annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false))
        ] : []
        // Starmigo is a device-level market source, including when a planet's plan is open.
        let shopTools = canReadShop ? [
            FarmingLookup.homeBidAssessment,
            Tool(name: "find_shop_stock", title: "Where did I see a seed or shop good?",
                 description: "Search this device’s saved Starmigo shelves and last paired seed board by item name or exact ID. The display has no planet ID. Each section gives its own date. Confirm stock in game before traveling. For which shop sells an item and its price, use browse_shops.",
                 inputSchema: ["type": "object", "additionalProperties": false,
                               "properties": ["query": ["type": "string", "minLength": 1]]],
                 annotations: .init(readOnlyHint: true, openWorldHint: false)),
            Tool(name: "find_seed_listings", title: "Where were seeds listed?",
                 description: "Search the saved home shelf and visiting seed board by optional seed name or exact item ID. Listed visit codes are available only during the recorded board period. Verify stock in game.",
                 inputSchema: ["type": "object", "additionalProperties": false,
                               "properties": ["query": ["type": "string", "minLength": 1]]],
                 annotations: .init(readOnlyHint: true, openWorldHint: false)),
            Tool(name: "get_shop_stock_changes", title: "Which seeds and goods changed?",
                 description: "Read seed and goods shelf refresh times. Compare each shelf with its last saved display at or before since, or with its previous display if no date is supplied. Quantities and current availability are unknown.",
                 inputSchema: ["type": "object", "additionalProperties": false,
                               "properties": ["since": ["type": "string", "format": "date-time"]]],
                 annotations: .init(readOnlyHint: true, openWorldHint: false)),
            Tool(name: "get_crop_price_history", title: "Compare saved home prices",
                 description: "Compare dated home bids by grade. Try minimum_unit_bid against confirmed periods on this page without saving a watch. Defaults to 14 displays, oldest first. Use the first timestamp as before for an earlier page.",
                 inputSchema: ["type": "object", "additionalProperties": false, "required": ["crop"],
                    "properties": ["crop": ["type": "string", "minLength": 1],
                                   "minimum_unit_bid": ["type": "integer", "minimum": 1],
                                   "before": ["type": "string", "format": "date-time"],
                                   "limit": ["type": "integer", "minimum": 1, "maximum": 100]]],
                 annotations: .init(readOnlyHint: true, openWorldHint: false)),
            Tool(name: "get_home_crop_bids", title: "What did my home shop offer?",
                 description: "Read home and board bids from this device’s saved Starmigo display, which has no planet ID. Supply harvest with crop names or grade IDs and quantities to compare home and up to one buyer. With harvest, set target_dough to raise an amount with the fewest units, home_only to stay home or skip_buyer_codes to exclude unavailable buyers. Set include_weeks to also check the public Greenmarket calendar for this harvest. Alternatively use crop_units to estimate each crop separately.",
                 inputSchema: ["type": "object", "additionalProperties": false, "properties": [
                    "crop_units": ["type": "integer", "minimum": 1],
                    "target_dough": ["type": "integer", "minimum": 1],
                    "home_only": CropBagTools.homeOnly, "skip_buyer_codes": CropBagTools.skipBuyers,
                    "harvest": CropBagTools.harvestSchema, "include_weeks": ["type": "boolean"]
                 ]], annotations: .init(readOnlyHint: true, openWorldHint: true))
        ] : []
        let bagTools = [CropBagTools.list, CropBagTools.change, CropBagTools.named, BagChangeTools.change, BagChangeTools.undo, PantryLookup.tool, PantryLookup.discover]
            + (canReadShop ? [CropBagTools.sale] : [])
        let refresh = Tool(name: "refresh_market", title: "Check current Starmigo prices",
            description: "Request a fresh Starmigo display when accurate right-now prices or listings matter. Uses the game's existing sign-in and the player's live-check permission, saves the dated reading and reports the outcome. Then use the saved bid or listing tools for the new result. If sign-in or permission is missing, explain the returned next step. Never assume a refresh succeeded.",
            inputSchema: schema, annotations: .init(readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: true))
        let refreshTools = marketRefresh != nil && shopJournal != nil ? [refresh] : []
        let refreshCard = Tool(name: "refresh_planet_card", title: "Check the current Planet Card",
            description: "Request a fresh Planet Card for the selected connected planet when the latest profile, collections or resident list matters. Saves the dated Card if the existing connection still matches; subsequent operations in this chat use the new readings. Report any reconnect or failure result honestly. No game actions.",
            inputSchema: schema, annotations: .init(readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: true))
        let cardTools = cardRefresh != nil && scope.role != nil ? [refreshCard] : []
        let refreshCheckIn = Tool(name: "check_web_check_in_now", title: "Check today's HoYoLAB web status",
            description: "Read the current HoYoLAB web check-in status and claimed count using the existing signed-in website session. Use when the player asks whether they checked in today or wants the current reward count. This is account-level, with no planet ID. It does not claim rewards or replace the last reviewed saved reading. Pass the current count explicitly to get_web_check_in_calendar for a reward estimate. Report reconnect or failure honestly.",
            inputSchema: schema, annotations: .init(readOnlyHint: true, openWorldHint: true))
        let checkInTools = checkInRefresh != nil && checkIn != nil ? [refreshCheckIn] : []
        let tools = guidesOnly ? guides : sharedTools + watchTools + shopTools + refreshTools + cardTools + checkInTools + (scope.role == nil ? [] : planetTools + bagTools)
        // The practice journal demonstrates the bundled price period. Personal readings age during a conversation.
        let sampleDate = samplePrices ? homeShop.map { max($0.observedAt, $0.board?.observedAt ?? $0.observedAt) } : nil
        await server.withMethodHandler(ListTools.self) { _ in .init(tools: tools) }
        @Sendable func handle(_ request: CallTool.Parameters, showTranslatedCards: Bool, resetLanguage: AdviceLanguage,
                              presentation: inout NativePresentation) async throws -> CallTool.Result {
            guard tools.contains(where: { $0.name == request.name }) else { throw MCPError.invalidParams("Unknown operation for this plan.") }
            if request.name == refresh.name, let marketRefresh {
                guard request.arguments?.isEmpty != false else { throw MCPError.invalidParams("No arguments needed.") }
                let receipt = await marketRefresh()
                if showTranslatedCards { presentation.text = receipt }
                return .init(content: [.text(text: receipt, annotations: nil, _meta: nil)])
            }
            if request.name == refreshCheckIn.name, let checkInRefresh {
                guard request.arguments?.isEmpty != false else { throw MCPError.invalidParams("No arguments needed.") }
                let report = await checkInRefresh()
                if showTranslatedCards { presentation.text = report.display }
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == refreshCard.name, let cardRefresh, let role = scope.role {
                guard request.arguments?.isEmpty != false else { throw MCPError.invalidParams("No arguments needed.") }
                let result = await cardRefresh()
                if let updated = result.readings {
                    guard await readingState.replace(updated, role: role) else {
                        let receipt = "Refresh returned no matching planet readings. The previous readings are still available."
                        if showTranslatedCards { presentation.text = AdviceLanguage.player.tools(receipt) }
                        return .init(content: [.text(text: receipt, annotations: nil, _meta: nil)])
                    }
                    let latest = await readingState.snapshot().first
                    let metadata = latest.map { Metadata(additionalFields: [Self.latestKey: Self.readingReference($0)]) }
                    if showTranslatedCards { presentation.text = result.displayReceipt ?? result.receipt }
                    return .init(content: [.text(text: result.receipt, annotations: nil, _meta: metadata)])
                }
                if showTranslatedCards { presentation.text = result.displayReceipt ?? result.receipt }
                return .init(content: [.text(text: result.receipt, annotations: nil, _meta: nil)])
            }
            // These journal operations do not use progress or residents from readings.
            if request.name == JournalSearch.tool.name, let memories {
                let (lines, matches, display) = try await JournalSearch.run(request.arguments ?? [:], in: scope,
                                                                    memories: memories, goals: goals)
                var fields: [String: Value] = [Self.pageKey: .array(matches.map { .string($0.id.uuidString) })]
                var result = lines
                var displayed = display
                if request.arguments?["place"] != nil,
                   let anchor = matches.first(where: { $0.place != nil && ($0.isIdea || !$0.pictures.isEmpty) }),
                   let place = anchor.place {
                    fields[Self.placeStoryKey] = .string(anchor.id.uuidString)
                    fields[Self.placeStoryNameKey] = .string(place)
                    result.append("The player can open the saved place from chat to revisit its pictures and ideas.")
                    displayed?.append(AdviceLanguage.player.tools("Open the saved place to revisit its pictures and ideas."))
                }
                if showTranslatedCards { presentation.text = displayed?.joined(separator: "\n\n") }
                return .init(content: [.text(text: result.joined(separator: "\n"), annotations: nil,
                                             _meta: Metadata(additionalFields: fields))])
            }
            if let book = memories ?? pageWriter, JournalPageTools.all.contains(where: { $0.name == request.name }) {
                let result = try await JournalPageTools.run(request.name, request.arguments ?? [:], in: scope,
                                                            memories: book, goals: goals, receipts: pageReceipts, canUndo: memories != nil)
                if showTranslatedCards { presentation.text = result.display }
                let metadata = result.page.map { page in
                    Metadata(additionalFields: [Self.pageKey: .array([.string(page.id.uuidString)]),
                                                Self.pageSaveKey: .string(String(page.recordedAt.timeIntervalSinceReferenceDate))])
                }
                return .init(content: [.text(text: result.text, annotations: nil, _meta: metadata)])
            }
            let selected = await readingState.snapshot()
            if request.name == JournalRecap.tool.name {
                let report = try await JournalRecap.run(request.arguments ?? [:], scope: scope, goals: goals,
                                                        readings: selected, memories: memories, reader: gradeReader,
                                                        showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            let progress = scope.role.flatMap { OmnidexProgress(for: $0, in: selected) }
            let rosterCard = PlanetReading.rosterForPlanning(in: selected, at: .now).card
            if request.name == MoveInLookup.plan.name {
                let report = try await MoveInLookup.compare(request.arguments ?? [:], reader: gradeReader, readings: selected,
                                                            journal: goals, scope: scope, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == MoveInLookup.remember.name {
                let report = try await MoveInLookup.record(request.arguments ?? [:], journal: goals, scope: scope)
                if showTranslatedCards { presentation.text = report.display }
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == MoveInLookup.save.name {
                let goal = try await MoveInLookup.keep(request.arguments ?? [:], reader: gradeReader, readings: selected,
                                                       journal: goals, scope: scope)
                let receipt = MoveIn.warning + "\nSaved locally · " + (goal.savedPlanDetail ?? goal.title) +
                    "\nGoal ID " + goal.id.uuidString + ". Check again with plan_neighbor_invitation. Nothing changed in game."
                if showTranslatedCards, let wish = goal.moveIn {
                    let copy = AdviceLanguage.player
                    let names = await gradeReader.savedNames(.selected) ?? GameNames(language: .selected)
                    let name = names.playerName(wish.id, fallback: wish.name)
                    presentation.text = MoveIn.warning(copy: copy) + "\n"
                        + copy.tools("Move-in wish saved for %@ · %@. Ask me to remove the wish from this plan to take it back.", name, copy.stamp(wish.savedAt))
                }
                return .init(content: [.text(text: receipt, annotations: nil, _meta: nil)], _meta: Self.replyMetadata(links: [goal]))
            }
            if request.name == BagChangeTools.change.name || request.name == BagChangeTools.undo.name {
                let report = try await BagChangeTools.run(request.name, arguments: request.arguments ?? [:], journal: goals,
                                                          scope: scope, reader: gradeReader)
                if showTranslatedCards { presentation.text = report.display }
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == NeighborRequestLookup.list.name || request.name == NeighborRequestLookup.record.name {
                let result = try await NeighborRequestLookup.run(request.name, request.arguments ?? [:], journal: goals, scope: scope,
                                                                 showPlayer: showTranslatedCards)
                presentation.setPlayerText(result.display, requested: showTranslatedCards)
                let metadata = Self.replyMetadata(nil, wanted: nil, priceChange: nil, links: result.links)
                return .init(content: [.text(text: result.text, annotations: nil, _meta: metadata)])
            }
            if NeighborChatLookup.tools.contains(where: { $0.name == request.name }) {
                let report = try await NeighborChatLookup.reply(request.name, request.arguments ?? [:], journal: goals,
                    scope: scope, card: rosterCard, at: .now, showTranslation: showTranslatedCards)
                presentation.text = report.display
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == PlayGoalTools.delete.name {
                let report = try await PlayGoalTools.remove(request.arguments ?? [:], journal: goals, scope: scope, memories: memories,
                                                            names: await gradeReader.displayNames(), showTranslation: showTranslatedCards)
                presentation.text = report.display
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == PlayGoalTools.undoDelete.name {
                let names = showTranslatedCards ? await gradeReader.displayNames() : GameNames()
                let report = try await PlayGoalTools.undo(request.arguments ?? [:], journal: goals, scope: scope,
                                                          memories: memories, showTranslation: showTranslatedCards, names: names)
                presentation.text = report.display
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == CollectionTools.undoForget.name {
                let report = try await CollectionTools.undo(request.arguments ?? [:], journal: goals, scope: scope,
                                                            showTranslation: showTranslatedCards)
                presentation.text = report.display
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == CollectionTools.forget.name {
                let report = try await CollectionTools.remove(request.arguments ?? [:], journal: goals, scope: scope,
                                                              showTranslation: showTranslatedCards)
                presentation.text = report.display
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == JournalBookRequest.tool.name, memories != nil {
                let proposal = try JournalBookRequest(request.arguments ?? [:])
                let encoded = try JSONEncoder().encode(proposal)
                let metadata = Metadata(additionalFields: [Self.bookKey: .string(String(decoding: encoded, as: UTF8.self))])
                let message = "Open Review book to choose the pages and make the offline file on this phone."
                if showTranslatedCards { presentation.text = AdviceLanguage.player.tools(message) }
                return .init(content: [.text(text: message, annotations: nil, _meta: metadata)])
            }
            if request.name == FriendVisitLookup.special.name, let memories {
                guard request.arguments?.isEmpty != false else { throw MCPError.invalidParams("No arguments needed.") }
                let pages = try await memories.recall("", in: scope)
                let plan = try await goals.read(scope)
                let treasures = JournalTreasures(pages: pages, plan: plan, card: rosterCard)
                if showTranslatedCards {
                    let display = PlayerPassage.render { passage in
                        let copy = AdviceLanguage.passage(passage)
                        return JournalTreasures(pages: pages, plan: plan, card: rosterCard, copy: copy).text(copy: copy)
                    }
                    presentation.setPlayerText(display, requested: true)
                }
                let metadata = Metadata(additionalFields: [Self.pageKey: .array(treasures.pageIDs.map { .string($0.uuidString) })])
                return .init(content: [.text(text: treasures.text, annotations: nil, _meta: metadata)])
            }
            if request.name == JournalOutingTool.tool.name, let memories {
                let result = try await JournalOutingTool.suggest(request.arguments ?? [:], in: scope, memories: memories, goals: goals,
                                                                    showPlayer: showTranslatedCards)
                presentation.setPlayerText(result.display, requested: showTranslatedCards)
                var fields: [String: Value] = [:]
                if let id = result.pageID { fields[Self.pageKey] = .array([.string(id.uuidString)]) }
                if let sighting = result.sighting {
                    fields[Self.sightingKey] = .string(String(decoding: try JSONEncoder().encode(sighting), as: UTF8.self))
                }
                let metadata = fields.isEmpty ? nil : Metadata(additionalFields: fields)
                return .init(content: [.text(text: result.text, annotations: nil, _meta: metadata)])
            }
            if request.name == "get_saved_web_check_in", let checkIn {
                guard request.arguments?.isEmpty != false else { throw MCPError.invalidParams("No arguments needed.") }
                let saved = try await checkIn.read()
                let report = PlayerPassage.answer(showPlayer: showTranslatedCards) { copy in
                    saved?.report(copy: copy) ?? copy.tools("No saved account reading. Open Web check-in rewards and choose Check my HoYoLAB status.")
                }
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == calendar.name {
                let arguments = request.arguments ?? [:]
                guard arguments.keys.allSatisfy({ ["days_claimed", "reward"].contains($0) }) else {
                    throw MCPError.invalidParams("Use days_claimed and an optional reward name.")
                }
                var count: Int?
                if let value = arguments["days_claimed"] {
                    guard case .int(let days) = value, days >= 0 else {
                        throw MCPError.invalidParams("Use the number of rewards already claimed this month.")
                    }
                    count = days
                }
                var reward: String?
                if let value = arguments["reward"] {
                    guard case .string(let name) = value, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw MCPError.invalidParams("Give the reward’s English name.")
                    }
                    reward = name.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                let rewards = try await WebCheckIn.load(session: webSession)
                let saved = count == nil ? try await checkIn?.read() : nil
                let report = PlayerPassage.answer(showPlayer: showTranslatedCards) {
                    rewards.report(daysClaimed: count, reward: reward, saved: saved, copy: $0)
                }
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == DailyLookup.launchRewards.name {
                guard request.arguments?.isEmpty != false else { throw MCPError.invalidParams("No player data is needed.") }
                let guide = try LaunchRewardGuide.load()
                let now = Date.now
                let report = PlayerPassage.answer(showPlayer: showTranslatedCards) {
                    DailyLookup.launchRewardReport(guide, at: now, copy: $0)
                }
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == DailyLookup.search.name {
                let report = try await DailyLookup.find(request.arguments ?? [:], reader: gradeReader, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == DailyLookup.tool.name {
                let report = try await DailyLookup.run(request.arguments ?? [:], reader: gradeReader, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == DailyLookup.save.name {
                let report = try await DailyLookup.saveTasks(request.arguments ?? [:], reader: gradeReader,
                                                             journal: goals, scope: scope)
                if showTranslatedCards { presentation.text = report.display }
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if SnowfallLookup.journalTools.contains(where: { $0.name == request.name }) {
                let report = try await SnowfallLookup.journalReply(request.name, request.arguments ?? [:], journal: goals, scope: scope)
                if showTranslatedCards { presentation.text = report.display }
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == SnowfallLookup.keepsake.name || request.name == SnowfallLookup.invitation.name {
                let report = try await SnowfallLookup.answer(request.name, request.arguments ?? [:], reader: gradeReader,
                                                              journal: goals, scope: scope, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == OutfitAndCraftLookup.outfit.name || request.name == OutfitAndCraftLookup.crafts.name {
                let report = try await OutfitAndCraftLookup.run(request.name, request.arguments ?? [:],
                                                               reader: gradeReader, journal: goals, scope: scope,
                                                               showPlayer: showTranslatedCards)
                if showTranslatedCards, request.name == OutfitAndCraftLookup.outfit.name {
                    presentation.text = try await OutfitAndCraftLookup.run(request.name, request.arguments ?? [:],
                                                                        reader: gradeReader, journal: goals, scope: scope, copy: .player).text
                } else if request.name == OutfitAndCraftLookup.crafts.name {
                    presentation.setPlayerText(report.display, requested: showTranslatedCards)
                }
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == ShoppingLookup.tool.name {
                let report = try await ShoppingLookup.report(request.arguments ?? [:], reader: gradeReader, journal: goals,
                                                             scope: scope, display: showTranslatedCards)
                presentation.text = report.displayText
                presentation.cards = [report.displayCard].compactMap { $0 }
                return .init(content: [.text(text: report.text, annotations: nil, _meta: Self.replyMetadata(cards: [report.card]))])
            }
            if request.name == ShoppingLookup.weeks.name {
                let report = try await ShoppingLookup.weekReport(request.arguments ?? [:], reader: gradeReader, role: scope.role,
                                                                showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == NeighborBondLookup.tool.name {
                let saved = scope.role == nil ? nil : try await goals.read(scope)
                let report = try await NeighborBondLookup.run(request.arguments ?? [:], readings: selected, plan: saved, reader: gradeReader,
                                                              showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == NeighborBondJournal.list.name {
                let report = try await NeighborBondJournal.listReport(request.arguments ?? [:], journal: goals, scope: scope,
                                                                     showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if NeighborBondJournal.tools.contains(where: { $0.name == request.name }) {
                let report = try await NeighborBondJournal.run(request.name, request.arguments ?? [:], journal: goals, scope: scope)
                if showTranslatedCards { presentation.text = report.display }
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == AchievementLookup.tool.name {
                let arguments = request.arguments ?? [:]
                let saved = scope.role == nil || arguments["count"] != nil ? nil : try await goals.read(scope)
                let report = try await AchievementLookup.run(arguments, readings: selected, plan: saved, reader: gradeReader,
                                                             showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == MemoLookup.tool.name {
                let report = try await MemoLookup.run(request.arguments ?? [:], reader: gradeReader, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == ArborLookup.tool.name {
                let report = try await ArborLookup.run(request.arguments ?? [:], readings: selected, role: scope.role,
                                                      reader: gradeReader, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == FarmingLookup.compareCrops.name {
                let report = try await FarmingLookup.comparison(request.arguments ?? [:], reader: gradeReader, role: scope.role,
                                                                showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == FarmingLookup.shopping.name || request.name == FarmingLookup.planting.name {
                let args = request.arguments ?? [:]
                let counts = if scope.role != nil && args["available_dough"] == nil {
                    try await goals.read(scope).doughCounts
                } else { [BagCrop]() }
                let canPriceBag = tools.contains { $0.name == CropBagTools.sale.name }
                let shop: HomeShopReading?
                var unavailable = false
                if let shopJournal {
                    do { shop = try await shopJournal.read() }
                    catch { shop = nil; unavailable = true }
                } else { shop = homeShop }
                let at = sampleDate.map { max($0, shop?.seedBoard?.observedAt ?? $0) } ?? Date.now
                let saved = counts.first.flatMap { $0.observedAt <= Date.now ? $0 : nil }
                let passage = showTranslatedCards ? PlayerPassage.begin() : nil
                let report: (text: String, display: String?)
                if request.name == FarmingLookup.planting.name {
                    report = try await FarmingLookup.plantingReport(args, reader: gradeReader, saved: saved,
                                                                     canPriceBag: canPriceBag, shop: shop, at: at, doughCounts: counts,
                                                                     passage: passage)
                } else {
                    report = try await FarmingLookup.shoppingReport(args, reader: gradeReader, saved: saved,
                                                                     canPriceBag: canPriceBag, shop: shop, at: at, doughCounts: counts,
                                                                     passage: passage)
                }
                let note = unavailable ? "\nCouldn’t read the saved shop. Check the seed shelf before traveling." : ""
                let prefix = samplePrices ? "Sample display.\n" : ""
                if let passage, let display = report.display {
                    let copy = AdviceLanguage.passage(passage)
                    let shownPrefix = samplePrices ? copy.tools("Sample display.") + "\n" : ""
                    let shownNote = unavailable ? "\n" + copy.tools("Couldn’t read the saved shop. Check the seed shelf before traveling.") : ""
                    presentation.setPlayerText(passage.finish(shownPrefix + display + shownNote), requested: true)
                }
                return .init(content: [.text(text: prefix + report.text + note, annotations: nil, _meta: nil)])
            }
            if request.name == FarmingLookup.tool.name {
                let report = try await FarmingLookup.run(request.arguments ?? [:], reader: gradeReader, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == HairDyeLookup.tool.name {
                let plan = scope.role == nil ? nil : try await goals.read(scope)
                let report = try await HairDyeLookup.report(request.arguments ?? [:], reader: gradeReader, plan: plan,
                                                           showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == FlowerBreedingLookup.tool.name {
                let plan = scope.role == nil ? nil : try await goals.read(scope)
                let report = try await FlowerBreedingLookup.report(request.arguments ?? [:], reader: gradeReader,
                                                                  plan: plan, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if CropBreedingLookup.journalTools.contains(where: { $0.name == request.name }) {
                let report = try await CropBreedingLookup.journalReply(request.name, request.arguments ?? [:], journal: goals, scope: scope)
                if showTranslatedCards { presentation.text = report.display }
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == CropBreedingLookup.tool.name {
                let report = try await CropBreedingLookup.advice(request.arguments ?? [:], reader: gradeReader, journal: goals,
                                                                 scope: scope, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == CropGradeLookup.tool.name {
                let report = try await CropGradeLookup.report(request.arguments ?? [:], reader: gradeReader, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == CatalogueLookup.tool.name {
                let report = try await CatalogueLookup.report(request.arguments ?? [:], reader: gradeReader, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == FarmingLookup.compareBids.name {
                let report = try FarmingLookup.compareBidsReport(request.arguments ?? [:], showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == CatalogueLookup.entry.name {
                let report = try await CatalogueLookup.entryReport(request.arguments ?? [:], reader: gradeReader, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == CatalogueLookup.matchNames.name {
                let report = try await CatalogueLookup.matchReport(request.arguments ?? [:], reader: gradeReader, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == CatalogueLookup.chefProgress.name {
                let report = try await CatalogueLookup.chefReport(request.arguments ?? [:], reader: gradeReader, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == CatalogueLookup.events.name {
                let report = try await CatalogueLookup.eventReport(request.arguments ?? [:], reader: gradeReader,
                                                                   showTranslation: showTranslatedCards)
                presentation.text = report.display
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == CatalogueLookup.calendar.name {
                let report = try await CatalogueLookup.calendarReport(request.arguments ?? [:], reader: gradeReader)
                if showTranslatedCards {
                    presentation.text = try await CatalogueLookup.calendarReport(request.arguments ?? [:], reader: gradeReader, copy: .player)
                }
                return .init(content: [.text(text: report, annotations: nil, _meta: nil)])
            }
            if request.name == CatalogueLookup.news.name {
                let report = try await CatalogueLookup.newsReport(request.arguments ?? [:], reader: gradeReader, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == CatalogueLookup.redeemCodes.name {
                let report = try await CatalogueLookup.redeemCodeReport(request.arguments ?? [:], reader: gradeReader, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == VoyageLookup.tool.name {
                let saved = guidesOnly ? nil : try await goals.read(scope)
                let report = try await VoyageLookup.report(request.arguments ?? [:], reader: gradeReader, saved: saved, readings: selected,
                                                          role: scope.role, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == CatalogueLookup.reference.name {
                let report = try await CatalogueLookup.referenceReport(request.arguments ?? [:], reader: gradeReader,
                                                                   showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == CatalogueLookup.uses.name {
                let report = try await CatalogueLookup.usesReport(request.arguments ?? [:], reader: gradeReader, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == OmnidexLookup.record.name {
                let report = try await OmnidexLookup.save(request.arguments ?? [:], journal: goals, scope: scope)
                if showTranslatedCards { presentation.text = report.display }
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == OmnidexLookup.list.name {
                guard request.arguments?.isEmpty != false else { throw MCPError.invalidParams("Use the open planet.") }
                let plan = try await goals.read(scope)
                let reports = plan.omnidexCounts
                let discovered = plan.collectionNotes.filter { $0.state == .discovered }
                var named: (@Sendable (AdviceLanguage) -> [String])?
                if !discovered.isEmpty {
                    named = try? await CatchGuide.namedCountLines(in: plan, using: gradeReader, sample: samplePrices)
                }
                let report = PlayerPassage.answer(showPlayer: showTranslatedCards) { copy in
                    var lines = reports.isEmpty ? [copy.tools("No player counts saved on this planet.")] : reports.map { $0.line(copy: copy) }
                    if !discovered.isEmpty {
                        lines.append(copy.tools("Your named discoveries · These are saved entries, not totals."))
                        for category in CollectionNote.Category.allCases {
                            let count = discovered.filter { $0.category == category }.count
                            if count > 0 {
                                let title = copy.isTool ? category.rawValue.capitalized : CollectionVisit.playerCategory(category.rawValue, copy: copy)
                                lines.append(copy.tools("%@ · %@ saved", title, copy.number(count)))
                            }
                        }
                        lines += named?(copy) ?? [copy.tools("The creature table is unavailable. Check the named entries for individual kinds.")]
                    }
                    return lines.joined(separator: "\n")
                }
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == OmnidexLookup.tool.name {
                let saved = scope.role == nil ? nil : try await goals.read(scope)
                let report = try await OmnidexLookup.run(request.arguments ?? [:], role: scope.role, readings: selected,
                                                         reader: gradeReader, saved: saved, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == NeighborLookup.plan.name {
                let goal = try await NeighborLookup.save(request.arguments ?? [:], guide: neighbors, journal: goals, scope: scope)
                if showTranslatedCards, let gift = goal.giftVisit {
                    let copy = AdviceLanguage.player
                    presentation.text = copy.tools("Gift visit saved · %@", gift.packingNote(copy: copy)) + "\n"
                        + copy.tools("Ask me to choose a different gift or remove the visit from this plan.")
                }
                return .init(content: [.text(text: PlayGoalTools.describe(goal), annotations: nil, _meta: Self.replyMetadata(links: [goal]))])
            }
            if request.name == EasyGiftLookup.tool.name {
                let report = try EasyGiftLookup.reply(request.arguments ?? [:])
                return .init(content: [.text(text: report, annotations: nil, _meta: nil)])
            }
            if request.name == NeighborLookup.tool.name {
                let plan = scope.role == nil ? nil : try await goals.read(scope)
                let report = try await NeighborLookup.reply(request.arguments ?? [:], guide: neighbors, plan: plan,
                                                           showTranslation: showTranslatedCards,
                                                           names: showTranslatedCards ? await gradeReader.displayNames() : .init())
                presentation.text = report.display
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == NeighborGiftHistory.record.name {
                let report = try await NeighborGiftHistory.save(request.arguments ?? [:], journal: goals, scope: scope,
                                                                showTranslation: showTranslatedCards)
                presentation.text = report.display
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == NeighborGiftHistory.list.name {
                let report = try await NeighborGiftHistory.history(request.arguments ?? [:], journal: goals, scope: scope)
                if showTranslatedCards {
                    presentation.text = try await NeighborGiftHistory.history(request.arguments ?? [:], journal: goals, scope: scope, copy: .player)
                }
                return .init(content: [.text(text: report, annotations: nil, _meta: nil)])
            }
            if request.name == NeighborGiftHistory.forget.name {
                let report = try await NeighborGiftHistory.remove(request.arguments ?? [:], journal: goals, scope: scope,
                                                                  showTranslation: showTranslatedCards)
                presentation.text = report.display
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == NeighborGiftRoundLookup.tool.name {
                let args = BeforeResetLookup.homeClock(request.arguments, role: scope.role)
                let plan = try await goals.read(scope)
                let now = Date.now
                let round = try await NeighborGiftRoundLookup.answer(args, guide: neighbors, readings: selected,
                                                                     plan: plan, recipes: recipes, now: now)
                if showTranslatedCards {
                    let display = try await NeighborGiftRoundLookup.answer(args, guide: neighbors, readings: selected,
                                                                          plan: plan, recipes: recipes, now: now, copy: .player)
                    presentation.text = display.text
                    presentation.cards = display.cards
                }
                return .init(content: [.text(text: round.text, annotations: nil, _meta: Self.replyMetadata(cards: round.cards))])
            }
            if request.name == NeighborGiftRoundLookup.wardrobe.name {
                let report = try NeighborGiftRoundLookup.wardrobeReport(request.arguments ?? [:], showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if CookingLookup.tools.contains(where: { $0.name == request.name }) {
                let report = try await CookingLookup.run(request.name, args: request.arguments ?? [:],
                                                         journal: goals, scope: scope, recipes: recipes, showTranslation: showTranslatedCards)
                presentation.text = report.display
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == DecoratingLookup.tool.name {
                let report = try await DecoratingLookup.run(request.arguments ?? [:], reader: gradeReader)
                if showTranslatedCards {
                    presentation.text = try await DecoratingLookup.run(request.arguments ?? [:], reader: gradeReader, copy: .player)
                }
                return .init(content: [.text(text: report, annotations: nil, _meta: nil)])
            }
            if request.name == FurnitureLookup.tool.name {
                let report = try await FurnitureLookup.run(request.arguments ?? [:], guide: recipes, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == CraftingSessionLookup.tool.name {
                let report = try await CraftingSessionLookup.run(request.arguments ?? [:], guide: recipes, goals: goals,
                                                                 scope: scope, sample: samplePrices, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == GoalShoppingLookup.tool.name {
                let report = try await GoalShoppingLookup.run(request.arguments ?? [:], guide: recipes, reader: gradeReader,
                                                              journal: goals, scope: scope, sample: samplePrices, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == PlayPreferenceTools.read.name {
                guard request.arguments?.isEmpty != false else { throw MCPError.invalidParams("No arguments needed.") }
                let report = try await PlayPreferenceTools.readReport(journal: goals, scope: scope, showTranslation: showTranslatedCards)
                presentation.text = report.display
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == "update_play_preferences" {
                let report = try await PlayPreferenceTools.change(request.arguments ?? [:], journal: goals, scope: scope,
                                                                  showTranslation: showTranslatedCards)
                presentation.text = report.display
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            // Read a single display for the whole answer, including its validity and next boundary.
            let marketContext = scope.role != nil && !samplePrices ? "Saved Starmigo display on this device. The display has no planet ID.\n" : ""
            let resetPlan = if request.name == BeforeResetLookup.tool.name, scope.role != nil,
                               request.arguments?["use_saved_plan"] != .bool(false) {
                try await goals.read(scope)
            } else { nil as PlayGoals? }
            let currentShop: HomeShopReading?
            var shopUnavailable = false
            if let shopJournal {
                let needsShop = shopTools.contains { $0.name == request.name }
                    || request.name == ReadingReport.returning.name
                    || (request.name == BeforeResetLookup.tool.name &&
                        (request.arguments?["harvest"] != nil || resetPlan?.cropBag.isEmpty == false ||
                            resetPlan?.harvestCountsWithoutMarketGrade.isEmpty == false))
                    || ["check_price_watches", "change_price_watch", CropBagTools.sale.name, BagReviewLookup.earnings.name].contains(request.name)
                    || (request.name == CatalogueLookup.guides.name && scope.role != nil && CatalogueLookup.isEarningQuestion(request.arguments))
                    || request.name == "get_reading_coverage"
                    || (scope == .personal && request.name == planTool.name)
                    || (request.name == RecipeLookup.tool.name && request.arguments?["price_surplus"] == .bool(true))
                do {
                    currentShop = needsShop ? try await shopJournal.read() : nil
                } catch where [planTool.name, ReadingReport.returning.name, BeforeResetLookup.tool.name, CatalogueLookup.guides.name, BagReviewLookup.earnings.name, "get_reading_coverage"].contains(request.name) {
                    currentShop = nil
                    shopUnavailable = true
                }
            } else {
                currentShop = homeShop
            }
            let homeShop = currentShop
            let noSavedShop = "There is no saved home shop reading. Open Starmigo to save one."
            let player = AdviceLanguage.player
            let displayMarketContext = marketContext.isEmpty ? "" : player.tools("Saved Starmigo display on this device. The display has no planet ID.\n")
            // Only read-only price answers change with the clock. Sample visits stay at their recorded time.
            let priceTime = sampleDate ?? Date.now
            if request.name == CatalogueLookup.guides.name {
                let plan = scope.role == nil ? nil : try await goals.read(scope)
                let report = try await CatalogueLookup.guideReport(request.arguments ?? [:], reader: gradeReader,
                    plan: plan, shop: homeShop, role: scope.role, sampleDate: sampleDate, showTranslation: showTranslatedCards)
                presentation.text = report.display
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == BeforeResetLookup.tool.name {
                let arguments = BeforeResetLookup.homeClock(request.arguments, role: scope.role)
                let roster = PlanetReading.rosterForPlanning(in: selected, at: priceTime).card
                let report = try await BeforeResetLookup.run(arguments, reader: gradeReader, recipes: recipes, shop: homeShop,
                                                            playerPlan: resetPlan, roster: roster, at: priceTime, sample: samplePrices,
                                                            shopUnavailable: shopUnavailable, language: resetLanguage)
                let prefix = if samplePrices { "Sample visit at the time of its saved display.\n" }
                    else if shopUnavailable { "The saved Starmigo display could not be read. Open Home crop bids to check it.\n" }
                    else { "" }
                if showTranslatedCards {
                    let display = resetLanguage == .player ? report : try await BeforeResetLookup.run(arguments,
                        reader: gradeReader, recipes: recipes, shop: homeShop, playerPlan: resetPlan,
                        roster: roster, at: priceTime, sample: samplePrices, shopUnavailable: shopUnavailable, language: .player)
                    presentation.text = (prefix.isEmpty ? "" : player.tools(prefix)) + display.text
                }
                let metadata = Self.replyMetadata(priceChange: samplePrices ? nil : report.quoteEnd, cards: [report.card])
                return .init(content: [.text(text: prefix + report.text, annotations: nil, _meta: metadata)])
            }
            func nextChange(minutes: Int? = nil, agenda: PlayAgenda? = nil) -> Date? {
                guard sampleDate == nil else { return nil }
                return homeShop?.priceChanges(minutes: minutes, agenda: agenda).first { $0 > priceTime }
            }
            if request.name == ReadingReport.returning.name {
                let arguments = request.arguments ?? [:]
                if showTranslatedCards, scope.role == nil, !samplePrices,
                   arguments.keys.allSatisfy({ $0 == "since" }),
                   let since = try Self.comparisonStart(arguments)?.instant {
                    let brief = await TodayBrief.load(using: gradeReader, at: priceTime)
                    try Task.checkCancellation()
                    let original = brief.returningText(since: since, copy: .tool)
                    let display = brief.returningText(since: since)
                    guard homeShop != nil || shopUnavailable else {
                        presentation.text = display
                        return .init(content: [.text(text: original, annotations: nil, _meta: nil)])
                    }
                    // A shop reading has no planet ID, so it can be here without a saved planet.
                    let passage = PlayerPassage.begin()
                    let report = try await ReadingReport.catchUp(selected, arguments: arguments,
                        scope: scope, journal: goals, shop: homeShop, shopUnavailable: shopUnavailable,
                        reader: gradeReader, guidesOnly: guidesOnly, at: priceTime, passage: passage)
                    let copy = AdviceLanguage.passage(passage)
                    let changes = copy.tools("Your changes") + "\n" + (report.display ?? "")
                    presentation.setPlayerText(passage.finish(display + "\n\n" + changes), requested: true)
                    return .init(content: [.text(text: original + "\n\nYour changes\n" + report.text, annotations: nil,
                                                _meta: Self.readingMetadata(report, readings: selected, includePriceChange: true))])
                }
                let passage = showTranslatedCards ? PlayerPassage.begin() : nil
                let report = try await ReadingReport.catchUp(selected, arguments: arguments,
                    scope: scope, journal: goals, shop: homeShop, shopUnavailable: shopUnavailable,
                    reader: gradeReader, guidesOnly: guidesOnly, at: priceTime, passage: passage)
                if let passage, let display = report.display {
                    let copy = AdviceLanguage.passage(passage)
                    let sample = samplePrices ? copy.tools("Sample readings.") + "\n" : ""
                    presentation.setPlayerText(passage.finish(sample + display), requested: true)
                }
                let prefix = samplePrices ? "Sample readings.\n" : ""
                return .init(content: [.text(text: prefix + report.text, annotations: nil,
                                            _meta: Self.readingMetadata(report, readings: selected, includePriceChange: !samplePrices))])
            }
            if request.name == FarmingLookup.homeBidAssessment.name {
                guard request.arguments?.isEmpty != false else {
                    throw MCPError.invalidParams("No arguments needed to compare this device’s saved home bids.")
                }
                guard let homeShop else {
                    let reply = PlayerPassage.answer(showPlayer: showTranslatedCards) { $0.tools("Save a Starmigo home shop reading first.") }
                    presentation.setPlayerText(reply.display, requested: showTranslatedCards)
                    return .init(content: [.text(text: reply.text, annotations: nil, _meta: nil)])
                }
                let table = try await CropTable.load(using: gradeReader, language: GameLanguage.selected.rawValue)
                let report = PlayerPassage.answer(showPlayer: showTranslatedCards) { copy in
                    (marketContext.isEmpty ? "" : copy.tools(marketContext)) + table.homeBidAssessment(homeShop, at: priceTime, copy: copy)
                }
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: Self.replyMetadata(priceChange: nextChange()))])
            }
            if request.name == RecipeLookup.tool.name {
                let inputs = request.arguments ?? [:]
                let answer = try await RecipeLookup.answer(inputs, guide: recipes, goals: goals, scope: scope, shop: homeShop, sampleDate: sampleDate)
                if showTranslatedCards {
                    let names = await gradeReader.displayNames()
                    if let shown = try? await RecipeLookup.answer(inputs, guide: recipes, goals: goals, scope: scope,
                                                                  shop: homeShop, sampleDate: sampleDate, copy: .player, names: names) {
                        presentation.cards = shown.cards
                        presentation.text = shown.text
                    } else { presentation.usedOriginal = true }
                    try Task.checkCancellation()
                }
                let pricesSurplus = scope.role != nil && inputs["saved_goal_id"] != nil && inputs["price_surplus"] == .bool(true)
                let metadata = Self.replyMetadata(priceChange: pricesSurplus ? nextChange() : nil, cards: answer.cards)
                return .init(content: [.text(text: answer.text, annotations: nil, _meta: metadata)])
            }
            if request.name == NeighborLookup.fromBag.name {
                let report = try await NeighborLookup.bagReport(request.arguments ?? [:], guide: neighbors, journal: goals, scope: scope, recipes: recipes)
                return .init(content: [.text(text: report, annotations: nil, _meta: nil)])
            }
            if request.name == RecipeLookup.gathering.name {
                let report = try await RecipeLookup.gatheringReport(request.arguments ?? [:], guide: recipes,
                    goals: goals, scope: scope, sample: samplePrices)
                if showTranslatedCards {
                    let names = await gradeReader.displayNames()
                    presentation.text = try? await RecipeLookup.gatheringReport(request.arguments ?? [:], guide: recipes,
                        goals: goals, scope: scope, sample: samplePrices, copy: .player, names: names)
                    presentation.usedOriginal = presentation.text == nil
                    try Task.checkCancellation()
                }
                return .init(content: [.text(text: report, annotations: nil, _meta: nil)])
            }
            if request.name == CatalogueLookup.vignetteCandidates.name {
                let report = try await CatalogueLookup.rankedVignettes(request.arguments ?? [:], reader: gradeReader,
                                                                      plan: goals.read(scope), showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == MuseumLookup.preview.name {
                guard let role = scope.role else { throw MCPError.invalidParams("Open the planet you want to review.") }
                let reply = try await MuseumLookup.previewReport(request.arguments ?? [:], role: role, reader: gradeReader,
                                                                 sample: samplePrices, showPlayer: showTranslatedCards)
                presentation.setPlayerText(reply.display, requested: showTranslatedCards)
                return .init(content: [.text(text: reply.text, annotations: nil, _meta: nil)])
            }
            if [MuseumLookup.list.name, MuseumLookup.record.name, MuseumLookup.forget.name, MuseumLookup.plan.name].contains(request.name) {
                let report = try await MuseumLookup.run(request.name, arguments: request.arguments ?? [:], journal: goals, scope: scope,
                                                        reader: gradeReader, sample: samplePrices)
                if showTranslatedCards, [MuseumLookup.list.name, MuseumLookup.plan.name].contains(request.name) {
                    presentation.text = try await MuseumLookup.run(request.name, arguments: request.arguments ?? [:],
                                                                  journal: goals, scope: scope, reader: gradeReader,
                                                                  sample: samplePrices, copy: .player).text
                } else if showTranslatedCards {
                    presentation.text = report.display
                }
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == CatalogueLookup.vignette.name {
                let report = try await CatalogueLookup.vignetteReport(request.arguments ?? [:], reader: gradeReader,
                    recipes: recipes, goals: goals, scope: scope, sample: samplePrices, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == CatalogueLookup.saveVignette.name {
                let saved = try await CatalogueLookup.saveVignetteGoal(request.arguments ?? [:], reader: gradeReader,
                    journal: goals, scope: scope, showPlayer: showTranslatedCards)
                let goal = saved.goal
                if showTranslatedCards {
                    let names = await gradeReader.displayNames()
                    presentation.text = AdviceLanguage.player.tools("Saved in this play plan.") + "\n"
                        + PlayGoalTools.describe(goal, names: names, copy: .player, displayTitle: saved.displayTitle) + "\n"
                        + AdviceLanguage.player.tools("Ask me to remove the goal to take it back.")
                }
                return .init(content: [.text(text: "Saved in this play plan.\n" + PlayGoalTools.describe(goal),
                    annotations: nil, _meta: Self.replyMetadata(links: [goal]))])
            }
            if request.name == NeighborLookup.count.name {
                let report = try await NeighborLookup.recordCount(request.arguments ?? [:], guide: neighbors, journal: goals, scope: scope)
                if showTranslatedCards { presentation.text = report.display }
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == NeighborLookup.birthdays.name {
                let plan = try await goals.read(scope)
                let report = try await NeighborLookup.birthdayReport(request.arguments ?? [:], guide: neighbors,
                                                                     card: rosterCard, plan: plan, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == CreatureOutingTool.sighting.name {
                let report = try await CreatureOutingTool.hint(request.arguments ?? [:], reader: gradeReader, sample: samplePrices,
                                                              showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == CatchAndGiveLookup.catchTool.name {
                // Marks belong to a planet. The personal plan still knows the galaxy.
                let plan = guidesOnly ? nil : try await goals.read(scope)
                var arguments = request.arguments ?? [:]
                if arguments["game_server"] == nil, ShoppingLookup.gameServer(scope.role) == nil,
                   let saved = catchServer?() {
                    arguments["game_server"] = .string(saved.rawValue)
                }
                let report = try await CatchAndGiveLookup.catchReport(arguments, plan: plan,
                                                                      hasPlanet: scope.role != nil, reader: gradeReader,
                                                                      sample: samplePrices, readings: selected, role: scope.role, display: showTranslatedCards)
                presentation.text = report.displayText
                presentation.cards = [report.displayCard].compactMap { $0 }
                let metadata = Self.replyMetadata(cards: report.card.map { [$0] } ?? [])
                return .init(content: [.text(text: report.text, annotations: nil, _meta: metadata)])
            }
            if request.name == CatchAndGiveLookup.outingTool.name {
                let plan = guidesOnly ? nil : try await goals.read(scope)
                let report = try await CatchAndGiveLookup.outingReport(request.arguments ?? [:], plan: plan, card: rosterCard,
                    reader: gradeReader, sample: samplePrices, readings: selected, role: scope.role, display: showTranslatedCards)
                let cards = [report.card].compactMap { $0 }
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                presentation.cards = cards
                let metadata = Self.replyMetadata(cards: cards, nextOffset: report.nextOffset)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: metadata)])
            }
            if request.name == FoundThingLookup.tool.name {
                let plan = guidesOnly ? nil : try await goals.read(scope)
                let report = try await FoundThingLookup.run(request.arguments ?? [:], plan: plan, reader: gradeReader, sample: samplePrices,
                                                            showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == CreatureHomesLookup.tool.name {
                let plan = guidesOnly ? nil : try await goals.read(scope)
                let report = try await CreatureHomesLookup.report(request.arguments ?? [:], plan: plan,
                                                                  reader: gradeReader, sample: samplePrices, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == CatchAndGiveLookup.giftTool.name {
                let report = try await CatchAndGiveLookup.giftReport(BeforeResetLookup.homeClock(request.arguments, role: scope.role), role: scope.role,
                                                                     plan: try await goals.read(scope), card: rosterCard,
                                                                     reader: gradeReader, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == CreatureOutingTool.tool.name {
                let plan = try await goals.read(scope)
                let report = try await CreatureOutingTool.report(request.arguments ?? [:], plan: plan,
                                                                 reader: gradeReader, sample: samplePrices, readings: selected, role: scope.role,
                                                                 showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == CollectionTools.compareBook.name {
                let language = try CatalogueLanguage.read(request.arguments?["language"])
                let guide = samplePrices ? DishGuide.sample : try await recipes.dishGuide(language: language)
                let report = try CollectionTools.compareRecipeBook(request.arguments ?? [:], guide: guide, scope: scope,
                                                                   showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == CollectionTools.listBook.name {
                let report = try await CollectionTools.bookReport(request.arguments ?? [:], journal: goals, scope: scope,
                                                                  names: await gradeReader.displayNames(), showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if [CollectionTools.recordBook.name, CollectionTools.forgetBook.name].contains(request.name) {
                let report = try await CollectionTools.recipeBook(request.name, arguments: request.arguments ?? [:], journal: goals,
                                                                  scope: scope, names: await gradeReader.displayNames())
                if showTranslatedCards { presentation.text = report.display }
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if [CollectionTools.catchNames.name, CollectionTools.page.name, CollectionTools.undoCatch.name].contains(request.name) {
                let report = try await CollectionTools.recordPage(request.name, args: request.arguments ?? [:],
                                                                  journal: goals, scope: scope, reader: gradeReader)
                let category: String
                if case .string(let value) = request.arguments?["category"] { category = value }
                else { category = "creatures" }
                if showTranslatedCards { presentation.text = report.display }
                return .init(content: [.text(text: report.text, annotations: nil, _meta: Self.replyMetadata(category))])
            }
            if request.name == CollectionTools.addNames.name {
                let reply = try await CollectionTools.add(request.arguments ?? [:], journal: goals, scope: scope)
                if showTranslatedCards { presentation.text = reply.display }
                let metadata = Self.replyMetadata(reply.collection.rawValue)
                return .init(content: [.text(text: reply.text, annotations: nil, _meta: metadata)])
            }
            if request.name == CollectionTools.list.name || request.name == CollectionTools.record.name {
                let report = try await CollectionTools.report(request.name, arguments: request.arguments ?? [:], journal: goals,
                                                              scope: scope, names: await gradeReader.displayNames())
                if showTranslatedCards, request.name == CollectionTools.list.name {
                    presentation.text = try await CollectionTools.report(request.name, arguments: request.arguments ?? [:],
                                                                        journal: goals, scope: scope,
                                                                        names: await gradeReader.displayNames(), copy: .player).text
                } else if showTranslatedCards {
                    presentation.text = report.display
                }
                var fields: [String: Value] = [:]
                if let next = report.nextOffset { fields[Self.nextOffsetKey] = .int(next) }
                if let query = report.outingQuery { fields[Self.outingQueryKey] = .string(query) }
                let metadata = fields.isEmpty ? nil : Metadata(additionalFields: fields)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: metadata)])
            }
            if request.name == BagReviewLookup.earnings.name {
                let plan = guidesOnly ? nil : try await goals.read(scope)
                let report = try await BagReviewLookup.earn(request.arguments ?? [:], reader: gradeReader,
                                                            plan: plan, shop: homeShop, priceTime: priceTime, readings: selected, role: scope.role)
                let warning = shopUnavailable ? "\nShop unavailable. Check current prices before selling." : ""
                if showTranslatedCards {
                    let display = try await BagReviewLookup.earn(request.arguments ?? [:], reader: gradeReader,
                                                                 plan: plan, shop: homeShop, priceTime: priceTime,
                                                                 readings: selected, role: scope.role, copy: .player)
                    presentation.text = display.text + (shopUnavailable
                        ? "\n" + AdviceLanguage.player.tools("Shop unavailable. Check current prices before selling.") : "")
                    presentation.cards = [display.plan.card(sample: samplePrices, shopUnavailable: shopUnavailable)]
                }
                let card = report.plan.card(sample: samplePrices, shopUnavailable: shopUnavailable)
                return .init(content: [.text(text: report.text + warning, annotations: nil, _meta: Self.replyMetadata(cards: [card]))])
            }
            if request.name == BiggerProjectLookup.tool.name {
                let plan = guidesOnly ? nil : try await goals.read(scope)
                let report = try await BiggerProjectLookup.run(request.arguments ?? [:], role: scope.role, readings: selected,
                                                               plan: plan, reader: gradeReader, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == MyWeekLookup.tool.name {
                let report = try await MyWeekLookup.run(request.arguments ?? [:], card: rosterCard,
                                                        plan: guidesOnly ? nil : try await goals.read(scope), guide: neighbors,
                                                        reader: gradeReader, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == FriendVisitLookup.tool.name {
                let plan = guidesOnly ? nil : try await goals.read(scope)
                let pages = guidesOnly ? [] : try await memories?.recall("", in: scope) ?? []
                let report = try await FriendVisitLookup.plan(request.arguments ?? [:], reader: gradeReader, plan: plan,
                                                              pages: pages, readings: selected, role: scope.role, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == BagReviewLookup.tool.name {
                let plan: PlayGoals? = scope.role == nil ? nil : try await goals.read(scope)
                let report = try await BagReviewLookup.report(request.arguments ?? [:], reader: gradeReader,
                                                              plan: plan, card: rosterCard, showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == PantryLookup.tool.name || request.name == PantryLookup.discover.name {
                let plan = try await goals.read(scope)
                let report = try await PantryLookup.report(request.arguments ?? [:], guide: recipes, plan: plan,
                                                           discoveries: request.name == PantryLookup.discover.name,
                                                           sample: samplePrices)
                if showTranslatedCards {
                    let names = await gradeReader.displayNames()
                    presentation.text = try? await PantryLookup.report(request.arguments ?? [:], guide: recipes, plan: plan,
                        discoveries: request.name == PantryLookup.discover.name, sample: samplePrices, copy: .player, names: names)
                    presentation.usedOriginal = presentation.text == nil
                    try Task.checkCancellation()
                }
                return .init(content: [.text(text: report, annotations: nil, _meta: nil)])
            }
            if request.name == CropBagTools.normalPrices.name {
                let arguments = request.arguments ?? [:]
                guard Set(arguments.keys).isSubset(of: ["harvest", "keep", "language"]) else {
                    throw MCPError.invalidParams("Give harvest stacks, or keep totals for the recorded bag.")
                }
                let language = try CatalogueLanguage.read(arguments["language"])
                let report: (text: String, display: String?)
                if let harvest = arguments["harvest"] {
                    guard arguments["keep"] == nil else { throw MCPError.invalidParams("Keep totals apply to the recorded bag, not a typed harvest.") }
                    report = await recipes.normalPriceAnswer(harvest: try CropBagTools.harvestStacks(harvest), language: language,
                                                             showPlayer: showTranslatedCards)
                } else {
                    guard !guidesOnly, scope.role != nil else {
                        throw MCPError.invalidParams("Give the item name and use a quantity of one for a unit price.")
                    }
                    let keep = try CropBagTools.quantitiesToKeep(arguments["keep"])
                    report = await recipes.normalPriceAnswer(bag: try await goals.read(scope), keeping: keep, language: language,
                                                             showPlayer: showTranslatedCards)
                }
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == "get_crop_price_history" {
                let arguments = request.arguments ?? [:]
                guard let homeShop else {
                    let reply = PlayerPassage.answer(showPlayer: showTranslatedCards) { $0.tools(noSavedShop) }
                    presentation.setPlayerText(reply.display, requested: showTranslatedCards)
                    return .init(content: [.text(text: reply.text, annotations: nil, _meta: nil)])
                }
                guard arguments.keys.allSatisfy({ ["crop", "before", "limit", "minimum_unit_bid"].contains($0) }),
                      case .string(let crop) = arguments["crop"], !crop.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      case .int(let limit) = arguments["limit"] ?? .int(14), (1...100).contains(limit) else {
                    throw MCPError.invalidParams("Use a crop name or grade ID and an optional limit of 1 to 100 displays.")
                }
                var before: Date?
                if let value = arguments["before"] {
                    guard case .string(let stamp) = value, let date = PlanetReading.instant(stamp) else {
                        throw MCPError.invalidParams("Supply an ISO date and time with a time zone for before.")
                    }
                    before = date
                }
                var minimum: Int?
                if let value = arguments["minimum_unit_bid"] {
                    guard case .int(let amount) = value, amount > 0 else {
                        throw MCPError.invalidParams("Use a positive whole number of Dough per unit.")
                    }
                    minimum = amount
                }
                // Saved displays carry the market's English names. The player may ask in the game language they chose.
                let names = await gradeReader.displayNames()
                let report = PlayerPassage.answer(showPlayer: showTranslatedCards) { copy in
                    let context = marketContext.isEmpty ? "" : copy.tools(marketContext)
                    let prefix = sampleDate == nil ? "" : copy.tools("Sample prices.") + "\n"
                    let prices = homeShop.priceHistoryReport(crop: crop, limit: limit, before: before, minimumUnitBid: minimum,
                                                             names: names, copy: copy)
                    let next = copy.tools("Look up the crop’s grade for its normal price and usual range, even without a saved bid.")
                    return context + prefix + prices + "\n" + next + "\n"
                        + BeforeResetGuide.priceChanges(server: nil, at: priceTime, copy: copy)
                }
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == CropBagTools.sale.name, bagTools.contains(where: { $0.name == request.name }) {
                let sale = try await CropBagTools.saleAnswer(request.arguments ?? [:], journal: goals, scope: scope, shop: homeShop,
                                                             reader: gradeReader, sampleDate: sampleDate, displayCards: showTranslatedCards)
                presentation.cards = sale.displayCards
                let metadata = Self.replyMetadata(priceChange: nextChange(), cards: sale.cards)
                return .init(content: [.text(text: sale.text, annotations: nil, _meta: metadata)])
            }
            if request.name == CropBagTools.list.name, bagTools.contains(where: { $0.name == request.name }) {
                let report = try await CropBagTools.backpack(request.arguments ?? [:], journal: goals, scope: scope, reader: gradeReader,
                                                            showPlayer: showTranslatedCards)
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if bagTools.contains(where: { $0.name == request.name }) {
                let report = try await CropBagTools.report(request.name, arguments: request.arguments ?? [:], journal: goals,
                    scope: scope, shop: homeShop, reader: gradeReader, sampleDate: sampleDate)
                if showTranslatedCards { presentation.text = report.display }
                return .init(content: [.text(text: report.text, annotations: nil, _meta: nil)])
            }
            if request.name == "get_reading_coverage" {
                guard request.arguments?.isEmpty != false else { throw MCPError.invalidParams("No arguments needed.") }
                var reports = scope.role == nil ? [] : ReadingReport.coverage(selected)
                var displayed = showTranslatedCards && scope.role != nil ? ReadingReport.coverage(selected, copy: .player).map(\.text) : []
                if scope == .personal || canReadShop {
                    let market = homeShop.map { ReadingReport.shopCoverage($0, at: priceTime) }
                    let missingShop = shopUnavailable
                        ? "Couldn’t read the saved Starmigo display. Open Market to check it."
                        : "No home shop open. Read Starmigo or import a shop display."
                    var text = market?.text ?? missingShop
                    if samplePrices { text = "Sample displays at their recorded time.\n" + text }
                    reports.append(ReadingReport(text: text, nextPriceChange: market?.next))
                    if showTranslatedCards {
                        let prefix = samplePrices ? player.tools("Sample displays at their recorded time.") + "\n" : ""
                        let display = homeShop.map { ReadingReport.shopCoverage($0, at: priceTime, copy: .player).text }
                        displayed.append(prefix + (display ?? player.tools(missingShop)))
                    }
                }
                if let checkIn {
                    let text: String
                    do {
                        if let reading = try await checkIn.read() {
                            func report(_ copy: AdviceLanguage) -> String {
                                copy.tools("HoYoLAB web check-in · %@", copy.stamp(reading.observedAt))
                                    + (reading.fromFile ? copy.tools(" · Imported from Files") : "")
                                    + copy.tools(" · Account only. Read again for current status.")
                            }
                            text = report(.tool)
                            if showTranslatedCards { displayed.append(report(.player)) }
                        } else {
                            text = "No saved account reading. Open Web check-in rewards to review your status."
                            if showTranslatedCards { displayed.append(player.tools(text)) }
                        }
                    } catch {
                        text = "Couldn’t read the saved web check-in. Open Web check-in rewards to try again."
                        if showTranslatedCards { displayed.append(player.tools(text)) }
                    }
                    reports.append(ReadingReport(text: text))
                }
                if showTranslatedCards { presentation.text = displayed.joined(separator: "\n") }
                return .init(content: reports.map { report in
                    .text(text: report.text, annotations: nil, _meta: Self.readingMetadata(report, readings: selected, includePriceChange: !samplePrices))
                })
            }
            if ["compare_planet_readings", ReadingReport.timeline.name].contains(request.name) {
                let arguments = request.arguments ?? [:]
                let history = request.name == ReadingReport.timeline.name
                let reports = try ReadingReport.reports(selected, arguments: arguments, history: history)
                var content: [Tool.Content] = []
                if history, let historyMemories,
                   let gap = try ReadingReport.earlierPageWindow(selected, arguments: arguments) {
                    do {
                        if let pages = try await JournalRecap.earlierPages(near: gap.near, before: gap.before,
                                                                         scope: scope, memories: historyMemories) {
                            let links: [Value] = pages.entries.enumerated().map { index, entry in
                                .object(["id": .string(entry.page.id.uuidString), "personal": .bool(entry.scope == .personal),
                                         "preview_picture": .bool(pages.pictured.contains(index))])
                            }
                            content.append(.text(text: pages.text(copy: .tool), annotations: nil,
                                                 _meta: Metadata(additionalFields: [Self.historyPagesKey: .array(links)])))
                            if showTranslatedCards { presentation.text = pages.text(copy: .player) }
                        }
                    } catch {
                        try Task.checkCancellation()
                        let message = "Journal pages could not be checked."
                        content.append(.text(text: message, annotations: nil, _meta: nil))
                        if showTranslatedCards { presentation.text = player.tools(message) }
                    }
                }
                if showTranslatedCards {
                    let pages = presentation.text.map { $0 + "\n\n" } ?? ""
                    let readings = try ReadingReport.reports(selected, arguments: arguments, history: history, copy: .player)
                    presentation.text = pages + readings.map(\.text).joined(separator: "\n")
                }
                content += reports.map { report in
                    .text(text: report.text, annotations: nil, _meta: Self.readingMetadata(report, readings: selected))
                }
                return .init(content: content)
            }
            guard ["plan_play_session", "get_recorded_wallet", "get_home_crop_bids", "find_seed_listings", "find_shop_stock", "get_shop_stock_changes", "check_price_watches", "change_price_watch", "compare_neighbor_rosters",
                   "plan_neighbor_round", "set_neighbor_visited", "list_neighbor_visits", PlayGoalTools.list.name, PlayGoalTools.addTask.name, PlayGoalTools.setTask.name, PlayGoalTools.change.name].contains(request.name) || request.arguments?.isEmpty != false else {
                throw MCPError.invalidParams("This operation uses the selected planet and takes no arguments.")
            }
            var answer: String
            var collection: CollectionVisit?
            var wantedCategory: CollectionNote.Category?
            var priceChange: Date?
            var linkedGoals: [PlayGoal] = []
            var answerCards: [AnswerCard] = []
            let names = await gradeReader.displayNames()
            switch request.name {
            case "get_recorded_wallet":
                guard scope.role != nil else { throw MCPError.invalidParams("Open a planet first.") }
                let args = request.arguments ?? [:]
                guard args.keys.allSatisfy({ ["language", "target_dough"].contains($0) }) else {
                    throw MCPError.invalidParams("Give the game language or a target Dough amount.")
                }
                var target: Int?
                if let value = args["target_dough"] {
                    guard case .int(let amount) = value, amount >= 0 else {
                        throw MCPError.invalidParams("Give a nonnegative whole Dough amount.")
                    }
                    target = amount
                }
                let language = try CatalogueLanguage.read(args["language"])
                let plan = try await goals.read(scope)
                let now = Date.now
                let counts = plan.doughCounts
                let houses = try await HouseAffordability.load(using: gradeReader, language: language)
                func wallet(copy: AdviceLanguage) -> String {
                    let unit = GameMoney.name("Dough", language: language)
                    let history: [String]
                    if target == nil, counts.count == 1, let last = plan.dough {
                        history = [FarmingLookup.balanceReport(last, currency: unit, copy: copy)]
                    } else {
                        let outlook = DoughOutlook(counts: counts, target: target, at: now, currency: unit,
                                                   dateLabel: copy.stamp, copy: copy)
                        history = [outlook.report] + counts.map { FarmingLookup.balanceReport($0, currency: unit, copy: copy) }
                    }
                    let upgrades = houses.lines(counts: counts, language: language, at: now, copy: copy)
                    return history.joined(separator: "\n") + "\n\n" + upgrades.joined(separator: "\n")
                }
                answer = wallet(copy: .tool)
                if showTranslatedCards {
                    presentation.text = wallet(copy: .player)
                }
            case "check_price_watches":
                func samplePrefix(_ copy: AdviceLanguage) -> String {
                    sampleDate == nil ? "" : copy.tools("Sample prices at the time of the reading.") + "\n"
                }
                let report: (text: String, display: String?)
                if let args = request.arguments, !args.isEmpty {
                    guard let homeShop else { throw MCPError.invalidParams("Open a home shop reading to try a price.") }
                    guard args.count == 2, case .string(let id) = args["item_id"], case .int(let amount) = args["minimum"],
                          let preview = homeShop.priceWatch(itemID: id, minimum: amount) else {
                        throw MCPError.invalidParams("Try a listed grade ID and a positive minimum together, or omit both to check saved targets.")
                    }
                    report = PlayerPassage.answer(showPlayer: showTranslatedCards) { copy in
                        samplePrefix(copy) + copy.tools("Preview only. Saved targets are unchanged.") + "\n"
                            + homeShop.watchReport([preview], at: priceTime, names: names, language: copy)
                    }
                    priceChange = nextChange()
                } else {
                    let plan = try await goals.read(scope)
                    let watches = plan.watches
                    let settings = watches.isEmpty ? nil : await priceNoticeSettings?()
                    let checkedAt = Date.now
                    if homeShop != nil && !watches.isEmpty { priceChange = nextChange() }
                    report = PlayerPassage.answer(showPlayer: showTranslatedCards) { copy in
                        let context = marketContext.isEmpty || copy.isTool || !shopTools.contains { $0.name == request.name }
                            ? "" : copy.tools(marketContext)
                        var text: String
                        if let homeShop {
                            text = samplePrefix(copy) + homeShop.watchReport(watches, at: priceTime, names: names, language: copy)
                        } else if watches.isEmpty {
                            text = copy.tools("No price watches saved on this device.")
                        } else {
                            text = copy.tools("Open a shop display to check bids. Saved targets:") + "\n"
                                + watches.map { $0.label(names: names, copy: copy) }.joined(separator: "\n")
                        }
                        if let settings {
                            let status = watches.map { watch in
                                watch.label(names: names, copy: copy) + " · " + settings.message(for: watch, in: plan, at: checkedAt, language: copy)
                            }
                            text += "\n" + copy.tools("Price notifications") + "\n" + status.joined(separator: "\n")
                            if watches.contains(where: plan.notifies) { text += "\n" + PriceNoticeSettings.timing(copy: copy) }
                        }
                        return context + text
                    }
                }
                answer = report.text
                presentation.setPlayerText(report.display, requested: showTranslatedCards)
            case "change_price_watch":
                guard let args = request.arguments, case .string(let id) = args["item_id"], !id.isEmpty,
                      case .string(let action) = args["action"] else {
                    throw MCPError.invalidParams("Choose an exact grade ID and set or remove.")
                }
                if action == "set", args.count == 3, case .int(let amount) = args["minimum"], amount > 0 {
                    guard let homeShop, homeShop.watchableCrops.contains(where: { $0.itemID == id }) else {
                        throw MCPError.invalidParams("Open a shop display listing this grade to set a target.")
                    }
                    let plan = try await goals.setWatch(itemID: id, minimum: amount, display: homeShop)
                    answer = "Watching \(id) at \(amount) Dough per unit or more. Check again with a fresh display."
                    let label = names.playerMarket(id, fallback: plan.watches.first(where: { $0.itemID == id })?.name ?? id)
                    var display = player.tools("Saved a price watch for %@ at %@ Dough per unit or more. Check again with a fresh display.",
                                               label, player.number(amount))
                        + "\n" + player.tools("Ask me to change the target or remove the watch.")
                    if let priceNoticeSettings, let watch = plan.watches.first(where: { $0.itemID == id }) {
                        let settings = await priceNoticeSettings()
                        answer += "\n" + settings.message(for: watch, in: plan)
                        display += "\n" + settings.message(for: watch, in: plan, language: .player)
                    }
                    if showTranslatedCards { presentation.text = display }
                } else if action == "remove", args.count == 2 {
                    _ = try await goals.setWatch(itemID: id, minimum: nil, display: homeShop)
                    answer = "No price watch remains for \(id)."
                    if showTranslatedCards {
                        presentation.text = player.tools("No price watch remains for %@. To set it again, tell me the price you want.",
                                                         names.playerMarket(id, fallback: id))
                    }
                } else {
                    throw MCPError.invalidParams("Set a positive minimum for a listed grade, or remove by ID without a minimum.")
                }
            case "find_seed_listings", "find_shop_stock":
                guard let homeShop else {
                    answer = noSavedShop
                    if showTranslatedCards { presentation.text = displayMarketContext + player.tools(noSavedShop) }
                    break
                }
                let arguments = request.arguments ?? [:]
                var query = ""
                if !arguments.isEmpty {
                    guard arguments.count == 1, case .string(let value) = arguments["query"],
                          !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw MCPError.invalidParams("Give one item name or ID as query, or omit it for all listings.")
                    }
                    query = value.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                let seeds = homeShop.seedBoard
                let time = sampleDate.map { max($0, seeds?.observedAt ?? $0) } ?? priceTime
                let allStock = request.name == "find_shop_stock"
                let report = allStock ? homeShop.stockReport(query: query, at: time, names: names)
                    : homeShop.seedReport(query: query, at: time, names: names)
                let sampleLabel = allStock ? "Sample shop stock.\n" : "Sample seeds.\n"
                answer = (sampleDate == nil ? "" : sampleLabel) + report
                if showTranslatedCards {
                    let display = allStock ? homeShop.stockReport(query: query, at: time, names: names, copy: .player)
                        : homeShop.seedReport(query: query, at: time, names: names, copy: .player)
                    presentation.text = displayMarketContext + (sampleDate == nil ? "" : player.tools(sampleLabel)) + display
                }
                answerCards = [homeShop.stockCard(query: query, at: time, names: names,
                                                  includesGoods: allStock, sample: sampleDate != nil)]
                if sampleDate == nil {
                    let shelves = allStock ? homeShop.shopShelves : Array(homeShop.shopShelves.prefix(1))
                    let shelfTimes = shelves.flatMap { [$0.observedAt, $0.endsAt] }
                    priceChange = (shelfTimes + [seeds?.observedAt, seeds?.endsAt])
                        .compactMap { $0 }.filter { $0 > priceTime }.min()
                }
            case "get_shop_stock_changes":
                guard let homeShop else {
                    answer = noSavedShop
                    if showTranslatedCards { presentation.text = displayMarketContext + player.tools(noSavedShop) }
                    break
                }
                let prefix = sampleDate == nil ? "" : "Sample shelves.\n"
                let since = try Self.comparisonStart(request.arguments ?? [:])
                let shelves = homeShop.shelfChanges(since: since?.instant, names: names)
                answer = prefix + shelves.map { $0.report(at: priceTime) }.joined(separator: "\n\n") + "\n" + HomeShopReading.stockCoverage
                if showTranslatedCards {
                    let display = homeShop.shelfChanges(since: since?.instant, names: names, copy: .player)
                    presentation.text = displayMarketContext + (prefix.isEmpty ? "" : player.tools(prefix))
                        + display.map { $0.report(at: priceTime, copy: .player) }.joined(separator: "\n\n")
                        + "\n" + HomeShopReading.stockCoverage(copy: .player)
                }
                if sampleDate == nil {
                    priceChange = shelves.flatMap { [$0.observedAt, $0.endsAt] }.compactMap { $0 }.filter { $0 > priceTime }.min()
                }
            case "get_home_crop_bids":
                guard let homeShop else {
                    answer = noSavedShop
                    break
                }
                let arguments = request.arguments ?? [:]
                let prefix = sampleDate == nil ? "" : "Sample prices at the time of the reading.\n"
                priceChange = nextChange()
                if arguments.isEmpty { answer = prefix + homeShop.report(at: priceTime, names: names) }
                else if let harvest = arguments["harvest"] {
                    guard Set(arguments.keys).isSubset(of: ["harvest", "target_dough", "home_only", "skip_buyer_codes", "include_weeks"]),
                          case .bool(let includeWeeks) = arguments["include_weeks"] ?? .bool(false) else {
                        throw MCPError.invalidParams("Supply 1 to 100 harvest stacks and an optional Dough target.")
                    }
                    let target = try Self.doughTarget(arguments["target_dough"])
                    let stacks = try CropBagTools.harvestStacks(harvest)
                    let travel = try CropBagTools.travel(arguments)
                    let advice = homeShop.harvestAdvice(stacks, at: priceTime, targetDough: target, travel: travel, names: names)
                    let sale = advice.text
                    if let card = advice.card(samplePrices: sampleDate != nil) { answerCards = [card] }
                    if showTranslatedCards, !answerCards.isEmpty,
                       let card = homeShop.harvestAdvice(stacks, at: priceTime, targetDough: target, travel: travel,
                                                       names: names, language: .player)
                        .card(samplePrices: sampleDate != nil, language: .player) {
                        presentation.cards = [card]
                    }
                    var weeks = ""
                    if includeWeeks && !samplePrices {
                        let crops = stacks.map { stack in
                            homeShop.bids.first { $0.itemID == stack.crop }?.name ?? stack.crop
                        }
                        weeks = try await ShoppingLookup.saleWeeks(crops, reader: gradeReader, role: scope.role)
                    }
                    answer = prefix + sale + weeks
                }
                else {
                    guard arguments.count == 1, case .int(let units) = arguments["crop_units"], units > 0 else {
                        throw MCPError.invalidParams("Supply a positive whole number of units for one crop.")
                    }
                    answer = prefix + homeShop.report(at: priceTime, units: units, names: names)
                }
            case PlayGoalTools.tasks.name:
                let plan = try await goals.read(scope)
                answer = plan.checklist?.report ?? "No checklist saved in this plan. Select tasks in Daily tasks and choose Save checklist."
                if showTranslatedCards {
                    if let checklist = plan.checklist {
                        let gameLanguage = GameLanguage.selected
                        let catalogue = try await DailyGuide.displayCatalogue(using: gradeReader, gameLanguage: gameLanguage)
                        presentation.text = checklist.playerReport(catalogue: catalogue, gameLanguage: gameLanguage)
                    } else {
                        presentation.text = player.tools(answer)
                    }
                }
            case PlayGoalTools.addTask.name, PlayGoalTools.setTask.name:
                let gameLanguage = GameLanguage.selected
                let catalogue = showTranslatedCards
                    ? try await DailyGuide.displayCatalogue(using: gradeReader, gameLanguage: gameLanguage) : nil
                let report = if request.name == PlayGoalTools.addTask.name {
                    try await PlayGoalTools.addCounter(request.arguments ?? [:], journal: goals, scope: scope,
                                                       catalogue: catalogue, gameLanguage: gameLanguage)
                } else {
                    try await PlayGoalTools.setCheckmark(request.arguments ?? [:], journal: goals, scope: scope,
                                                        catalogue: catalogue, gameLanguage: gameLanguage)
                }
                answer = report.text
                if showTranslatedCards { presentation.text = report.display }
            case PlayGoalTools.list.name:
                let plan = try await goals.read(scope)
                (answer, linkedGoals) = try PlayGoalTools.listGoals(request.arguments ?? [:], plan: plan,
                                                                     onPlanet: scope.role != nil, includeMoveIn: deviceMoveIn, names: names)
                if showTranslatedCards {
                    var vignetteNames: [String: String] = [:]
                    let gameLanguage = GameLanguage.selected
                    if gameLanguage != .eng, plan.goals.contains(where: {
                        $0.setup?.referenceURL == ReferenceTable.source("vignettes") && $0.setup?.referenceName == $0.title
                    }) {
                        let table = try? await gradeReader.referenceTable("vignettes", language: gameLanguage.rawValue)
                        try Task.checkCancellation()
                        vignetteNames = table?.vignetteDisplayNames ?? [:]
                    }
                    presentation.text = try PlayGoalTools.listGoals(request.arguments ?? [:], plan: plan, onPlanet: scope.role != nil,
                        includeMoveIn: deviceMoveIn, names: names, copy: .player, vignetteNames: vignetteNames).text
                }
            case PlayGoalTools.change.name:
                let goal = try await PlayGoalTools.apply(request.arguments ?? [:], journal: goals, scope: scope, recipes: recipes, names: names)
                linkedGoals = [goal]
                answer = PlayGoalTools.describe(goal, names: names)
                if showTranslatedCards {
                    presentation.text = PlayGoalTools.describe(goal, names: names, copy: .player) + "\n"
                        + PlayGoalTools.changeGuidance(request.arguments ?? [:])
                }
            case "plan_play_session":
                let arguments = request.arguments ?? [:]
                guard arguments.keys.allSatisfy({ $0 == "available_minutes" || $0 == "first_goal_id" ||
                                                  $0 == "skip_goal_ids" || $0 == "visit_estimates" ||
                                                  $0 == "prioritize_reward" || $0 == "subgroup_counts" || $0 == "language" ||
                                                  (scope.role != nil && ["collection_focus", "reserve_goal_ids", "lowest_favor_first"].contains($0)) }) else {
                    throw MCPError.invalidParams("Choose arguments available for this plan.")
                }
                let minutes = try Self.visitMinutes(arguments["available_minutes"])
                let plan = try await Self.visitPlan(goals.read(scope), estimates: arguments["visit_estimates"])
                var focus = plan.collectionFocus ?? .nearestFinish
                if let value = arguments["collection_focus"] {
                    guard case .string(let name) = value, let chosen = CollectionFocus(rawValue: name) else {
                        throw MCPError.invalidParams("Use nearest_finish or least_complete for collection_focus.")
                    }
                    focus = chosen
                }
                let skipped = try Self.openGoalIDs(arguments["skip_goal_ids"], in: plan)
                let first = try Self.firstGoal(arguments["first_goal_id"], in: plan)
                let reserved = try CropBagTools.reservations(arguments["reserve_goal_ids"], in: plan)
                let agenda = plan.agenda(availableMinutes: minutes, skipping: skipped, firstGoalID: first,
                                         reserveGoalIDs: reserved)
                collection = progress?.unfinished(focus).first
                wantedCategory = plan.nextWanted(for: collection)?.category
                let lowest = try Self.lowestFavor(arguments["lowest_favor_first"])
                let language = try CatalogueLanguage.read(arguments["language"])
                let visitNames = language == names.code ? names : await gradeReader.displayNames(GameLanguage(rawValue: language) ?? .eng)
                let rewardCounts = try OmnidexLookup.counts(arguments["subgroup_counts"])
                var rewardFirst = scope.role != nil && plan.prioritizeReward == true
                if let value = arguments["prioritize_reward"] {
                    guard case .bool(let flag) = value else { throw MCPError.invalidParams("Use true or false for prioritize_reward.") }
                    guard flag || rewardCounts.isEmpty else {
                        throw MCPError.invalidParams("Omit subgroup_counts when skipping reward advice.")
                    }
                    rewardFirst = flag
                }
                if !rewardCounts.isEmpty { rewardFirst = true }
                let advice = Self.firstMoveAdvice(plan: plan, agenda: agenda, visit: collection, focus: focus,
                                                  rosterCard: rosterCard, interactiveRows: false, lowestFavorFirst: lowest,
                                                  includeCollectionLine: true, names: visitNames)
                var moves = advice.lines(names: visitNames)
                // The card files each addition where a player looks for it. The words keep their order.
                var extras = AnswerCard.VisitExtras()
                var shown = AnswerCard.VisitExtras()
                let player = AdviceLanguage.player
                if rewardFirst {
                    let reward = await OmnidexLookup.priorityMove(role: scope.role, readings: selected, counts: rewardCounts,
                                                                  reader: gradeReader, saved: plan, packing: agenda.packingGoals,
                                                                  recipes: recipes,
                                                                  language: language, sample: samplePrices, display: showTranslatedCards)
                    if let move = reward.move {
                        moves.insert(move, at: 0)
                        extras.lead.append(move)
                        if let display = reward.display { shown.lead.append(display) }
                    }
                    if let reason = reward.reason {
                        extras.note("Reward priority · " + reason, in: &moves)
                        if let display = reward.display { shown.notes.append(display) }
                    }
                }
                if let choice = Self.firstChoiceAdvice(first, in: agenda, names: visitNames) {
                    extras.note(choice.text, in: &moves)
                    if let goal = choice.deferred { linkedGoals = [goal] }
                    if showTranslatedCards, let choice = Self.firstChoiceAdvice(first, in: agenda, names: visitNames, language: .player) {
                        shown.notes.append(choice.text)
                    }
                }
                let offer = plan.bookmarkOffer(in: agenda, preferring: first, names: visitNames)
                if let offer, !agenda.selected.contains(where: { $0.id == offer.goal.id }) {
                    extras.note("Resume “\(visitNames.goal(offer.goal))”? " + offer.preview + PlayGoalTools.playerNotes(offer.goal), in: &moves)
                    linkedGoals = [offer.goal]
                    if showTranslatedCards, let display = plan.bookmarkOffer(in: agenda, preferring: first, names: visitNames, language: .player) {
                        shown.notes.append(player.tools("Resume “%@”? %@", visitNames.playerGoal(display.goal), display.preview)
                                           + PlayGoalTools.playerNotes(display.goal, language: .player))
                    }
                }
                if !agenda.skipped.isEmpty {
                    extras.caution("Skipped this visit: " + agenda.skipped.map(visitNames.goal).joined(separator: ", "), in: &moves)
                    shown.cautions.append(player.tools("Skipped this visit: %@", player.names(agenda.skipped.map(visitNames.playerGoal))))
                }
                if !agenda.needsEstimate.isEmpty {
                    extras.caution("Needs an estimate: " + agenda.needsEstimate.map(visitNames.goal).joined(separator: ", "), in: &moves)
                    shown.cautions.append(player.tools("Needs an estimate: %@", player.names(agenda.needsEstimate.map(visitNames.playerGoal))))
                }
                if !agenda.outsideBudget.isEmpty {
                    extras.caution("Outside this budget: " + agenda.outsideBudget.map(visitNames.goal).joined(separator: ", "), in: &moves)
                    shown.cautions.append(player.tools("Outside this budget: %@", player.names(agenda.outsideBudget.map(visitNames.playerGoal))))
                }
                if let budget = minutes ?? plan.minutes {
                    for goal in agenda.outsideBudget where goal.id != offer?.goal.id && (goal.minutes ?? .max) <= budget {
                        if let preview = plan.firstChoicePreview(goal.id, in: agenda, names: visitNames) {
                            extras.note("Start with “\(visitNames.goal(goal))”? " + preview, in: &moves)
                            if showTranslatedCards,
                               let display = plan.firstChoicePreview(goal.id, in: agenda, names: visitNames, language: .player) {
                                shown.notes.append(player.tools("Start with “%@”? %@", visitNames.playerGoal(goal), display))
                            }
                        }
                    }
                }
                for option in agenda.otherVisits {
                    let keep = agenda.selected.isEmpty ? "" : " and keep scheduled goals"
                    extras.note("“\(visitNames.goal(option.goal))” needs \(option.minutes) minutes total to fit\(keep).", in: &moves)
                    let label = visitNames.playerGoal(option.goal)
                    shown.notes.append(agenda.selected.isEmpty
                        ? player.toolsCount("“%2$@” fits if you have %1$lld minutes in all.", option.minutes, label)
                        : player.toolsCount("Keep the scheduled goals and add “%2$@” with %1$lld minutes in all.", option.minutes, label))
                }
                if scope == .personal, let homeShop, !plan.watches.isEmpty {
                    let matches = homeShop.watchReport(plan.watches, at: priceTime, matchesOnly: true, names: visitNames)
                    priceChange = matches.isEmpty ? nextChange() : nextChange(minutes: minutes ?? plan.minutes, agenda: agenda)
                    if !matches.isEmpty {
                        let prefix = sampleDate == nil ? "" : "Sample prices\n"
                        extras.samplePrices = sampleDate != nil
                        extras.pricesChange = priceChange
                        shown.samplePrices = extras.samplePrices
                        shown.pricesChange = priceChange
                        let display = showTranslatedCards
                            ? homeShop.watchReport(plan.watches, at: priceTime, matchesOnly: true, names: visitNames, language: .player) : ""
                        if let lead = homeShop.watchLead(at: priceTime, minutes: minutes ?? plan.minutes,
                                                        agenda: agenda, watches: plan.watches, names: visitNames) {
                            moves.insert(prefix + lead + "\n" + matches, at: 0)
                            extras.lead.insert(lead + "\n" + matches, at: 0)
                            if showTranslatedCards, let lead = homeShop.watchLead(at: priceTime, minutes: minutes ?? plan.minutes,
                                agenda: agenda, watches: plan.watches, names: visitNames, language: .player) {
                                shown.lead.insert(lead + "\n" + display, at: 0)
                            }
                        } else {
                            moves.append(prefix + matches)
                            extras.notes.append(matches)
                            if showTranslatedCards { shown.notes.append(display) }
                        }
                    }
                }
                if shopUnavailable {
                    extras.caution("Couldn’t read the saved Starmigo display. Open Home crop bids to check it.", in: &moves)
                    shown.cautions.append(player.tools("Couldn’t read the saved Starmigo display. Open Home crop bids to check it."))
                }
                let counted = scope.role == nil ? nil
                    : (plan.recordedIngredients.filter { !$0.itemID.hasPrefix("currency.") } + plan.cropBag)
                        .filter { $0.observedAt <= priceTime }.map(\.observedAt).max()
                if let counted {
                    let bag = "Counted bag saved · \(counted.ISO8601Format()). I can check what you can cook, "
                        + "which furniture is worth crafting for Dough, or what gifts you can bring."
                    moves.insert(bag, at: min(1, moves.count))
                }
                if advice.needsPublicBrief, extras.lead.isEmpty, !samplePrices {
                    let chosen = showTranslatedCards && arguments["language"] == nil ? GameLanguage.selected
                        : GameLanguage(rawValue: language) ?? .eng
                    let brief = await TodayBrief.load(using: gradeReader, language: chosen, at: priceTime)
                    try Task.checkCancellation()
                    let publicLines = brief.rows(copy: .tool).map(\.line)
                    moves.insert(contentsOf: publicLines, at: 0)
                    let filed = brief.rows(copy: .tool).map(\.lines)
                    extras.lead = Array(filed.prefix(1))
                    extras.notes.insert(contentsOf: filed.dropFirst(), at: 0)
                    if let status = brief.status(copy: .tool) { extras.caution(status, in: &moves) }
                    if showTranslatedCards {
                        let display = brief.rows().map(\.lines)
                        shown.lead = Array(display.prefix(1))
                        shown.notes.insert(contentsOf: display.dropFirst(), at: 0)
                        if let status = brief.status() { shown.cautions.append(status) }
                    }
                }
                answer = moves.joined(separator: "\n")
                answerCards = [AnswerCard.visitPlan(advice, agenda: agenda, budget: minutes ?? plan.minutes, collection: collection,
                                          extras: extras, names: visitNames)]
                if showTranslatedCards {
                    let native = Self.firstMoveAdvice(plan: plan, agenda: agenda, visit: collection, focus: focus,
                        rosterCard: rosterCard, interactiveRows: false, lowestFavorFirst: lowest,
                        includeCollectionLine: true, names: visitNames, playerFacing: true, writtenDisplay: true)
                    var displayed = shown.lead + native.lines(names: visitNames, copy: player) + shown.notes + shown.cautions
                    if let counted {
                        displayed.insert(player.tools("Counted bag saved · %@. Ask what you can cook, craft for Dough or bring as gifts.",
                                                      player.stamp(counted)), at: min(1, displayed.count))
                    }
                    presentation.text = displayed.joined(separator: "\n")
                    let cardAdvice = Self.firstMoveAdvice(plan: plan, agenda: agenda, visit: collection, focus: focus,
                        rosterCard: rosterCard, interactiveRows: false, lowestFavorFirst: lowest,
                        includeCollectionLine: true, names: visitNames, playerFacing: true)
                    presentation.cards = [AnswerCard.visitPlan(cardAdvice, agenda: agenda, budget: minutes ?? plan.minutes,
                        collection: collection, extras: shown, names: visitNames, language: .player)]
                }
            case "set_neighbor_visited":
                guard let args = request.arguments, args.keys.allSatisfy(["name", "visited", "note", "visited_on", "visited_at"].contains),
                      case .bool(let visited) = args["visited"],
                      case .string(let supplied) = args["name"] else {
                    throw MCPError.invalidParams("Supply a Neighbor name and whether you visited.")
                }
                let typed = supplied.trimmingCharacters(in: .whitespacesAndNewlines)
                let listed = rosterCard?.roster?.names.first { $0.caseInsensitiveCompare(typed) == .orderedSame }
                let dated = args["visited_at"] != nil || args["visited_on"] != nil
                guard !typed.isEmpty, !typed.contains(where: \.isNewline), dated || listed != nil else {
                    throw MCPError.invalidParams("For today, use a name from the roster. For an earlier visit, include its date.")
                }
                let name = listed ?? typed
                var note: String?
                if let value = args["note"] {
                    guard visited, case .string(let text) = value else {
                        throw MCPError.invalidParams("Add a note only while recording a visit.")
                    }
                    note = text
                }
                if dated {
                    let timing = try Self.visitTime(args)
                    do {
                        let saved = try await goals.setDatedVisit(timing, name: name, visited: visited, note: note, in: scope)
                        answer = saved.map { "Visit recorded for \(name) · \($0.dateLabel)." + ($0.note.map { " Your note: " + $0 } ?? "") }
                            ?? "No visit kept for \(name) · \(timing.description)."
                        if showTranslatedCards {
                            presentation.text = saved.map {
                                player.tools("Visit recorded for %@ · %@. Ask me to remove this visit to take it back.", name, $0.dateLabel(copy: player))
                                    + ($0.note.map { "\n" + player.tools("Your words: %@", $0) } ?? "")
                            } ?? player.tools("No visit is saved for %@ · %@. Tell me the visit date and any note to record it again.",
                                              name, timing.label(copy: player))
                        }
                    } catch PlayGoalJournal.InputError.invalidVisit {
                        throw MCPError.invalidParams("Use a past or current visit and a note of at most \(ReportedVisit.noteLimit) characters.")
                    }
                } else if let note {
                    let plan: PlayGoals
                    do {
                        plan = try await goals.setVisitNote(note, name: name, in: scope)
                    } catch PlayGoalJournal.InputError.invalidVisit {
                        throw MCPError.invalidParams("Keep the visit note to \(ReportedVisit.noteLimit) characters.")
                    }
                    let key = ReportedVisit.nameKey(name)
                    let saved = plan.visits.last { ReportedVisit.nameKey($0.name) == key && Calendar.current.isDateInToday($0.reportedAt) }?.note
                    answer = "Visit recorded for \(name) today." + (saved.map { " Your note: " + $0 } ?? " No note kept.")
                    if showTranslatedCards {
                        presentation.text = player.tools("Today’s visit to %@ is saved. Ask me to remove the visit or correct the note.", name)
                            + (saved.map { "\n" + player.tools("Your words: %@", $0) } ?? "\n" + player.tools("No note was kept."))
                    }
                } else {
                    _ = try await goals.setVisited(visited, name: name, in: scope)
                    answer = visited ? "Visit recorded for \(name) today." : "Cleared today’s visit report and its note for \(name)."
                    if showTranslatedCards {
                        presentation.text = player.tools(visited
                            ? "Today’s visit to %@ is saved. Ask me to remove it to take it back."
                            : "Today’s visit to %@ and its note were removed. Tell me the details to record the visit again.", name)
                    }
                }
            case "list_neighbor_visits":
                guard scope.role != nil else { throw MCPError.invalidParams("Open a planet first.") }
                let args = request.arguments ?? [:]
                let plan = try await goals.read(scope)
                let visits = try Self.visitNotes(args, plan: plan, names: names)
                if showTranslatedCards { presentation.text = try Self.visitNotes(args, plan: plan, names: names, copy: .player) }
                guard let memories, case .string(let name) = args["name"], (args["offset"] ?? .int(0)) == .int(0) else {
                    answer = visits
                    break
                }
                do {
                    let pages = try await JournalSearch.mentioningNeighbor(name, in: scope, memories: memories)
                    let metadata = Metadata(additionalFields: [Self.neighborPagesKey: .array(pages.pages.map { page in
                        .object(["id": .string(page.id.uuidString), "personal": .bool(page.scope == .personal)])
                    })])
                    if let display = presentation.text { presentation.text = pages.display + "\n\n" + display }
                    return .init(content: [.text(text: pages.text + "\n\n" + visits, annotations: nil, _meta: metadata)])
                } catch {
                    try Task.checkCancellation()
                    let unavailable = String(localized: "Journal pages could not be checked.", bundle: .module)
                    answer = visits + "\n\n" + unavailable
                    if let display = presentation.text {
                        presentation.text = display + "\n\n" + player.tools("Journal pages could not be checked.")
                    }
                }
            case "plan_neighbor_round":
                let args = request.arguments ?? [:]
                guard args.keys.allSatisfy(["lowest_favor_first", "gifted_since"].contains) else {
                    throw MCPError.invalidParams("Use lowest_favor_first or an offset-bearing gifted_since timestamp.")
                }
                let lowestFirst = try Self.lowestFavor(args["lowest_favor_first"])
                let giftCutoff: Date?
                if let value = args["gifted_since"] {
                    guard case .string(let stamp) = value, let instant = PlanetReading.instant(stamp) else {
                        throw MCPError.invalidParams("Give the gift round start with a time zone offset.")
                    }
                    giftCutoff = instant
                } else { giftCutoff = nil }
                let plan = try await goals.read(scope)
                func visitRound(copy: AdviceLanguage) -> String {
                    guard let round = NeighborRound(card: rosterCard, reports: plan.visits, goals: plan.goals,
                                                    lowestFavorFirst: lowestFirst) else {
                        return copy.tools("Import a Planet Card with a Neighbor list to plan a visit round.")
                    }
                    if let giftCutoff {
                        return NeighborGiftHistory.roundReport(round, plan: plan, since: giftCutoff, names: names, copy: copy)
                    }
                    var lines = [round.advice(names: names, copy: copy)]
                    if lowestFirst { lines.append(copy.tools("Lowest recorded favor first. Unknown levels last. Ties follow visit history.")) }
                    if round.next == nil { lines.append("\(round.card.source) · \(copy.stamp(round.card.observedAt))") }
                    lines += round.stops.map { stop in
                        let last = stop.lastVisit?.dateLabel(copy: copy) ?? copy.tools("no recorded visit")
                        let label = round.card.roster?.label(for: stop.name, names: names, copy: copy) ?? names.neighbor(named: stop.name)
                        let requests = stop.requestGoals.compactMap { $0.neighborRequest?.summary(copy: copy) }
                        let bond = plan.bondReading(for: [stop.name])?.report(copy: copy)
                        let status = stop.visitedToday ? copy.tools("visited today · ") : ""
                        let heading = (["\(label) · \(status)\(last)", bond].compactMap { $0 } + requests).joined(separator: "\n")
                        if let note = stop.giftNote(names: names, copy: copy) { return heading + "\n" + note }
                        if let hints = stop.giftClues { return heading + "\n" + hints.report(copy: copy) }
                        return heading
                    }
                    let gifts = round.remainingGiftIDs
                    if !gifts.isEmpty {
                        lines.append(copy.tools("Gift check for remaining stops only · matched by name. Check gift availability in game."))
                        let packing = plan.packRecipes([], giftGoals: gifts, names: names, copy: copy)
                        lines.append(packing.report)
                    }
                    if let coverage = rosterCard?.roster?.coverage(copy: copy), !coverage.isEmpty { lines.append(coverage) }
                    return lines.joined(separator: "\n")
                }
                answer = visitRound(copy: .tool)
                if showTranslatedCards { presentation.text = visitRound(copy: .player) }
            case "next_collection_visit":
                let focus = try await goals.read(scope).collectionFocus ?? .nearestFinish
                if let visit = progress?.unfinished(focus).first {
                    collection = visit
                    answer = Self.describe(visit) + " Focus: " + focus.title + "."
                    if showTranslatedCards {
                        presentation.text = AdviceLanguage.player.toolsCount("Open %2$@ in your Omnidex. You have %3$@ of %1$lld discoveries. Observed: %4$@, %5$@. Focus: %6$@.",
                            visit.total, CollectionVisit.playerCategory(visit.category), visit.collected, visit.source, AdviceLanguage.player.stamp(visit.observedAt), focus.playerTitle)
                    }
                } else if let progress, progress.categories.isEmpty {
                    answer = "\(progress.source) · \(progress.observedAt.ISO8601Format())\n" + OmnidexProgress.emptyListNotice
                    if showTranslatedCards {
                        presentation.text = "\(progress.source) · \(player.stamp(progress.observedAt))\n"
                            + player.tools(OmnidexProgress.emptyListNotice)
                    }
                } else {
                    answer = "The saved readings have no unfinished category with both a collected count and a total."
                    if showTranslatedCards {
                        presentation.text = AdviceLanguage.player.tools("The saved readings have no unfinished category with both a collected count and a total.")
                    }
                }
            case "get_resident_roster":
                if let card = selected.first(where: { $0.roster != nil }), let roster = card.roster {
                    func report(copy: AdviceLanguage) -> String {
                        let lines = ["\(card.source) · \(copy.stamp(card.observedAt))"]
                            + roster.names.map { roster.label(for: $0, names: names, copy: copy) } + [roster.coverage(copy: copy)]
                        return lines.filter { !$0.isEmpty }.joined(separator: "\n")
                    }
                    answer = report(copy: .tool)
                    if showTranslatedCards { presentation.text = report(copy: .player) }
                } else {
                    let message = "No saved reading of this planet includes a resident roster. Import a Planet Card with a Neighbor list."
                    answer = message
                    if showTranslatedCards { presentation.text = player.tools(message) }
                }
            case "get_collection_progress":
                let plan = try await goals.read(scope)
                var text: String
                if let progress {
                    let focus = plan.collectionFocus ?? .nearestFinish
                    var lines = ["\(progress.source) · \(progress.observedAt.ISO8601Format())", "Focus: " + focus.title]
                    if progress.categories.isEmpty { lines.append(OmnidexProgress.emptyListNotice) }
                    lines += progress.unfinished(focus).map { "\($0.category.capitalized): \($0.collected) of \($0.total) · \($0.remaining) remaining" }
                    lines += progress.categories.filter { $0.remaining == 0 }.map { "\($0.id.capitalized): \($0.counts) · complete" }
                    lines += progress.categories.filter { $0.remaining == nil }.map { "\($0.id.capitalized): \($0.counts) · cannot rank" }
                    text = lines.joined(separator: "\n")
                } else { text = "No saved reading of this planet reports Omnidex categories." }
                if !plan.omnidexCounts.isEmpty {
                    text += "\nYour reports · Official counts take precedence for the same track.\n"
                    text += plan.omnidexCounts.map(\.line).joined(separator: "\n")
                }
                answer = text
                if showTranslatedCards {
                    presentation.text = Self.collectionProgress(progress, plan: plan)
                }
            case "compare_neighbor_rosters":
                let since = try Self.comparisonStart(request.arguments ?? [:])
                if let role = scope.role, let change = RosterComparison(for: role, in: selected, since: since?.instant) {
                    answer = change.report(names: names)
                    if showTranslatedCards { presentation.text = change.report(names: names, copy: .player) }
                } else {
                    let message = since == nil ? "Save two dated resident lists for this planet to compare their names."
                        : "This planet needs a saved resident list at or before the requested time and another later list."
                    answer = message
                    if showTranslatedCards { presentation.text = AdviceLanguage.player.tools(message) }
                }
            case "latest_planet_reading":
                answer = Self.describe(selected.first)
                if showTranslatedCards { presentation.text = Self.describe(selected.first, copy: .player) }
                let metadata = selected.first.map { Metadata(additionalFields: [Self.latestKey: Self.readingReference($0)]) }
                return .init(content: [.text(text: answer, annotations: nil, _meta: metadata)])
            default:
                throw MCPError.invalidParams("Unknown planet operation.")
            }
            let metadata = Self.replyMetadata(collection?.category, wanted: wantedCategory, priceChange: priceChange, links: linkedGoals,
                                              names: names, cards: answerCards)
            let context = shopTools.contains { $0.name == request.name } ? marketContext : ""
            return .init(content: [.text(text: context + answer, annotations: nil, _meta: metadata)])
        }
        await server.withMethodHandler(CallTool.self) { request in
            var presentation = NativePresentation()
            return try await handle(request, showTranslatedCards: false, resetLanguage: .tool, presentation: &presentation)
        }
        let nativeAdvice: (@Sendable (CallTool.Parameters, inout NativePresentation) async throws -> CallTool.Result)?
        if displayAdviceCards || resetAdviceLanguage == .player {
            nativeAdvice = { request, presentation in
                do {
                    return try await handle(request, showTranslatedCards: useDisplayCards, resetLanguage: resetAdviceLanguage,
                                            presentation: &presentation)
                } catch where useDisplayCards && Self.playerWordedReads.contains(request.name) {
                    try Task.checkCancellation()
                    // Keep the original reading available if a display lookup fails.
                    presentation = NativePresentation(usedOriginal: true)
                    return try await handle(request, showTranslatedCards: false, resetLanguage: resetAdviceLanguage,
                                            presentation: &presentation)
                }
            }
        } else {
            nativeAdvice = nil
        }
        let client = Client(name: "Planet Journal", version: "0.1")
        let (clientSide, serverSide) = await InMemoryTransport.createConnectedPair()
        do {
            try await server.start(transport: serverSide)
            _ = try await client.connect(transport: clientSide)
            return Self(client: client, server: server, scope: scope, readings: readingState, nativeAdvice: nativeAdvice)
        } catch {
            await client.disconnect()
            await server.stop()
            throw error
        }
    }

    private static func describe(_ visit: CollectionVisit) -> String {
        "Open \(visit.category.capitalized) in your Omnidex. You have \(visit.collected) of \(visit.total) discoveries. Source: \(visit.source), \(visit.observedAt.ISO8601Format())."
    }

    /// Keep a time-blocked goal's clues with its explanation. Scheduled goals already show them in the plan.
    public static func firstChoiceAdvice(_ id: UUID?, in agenda: PlayAgenda, interactive: Bool = false,
                                         names: GameNames = .init(), language: AdviceLanguage = .tool)
        -> (text: String, deferred: PlayGoal?)? {
        guard let id, let notice = agenda.firstChoiceNotice(id, names: names, language: language) else { return nil }
        let deferred = agenda.needsEstimate.first { $0.id == id } ?? agenda.outsideBudget.first { $0.id == id }
        let notes = deferred.map { PlayGoalTools.playerNotes($0, interactive: interactive, language: language) } ?? ""
        return (notice + notes, deferred)
    }

    /// First move and chat use the same reward comparison and dish candidates.
    public static func rewardAdvice(scope: PlayGoalScope, readings: [PlanetReading], plan: PlayGoals,
                                    sample: Bool, packing: [PlayGoal]? = nil, playerFacing: Bool = false) async -> String {
        let reply = await OmnidexLookup.priorityMove(role: scope.role, readings: readings, counts: [:],
                                                     reader: .shared, saved: plan, packing: packing ?? plan.agenda().packingGoals,
                                                     language: GameLanguage.selected.rawValue, sample: sample,
                                                     display: playerFacing && AdviceLanguage.player.usesLocalizedProse)
        return reply.display ?? reply.move ?? reply.reason ?? "Check your Omnidex in game."
    }

    /// Ordered advice for this visit. The caller presents deferred goals as text or editable rows.
    public static func firstMoves(plan: PlayGoals, agenda: PlayAgenda, progress: OmnidexProgress?,
                                  focus: CollectionFocus? = nil, rosterCard: PlanetReading? = nil,
                                  interactiveRows: Bool = false) -> [String] {
        let focus = focus ?? plan.collectionFocus ?? .nearestFinish
        return firstMoves(plan: plan, agenda: agenda, visit: progress?.unfinished(focus).first, focus: focus,
                          rosterCard: rosterCard, interactiveRows: interactiveRows)
    }

    /// A day without a time stays a day. Only a timestamp with an offset is an exact visit.
    private static func visitTime(_ args: [String: Value]) throws -> NeighborReportTime {
        if args["visited_on"] == nil, case .string(let stamp) = args["visited_at"],
           let date = PlanetReading.instant(stamp) { return .instant(date) }
        if args["visited_at"] == nil, case .string(let day) = args["visited_on"] {
            let zone = TimeZone.current
            if day == "yesterday", let date = Calendar.current.date(byAdding: .day, value: -1, to: .now) {
                return .day(containing: date, in: zone)
            }
            let timing = NeighborReportTime.day(date: day, timeZone: zone.identifier)
            if timing.dayBounds != nil { return timing }
        }
        throw MCPError.invalidParams("Use either visited_on (yesterday or YYYY-MM-DD) or visited_at with a timezone offset.")
    }

    /// Player visit reports with their notes, newest first. A note is the player's words, not a game record.
    static func visitNotes(_ args: [String: Value], plan: PlayGoals, pageSize: Int = 20, names: GameNames = .init(),
                           copy: AdviceLanguage = .tool) throws -> String {
        guard args.keys.allSatisfy(["name", "offset"].contains) else {
            throw MCPError.invalidParams("Use an optional Neighbor name and offset.")
        }
        var key: String?
        if let value = args["name"] {
            guard case .string(let name) = value, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPError.invalidParams("Use a Neighbor name from this planet.")
            }
            key = ReportedVisit.nameKey(name.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard case .int(let offset) = args["offset"] ?? .int(0), offset >= 0 else {
            throw MCPError.invalidParams("Use an offset of zero or more.")
        }
        let reports = plan.visits.filter { key == nil || ReportedVisit.nameKey($0.name) == key }
            .sorted { $0.reportedAt == $1.reportedAt ? $0.name < $1.name : $0.reportedAt > $1.reportedAt }
        guard !reports.isEmpty else {
            return key == nil ? copy.tools("No visits recorded on this planet.") : copy.tools("No visits recorded for that name on this planet.")
        }
        let page = reports.dropFirst(offset).prefix(pageSize)
        var lines = [copy.tools("Your visit journal · player reports on this device")]
        lines += page.map { visit in
            "\(names.neighbor(named: visit.name)) · \(visit.dateLabel(copy: copy))"
                + (visit.note.map { copy.tools(" · Your note: %@", $0) } ?? copy.tools(" · no note"))
        }
        if page.isEmpty { lines.append(copy.tools("No visits at this offset.")) }
        if offset + page.count < reports.count { lines.append(copy.tools("Next offset: %@.", offset + page.count)) }
        return lines.joined(separator: "\n")
    }

    private static func lowestFavor(_ value: Value?) throws -> Bool {
        guard let value else { return false }
        guard case .bool(let enabled) = value else {
            throw MCPError.invalidParams("Use a boolean for lowest_favor_first.")
        }
        return enabled
    }

    /// Use the same ranked visit for the advice, wanted item and native shortcut.
    public static func firstMoves(plan: PlayGoals, agenda: PlayAgenda, visit: CollectionVisit?,
                                  focus: CollectionFocus, rosterCard: PlanetReading?, interactiveRows: Bool = false,
                                  lowestFavorFirst: Bool = false, includeCollectionLine: Bool = true, names: GameNames = .init()) -> [String] {
        firstMoveAdvice(plan: plan, agenda: agenda, visit: visit, focus: focus, rosterCard: rosterCard,
                        interactiveRows: interactiveRows, lowestFavorFirst: lowestFavorFirst,
                        includeCollectionLine: includeCollectionLine, names: names).lines(names: names)
    }

    /// A scheduled goal retains its identity when rendered as a native row or spoken as text.
    public struct ScheduledVisitMove {
        public let goal: PlayGoal
        public let details: String

        public func text(position: Int, names: GameNames = .init()) -> String {
            let estimate = goal.minutes.map { ", \($0) min" } ?? ""
            return "\(position). \(names.goal(goal)) (your priority \(goal.priority)/5\(estimate))" + details
        }

        fileprivate func playerText(position: Int, names: GameNames) -> String {
            let player = AdviceLanguage.player
            let heading = player.tools("%@. %@ · %@", player.number(position), names.playerGoal(goal),
                                       player.tools("Your priority %@ of 5", player.number(goal.priority)))
            let time = goal.minutes.map { player.tools("%@ min", player.number($0)) } ?? player.tools("Time unknown")
            return heading + " · " + time + details
        }
    }

    /// The plan's ordered goals and the guidance that follows them. Native rows show personal steps separately.
    public struct VisitAdvice {
        public let scheduled: [ScheduledVisitMove]
        public let followUps: [String]
        /// No scheduled or saved action answered the visit, so public guidance can fill that space.
        public let needsPublicBrief: Bool
        fileprivate let personalSteps: [String]
        /// The follow-up that names the next collection, so a card can show it as a step instead of a sentence.
        let collectionLine: String?
        let remainingLine: String?

        /// The advice in the order a model and the offline answer read it.
        func lines(names: GameNames, copy: AdviceLanguage = .tool) -> [String] {
            personalSteps + scheduled.enumerated().map {
                copy == .player ? $0.element.playerText(position: $0.offset + 1, names: names)
                    : $0.element.text(position: $0.offset + 1, names: names)
            } + followUps
        }
    }

    /// Compute evidence and packing guidance once, before choosing how to present the visit.
    public static func firstMoveAdvice(plan: PlayGoals, agenda: PlayAgenda, visit: CollectionVisit?,
                                       focus: CollectionFocus, rosterCard: PlanetReading?, interactiveRows: Bool,
                                       lowestFavorFirst: Bool, includeCollectionLine: Bool, names: GameNames = .init(),
                                       playerFacing: Bool = false, writtenDisplay: Bool = false) -> VisitAdvice {
        let language: AdviceLanguage = playerFacing ? .player : .tool
        let written: AdviceLanguage = writtenDisplay ? language : .tool
        let firstPackingID = agenda.packingGoals.first?.id
        let round = NeighborRound(card: rosterCard, reports: plan.visits, goals: plan.goals,
                                  lowestFavorFirst: lowestFavorFirst)
        let scheduled = agenda.selected.map { goal in
            let gift = goal.giftVisit.map { gift in
                let reminder = round?.visitedToday(forGiftGoal: goal.id) == true
                    ? language.tools("You recorded a visit today. The gift is still open.")
                    : language.tools("Check your bag before setting out.")
                let packing = playerFacing ? names.playerPackingNote(gift) : names.packingNote(gift)
                return "\n" + packing + " " + reminder
            } ?? ""
            let note = PlayGoalTools.playerNotes(goal, interactive: interactiveRows, language: language)
            let setupDetail = goal.setup.map { setup in
                "\n" + (interactiveRows
                    ? language.toolsCount("Check the %1$lld saved setup requirements before starting.", setup.items.count)
                    : setup.comparisonReport(in: plan, copy: written, names: written == .player ? names : .init()))
            } ?? ""
            var details = note + setupDetail + gift
            if goal.id == firstPackingID {
                let packing = plan.packRecipes(agenda.recipeOrders, giftGoals: agenda.giftGoals, names: names)
                details += "\n" + (playerFacing ? packing.playerNextAction : packing.nextAction)
            }
            return ScheduledVisitMove(goal: goal, details: details)
        }
        let task = plan.checklist?.advice(language: language, gameLanguage: names.language)
        let wanted = plan.nextWanted(for: visit)
        var lines: [String] = []
        var needsPublicBrief = false
        var personalSteps: [String] = []
        if !interactiveRows {
            personalSteps = agenda.personalSteps.map { step in
                if step.minutes > 0 { return written.tools("You added: %@ · %@ min.", step.title, written.number(step.minutes)) }
                return written.tools("You added: %@.", step.title)
            }
            if agenda.personalOverage > 0 {
                lines.append(written.toolsCount("Your own steps stay in today’s plan and need %1$lld more minutes than the budget.",
                    agenda.personalOverage))
            }
            if let task { lines.append(task) }
            if let wanted { lines.append(wanted.wantedAdvice(names: names, copy: written)) }
        }
        var collectionLine: String?
        if includeCollectionLine, let visit {
            let line: String
            if playerFacing {
                line = language.toolsCount("Open %2$@ in your Omnidex. You have %3$@ of %1$lld discoveries. Observed: %4$@, %5$@. Time needed is unknown. Focus: %6$@.",
                    visit.total, CollectionVisit.playerCategory(visit.category), visit.collected, visit.source, written.stamp(visit.observedAt), focus.playerTitle)
            } else {
                line = Self.describe(visit) + " Time needed is unknown. Focus: " + focus.title + "."
            }
            lines.append(line)
            collectionLine = line
        }
        if !interactiveRows, let suggestion = round?.additionalVisit(names: names, copy: language) {
            let order = lowestFavorFirst ? language.tools(" Lowest recorded favor first among extra stops. Unknown levels last.") : ""
            lines.append(suggestion + order + language.tools(" Time needed is unknown."))
        }
        if scheduled.isEmpty && personalSteps.isEmpty && lines.isEmpty
            && agenda.personalSteps.isEmpty && visit == nil && task == nil && wanted == nil && round?.additionalStop == nil {
            if let goal = agenda.needsEstimate.first {
                lines.append(playerFacing ? String(localized: "Estimate how long “\(names.playerGoal(goal))” will take to see if it fits.", bundle: .module)
                             : "Estimate how long “\(names.goal(goal))” will take to see if it fits.")
            } else if agenda.outsideBudget.isEmpty {
                if !agenda.skipped.isEmpty {
                    lines.append(playerFacing ? String(localized: "You skipped every open goal for this visit. Bring one back or add another.", bundle: .module)
                                 : "You skipped every open goal for this visit. Bring one back or add another.")
                } else {
                    needsPublicBrief = true
                }
            }
        }
        if !agenda.keptForLater.isEmpty {
            let labels = agenda.keptForLater.map { playerFacing ? names.playerGoal($0) : names.goal($0) }
            lines.append(language.tools("Keeping supplies for later: %@", language.names(labels)))
            if firstPackingID == agenda.keptForLater.first?.id {
                let packing = plan.packRecipes(agenda.recipeOrders, giftGoals: agenda.giftGoals, names: names)
                lines.append(playerFacing ? packing.playerNextAction : packing.nextAction)
            }
        }
        if let longer = agenda.longerVisit {
            let title = playerFacing ? names.playerGoal(longer.goal) : names.goal(longer.goal)
            lines.append(language.toolsCount("With %1$lld more minutes, “%2$@” would be your first scheduled goal (%3$@ min total).", longer.extra, title, longer.minutes, one: "With %1$lld more minute, “%2$@” would be your first scheduled goal (%3$@ min total)."))
        }
        if let addition = agenda.addingGoal {
            let title = playerFacing ? names.playerGoal(addition.goal) : names.goal(addition.goal)
            lines.append(language.toolsCount("With %1$lld minutes in total, keep all scheduled goals and add “%2$@”.", addition.minutes, title))
        }
        let remainingLine = agenda.remainingMinutes.map { remaining in
            playerFacing ? String(localized: "\(remaining) min left after planned goals.", bundle: .module)
                : "\(remaining) min left after planned goals."
        }
        if let remainingLine { lines.append(remainingLine) }
        return VisitAdvice(scheduled: scheduled, followUps: lines, needsPublicBrief: needsPublicBrief, personalSteps: personalSteps,
                           collectionLine: collectionLine, remainingLine: remainingLine)
    }

    private static func collectionProgress(_ progress: OmnidexProgress?, plan: PlayGoals) -> String {
        let copy = AdviceLanguage.player
        let unknown = copy.tools("Unknown")
        var lines: [String]
        if let progress {
            let focus = plan.collectionFocus ?? .nearestFinish
            lines = ["\(progress.source) · \(copy.stamp(progress.observedAt))", copy.tools("Focus: %@", focus.playerTitle)]
            if progress.categories.isEmpty { lines.append(copy.tools(OmnidexProgress.emptyListNotice)) }
            lines += progress.unfinished(focus).map {
                copy.tools("%@: %@ of %@ · %@ remaining", CollectionVisit.playerCategory($0.category),
                           copy.number($0.collected), copy.number($0.total), copy.number($0.remaining))
            }
            for category in progress.categories where category.remaining == 0 || category.remaining == nil {
                let name = CollectionVisit.playerCategory(category.id)
                let have = category.collected.map { copy.number($0) } ?? unknown
                let total = category.total.map { copy.number($0) } ?? unknown
                let template = category.remaining == 0 ? "%@: %@ of %@ · complete" : "%@: %@ of %@ · progress uncertain"
                lines.append(copy.tools(template, name, have, total))
            }
        } else {
            lines = [copy.tools("No saved reading of this planet reports Omnidex categories.")]
        }
        if !plan.omnidexCounts.isEmpty {
            lines.append(copy.tools("Your reports · Official counts take precedence for the same track."))
            lines += plan.omnidexCounts.map {
                copy.tools("%@ · %@ of %@ · Your report · %@", CollectionVisit.playerCategory($0.track),
                           copy.number($0.collected), copy.number($0.total), copy.stamp($0.observedAt))
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func describe(_ reading: PlanetReading?, copy: AdviceLanguage = .tool) -> String {
        if copy == .player {
            guard let reading else { return copy.tools("There are no saved readings for this planet.") }
            var lines = ["\(reading.source) · \(copy.stamp(reading.observedAt))"]
            if let name = reading.planetName { lines.append(copy.tools("Planet: %@", name)) }
            if let name = reading.galaxyName { lines.append(copy.tools("Galaxy: %@", name)) }
            if let date = reading.activity.registeredAt { lines.append(copy.tools("Registered: %@", copy.stamp(date))) }
            if let date = reading.activity.lastLoginAt { lines.append(copy.tools("Last login reported: %@", copy.stamp(date))) }
            if let online = reading.activity.onlineAtObservation {
                lines.append(copy.tools(online
                    ? "The player was online when checked. Current status unknown."
                    : "The player was offline when checked. Current status unknown."))
            }
            if reading.emptyCategoryList { lines.append(copy.tools(OmnidexProgress.emptyListNotice)) }
            if let progress = reading.recordCardOmnidexProgress {
                lines.append(copy.tools("Record card · Omnidex progress: %@", progress))
            }
            if reading.counters.isEmpty { lines.append(copy.tools("This reading includes no recognized progress counters.")) }
            for (key, value) in reading.counters.sorted(by: { $0.key < $1.key }) {
                lines.append(copy.tools("%@: %@", PlanetReading.playerCounterLabel(key), copy.number(value)))
            }
            return lines.joined(separator: "\n")
        }
        guard let reading else { return "There are no saved readings for this planet." }
        var lines = ["\(reading.source) · \(reading.observedAt.ISO8601Format())"]
        if let name = reading.planetName { lines.append("Planet: \(name)") }
        if let name = reading.galaxyName { lines.append("Galaxy: \(name)") }
        if let date = reading.activity.registeredAt { lines.append("Registered: \(date.ISO8601Format())") }
        if let date = reading.activity.lastLoginAt { lines.append("Last login reported: \(date.ISO8601Format())") }
        if let online = reading.activity.onlineAtObservation {
            lines.append("At observation only: \(online ? "online" : "offline"). Current status unknown.")
        }
        if reading.emptyCategoryList { lines.append(OmnidexProgress.emptyListNotice) }
        if let progress = reading.recordCardOmnidexProgress {
            lines.append("Record card · Omnidex progress: \(progress)")
        }
        if reading.counters.isEmpty {
            lines.append("This reading includes no recognized progress counters.")
        } else {
            for (key, value) in reading.counters.sorted(by: { $0.key < $1.key }) {
                lines.append("\(PlanetReading.counterLabel(key)): \(value)")
            }
        }
        return lines.joined(separator: "\n")
    }

    static func comparisonStart(_ arguments: [String: Value]) throws -> (stamp: String, instant: Date)? {
        if arguments.isEmpty { return nil }
        guard arguments.count == 1, case .string(let stamp) = arguments["since"], let since = PlanetReading.instant(stamp) else {
            throw MCPError.invalidParams("Give since as a timestamp with a time zone, such as 2026-01-03T10:00:00Z.")
        }
        return (stamp, since)
    }

    public func close() async {
        await client.disconnect()
        await server.stop()
    }
}

extension LocalPlanetSession.Reply {
    /// Native shortcuts with a plain text result have no navigation or price metadata.
    public init(operation: String, text: String) {
        self.init(operation: operation, text: text, collection: nil, wantedCategory: nil, search: nil,
                  nextOffset: nil, outing: nil, sighting: nil, priceCheck: nil, observations: [], goal: nil,
                  matchingBag: nil, pageIDs: [], journalPageLinks: [], placeStoryPageID: nil, placeStoryName: nil, pageSavedAt: nil, book: nil,
                  cards: [], localizedCards: [], localizedText: nil)
    }
}
