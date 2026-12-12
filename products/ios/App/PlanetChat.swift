import PlanetCore
import PlanetTools
import SwiftUI
#if canImport(FoundationModels)
import FoundationModels
#endif

struct PlanetChat: View {
    let scope: PlayGoalScope
    let cards: [PlanetReading]
    let goals: PlayGoalJournal
    var sample = false

    var body: some View {
        Group {
            #if canImport(FoundationModels)
            if #available(iOS 26, *) {
                DevicePlanetChat(scope: scope, cards: cards, goals: goals, sample: sample)
            } else {
                Text("On-device chat requires iOS 26 or later and Apple Intelligence. Planet questions work offline on this device.").padding()
            }
            #else
            Text("Build with the Foundation Models SDK to use Apple Intelligence. Planet questions are available in this build.").padding()
            #endif
        }.navigationTitle("Planet chat").navigationBarTitleDisplayMode(.inline)
    }
}

#if canImport(FoundationModels)
@available(iOS 26, *)
private actor JournalEvidence {
    private var answers: [String] = []
    func record(_ answer: String) {
        if !answers.contains(answer) { answers.append(answer) }
    }
    func take() -> [String] {
        defer { answers.removeAll() }
        return answers
    }
}

@available(iOS 26, *)
private struct ReadPlanetJournal: FoundationModels.Tool {
    let name = "read_planet_journal"
    let description: String
    let session: LocalPlanetSession
    let operations: Set<String>
    let evidence: JournalEvidence

    @Generable struct CropStack {
        @Guide(description: "Crop name or exact market grade ID supplied by the player.") var crop: String
        @Guide(description: "Number of units the player specified for this stack.") var quantity: Int
    }

    @Generable
    struct Arguments {
        @Guide(description: "The exact operation ID from the tool description.")
        var operation: String
        @Guide(description: "For plan_play_session only: the player's available minutes for this visit, if specified.")
        var availableMinutes: Int?
        @Guide(description: "For plan_play_session on a planet only. If requested, use nearest_finish for fewest discoveries left or least_complete for lowest fraction collected.")
        var collectionFocus: String?
        @Guide(description: "For compare_planet_readings or compare_neighbor_rosters, the start of the player's requested interval as an ISO timestamp with time zone. Omit to compare the latest two readings.")
        var since: String?
        @Guide(description: "For get_home_crop_bids only: the player's quantity of a single crop to value at the dated unit bids.")
        var cropUnits: Int?
        @Guide(description: "For get_home_crop_bids only: the player's harvest stacks for a single buyer trip. Omit cropUnits when using harvest.")
        var harvest: [CropStack]?
        @Guide(description: "For plan_bag_sale only, use the exact market item ID in crop and the units the player wants to keep in quantity. Omit to price all recorded surplus.")
        var reserves: [CropStack]?
    }

    func call(arguments: Arguments) async throws -> String {
        guard operations.contains(arguments.operation) else {
            return "Choose an available operation: " + operations.sorted().joined(separator: ", ")
        }
        var keep: [String: Int]?
        if let reserves = arguments.reserves {
            var quantities: [String: Int] = [:]
            for stack in reserves {
                guard quantities.updateValue(stack.quantity, forKey: stack.crop) == nil else { return "Use one reserve per market item ID." }
            }
            keep = quantities
        }
        let answer = try await session.answer(arguments.operation, availableMinutes: arguments.availableMinutes,
                                               collectionFocus: arguments.collectionFocus, cropUnits: arguments.cropUnits,
                                               harvest: arguments.harvest?.map { HarvestStack(crop: $0.crop, quantity: $0.quantity) }, keep: keep,
                                               since: arguments.since)
        try Task.checkCancellation()
        await evidence.record(answer)
        return answer
    }
}

@available(iOS 26, *)
private struct ChangeCropBag: FoundationModels.Tool {
    let name = "change_crop_bag"
    let description = "Record a player-reported count or forget a count on request. Use a market ID for a crop, or a saved recipe goal ID and the exact catalogue ingredient ID returned by lookup_cooking_recipe."
    let session: LocalPlanetSession
    let evidence: JournalEvidence

    @Generable enum Action: String { case record, forget }
    @Generable struct Arguments {
        var action: Action
        var itemID: String
        var cropName: String?
        var quantity: Int?
        var recipeGoalID: String?
    }

    func call(arguments: Arguments) async throws -> String {
        let result = try await session.changeBag(action: arguments.action.rawValue, itemID: arguments.itemID,
                                                 name: arguments.cropName, quantity: arguments.quantity, recipeGoalID: arguments.recipeGoalID)
        await evidence.record(result)
        return result
    }
}

@available(iOS 26, *)
private struct ReportNeighborVisit: FoundationModels.Tool {
    let name = "set_neighbor_visited"
    let description = "Record or undo today's visit to a listed Neighbor on this planet only when the player says they visited or asks to correct the report."
    let session: LocalPlanetSession
    let evidence: JournalEvidence

    @Generable struct Arguments {
        @Guide(description: "The displayed name from this planet's roster.") var neighbor: String
        @Guide(description: "True to mark visited today, false to undo today's report.") var visited: Bool
    }

    func call(arguments: Arguments) async throws -> String {
        let answer = try await session.setNeighborVisited(arguments.neighbor, visited: arguments.visited)
        await evidence.record(answer)
        return answer
    }
}

@available(iOS 26, *)
private struct LookUpCropGrade: FoundationModels.Tool {
    let name = "lookup_crop_grade"
    let description = "Look up a player's displayed crop name or exact grade ID. Use the returned market item ID when the player asks to record a crop count. Ask which grade they mean when the name is ambiguous."
    let session: LocalPlanetSession
    let evidence: JournalEvidence

    @Generable struct Arguments {
        @Guide(description: "The crop name or exact ID to find in the English harvest table.") var query: String
    }

    func call(arguments: Arguments) async throws -> String {
        let answer = try await session.lookupCropGrade(arguments.query)
        try Task.checkCancellation()
        await evidence.record(answer)
        return answer
    }
}

@available(iOS 26, *)
private struct LookUpNeighbor: FoundationModels.Tool {
    let name = "lookup_neighbor_gifts"
    let description = "Search Miracle Parade by Neighbor name or read a returned slug for gift preferences and birthday."
    let session: LocalPlanetSession
    let evidence: JournalEvidence

    @Generable struct Arguments {
        @Guide(description: "Only the public Neighbor name to search. Omit when using a slug.")
        var query: String?
        @Guide(description: "A Neighbor slug from the catalogue results. Omit for a name search.")
        var slug: String?
    }

    func call(arguments: Arguments) async throws -> String {
        let answer = try await session.lookupNeighbor(query: arguments.query, slug: arguments.slug)
        try Task.checkCancellation()
        await evidence.record(answer)
        return answer
    }
}

@available(iOS 26, *)
private struct PlanNeighborGift: FoundationModels.Tool {
    let name = "plan_neighbor_gift"
    let description = "When the player asks to save a visit, keep their chosen gift in this plan. A new choice replaces the gift for that Neighbor’s open visit."
    let session: LocalPlanetSession
    let evidence: JournalEvidence

    @Generable struct Arguments {
        @Guide(description: "The public Neighbor slug from lookup_neighbor_gifts.") var neighborSlug: String
        @Guide(description: "The catalogue gift ID listed for that Neighbor.") var giftID: String
    }

    func call(arguments: Arguments) async throws -> String {
        let answer = try await session.planGiftVisit(neighborSlug: arguments.neighborSlug, giftID: arguments.giftID)
        await evidence.record(answer)
        return answer
    }
}

@available(iOS 26, *)
private struct LookUpRecipe: FoundationModels.Tool {
    let name = "lookup_cooking_recipe"
    let description = "Look up a recipe by public name or catalogue slug. Use a saved planet goal ID to check its ingredients against the bag offline or price a surplus sale after reserving them."
    let session: LocalPlanetSession
    let evidence: JournalEvidence

    @Generable struct Arguments {
        @Guide(description: "Just the recipe name to search. Omit for a slug lookup.")
        var query: String?
        @Guide(description: "A slug returned by a previous recipe search. Omit for a name search.")
        var slug: String?
        @Guide(description: "For an offline recipe, supply only its goal ID from the current plan’s goal list.")
        var savedGoalID: String?
        @Guide(description: "For a saved planet recipe only: number of crafts to plan.") var crafts: Int?
        @Guide(description: "For a saved planet recipe only: true if the player asks to price the remaining harvest.") var priceSurplus: Bool?
    }

    func call(arguments: Arguments) async throws -> String {
        let answer = try await session.lookupRecipe(query: arguments.query, slug: arguments.slug, savedGoalID: arguments.savedGoalID,
                                                   crafts: arguments.crafts, priceSurplus: arguments.priceSurplus)
        try Task.checkCancellation()
        await evidence.record(answer)
        return answer
    }
}

@available(iOS 26, *)
private struct ChangePlayGoal: FoundationModels.Tool {
    let name = "change_play_goal"
    let description = "Save, finish or reopen a goal when requested by the player. Preserve existing priorities and estimates unless the player changes them. Use a known goal ID when renaming or when titles match several goals."
    let session: LocalPlanetSession
    let evidence: JournalEvidence

    @Generable enum Action: String { case save, finish, reopen }
    @Generable struct Arguments {
        var action: Action
        var title: String
        @Guide(description: "Existing goal ID, only when taken from a journal result.")
        var goalID: String?
        @Guide(description: "Player priority, 1 to 5. Supply only for a save when specified.")
        var priority: Int?
        @Guide(description: "Estimated duration for this goal in minutes, only for a save when specified.")
        var estimatedMinutes: Int?
        @Guide(description: "The player's own note for this goal. Only on save: omit to preserve it, or use an empty string when asked to clear it.")
        var note: String?
        @Guide(description: "Only when asked to keep a recipe with a goal: its slug from Miracle Parade. Omit for ordinary goal edits.")
        var recipeSlug: String?
    }

    func call(arguments: Arguments) async throws -> String {
        try Task.checkCancellation()
        do {
            let goal = try await session.changeGoal(action: arguments.action.rawValue, title: arguments.title,
                                                    id: arguments.goalID, priority: arguments.priority, minutes: arguments.estimatedMinutes,
                                                    recipeSlug: arguments.recipeSlug, note: arguments.note)
            let receipt = "Saved goal: " + goal
            await evidence.record(receipt)
            return receipt
        } catch {
            return "The journal did not confirm this change. Check the current goals before trying again. \(error.localizedDescription)"
        }
    }
}

@available(iOS 26, *)
private struct DevicePlanetChat: View {
    let scope: PlayGoalScope
    let cards: [PlanetReading]
    let goals: PlayGoalJournal
    let sample: Bool
    @State private var connection: LocalPlanetSession?
    @State private var model: LanguageModelSession?
    @State private var evidence = JournalEvidence()
    @State private var messages: [Message] = []
    @State private var draft = ""
    @State private var response: Task<Void, Never>?
    @State private var notice: String?
    @State private var attempt = 0

    private struct Message: Identifiable {
        let id = UUID()
        let speaker: String
        let text: String
        var readings: [String] = []
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(messages) { message in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(message.speaker).font(.caption).foregroundStyle(.secondary)
                                Text(message.text).textSelection(.enabled)
                                if !message.readings.isEmpty {
                                    DisclosureGroup("Journal evidence") {
                                        ForEach(message.readings, id: \.self) { Text($0).font(.footnote).textSelection(.enabled) }
                                    }
                                }
                            }.id(message.id)
                        }
                        if let notice { Text(notice).foregroundStyle(.secondary) }
                        if model == nil && notice != nil { Button("Check availability again") { attempt += 1 } }
                        if model == nil && notice == nil { ProgressView("Opening on-device chat…") }
                        if response != nil { ProgressView("Reading your question…") }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding()
                }
                .onChange(of: messages.last?.id) { latest in
                    if let latest { scroll.scrollTo(latest, anchor: .bottom) }
                }
            }
            if model != nil {
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("Apple Intelligence · On this device").font(.caption).foregroundStyle(.secondary)
                    Text("Catalogue lookups send the recipe or Neighbor name or slug to Miracle Parade.").font(.caption).foregroundStyle(.secondary)
                    TextField("Ask about this planet", text: $draft, axis: .vertical)
                        .textFieldStyle(.roundedBorder).lineLimit(1...4)
                    if let response { Button("Stop response") { response.cancel() } }
                    else { Button("Send", action: send).disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
                }.padding()
            }
        }
        .task(id: attempt) { await connect() }
        .onDisappear {
            response?.cancel()
            if let connection { Task { await connection.close() } }
            connection = nil
            model = nil
        }
    }

    @MainActor
    private func connect() async {
        notice = nil
        switch SystemLanguageModel.default.availability {
        case .unavailable(.deviceNotEligible): notice = "This device doesn’t support Apple Intelligence. You can still use Planet questions."
        case .unavailable(.appleIntelligenceNotEnabled): notice = "Turn on Apple Intelligence in Settings to chat on this device."
        case .unavailable(.modelNotReady): notice = "Apple’s on-device model is still getting ready. Planet questions are available now."
        case .available: break
        default: notice = "Apple Intelligence is currently unavailable. Planet questions are still available."
        }
        guard notice == nil else { return }
        do {
            var shop: HomeShopReading?
            do { shop = sample ? try HomeShopReading.bundledSample() : try await HomeShopJournal.device.read() }
            catch { messages.append(Message(speaker: "Journal", text: "The home shop couldn’t be read. You can still ask about your play plan.")) }
            let opened = try await LocalPlanetSession.open(in: scope, readings: cards, goals: goals, homeShop: shop)
            do {
                let choices = try await opened.questions()
                let catalogue = choices.map { "\($0.id): \($0.detail)" }.joined(separator: "\n")
                try Task.checkCancellation()
                let tool = ReadPlanetJournal(description: "Read a saved observation or recommendation. Available operations:\n" + catalogue,
                                             session: opened, operations: Set(choices.map(\.id)), evidence: evidence)
                let recipes = LookUpRecipe(session: opened, evidence: evidence)
                let change = ChangePlayGoal(session: opened, evidence: evidence)
                let neighbors = LookUpNeighbor(session: opened, evidence: evidence)
                let visit = PlanNeighborGift(session: opened, evidence: evidence)
                let crops = LookUpCropGrade(session: opened, evidence: evidence)
                var tools: [any FoundationModels.Tool] = [tool, change, recipes, neighbors, visit, crops]
                if scope.role != nil {
                    tools.append(ReportNeighborVisit(session: opened, evidence: evidence))
                    tools.append(ChangeCropBag(session: opened, evidence: evidence))
                }
                model = LanguageModelSession(tools: tools, instructions: """
                    Help the player plan a session in their open play plan or on the selected Petit Planet. Use the journal tool for personal facts and goals.
                    Change goals only when the player asks. A time available for this visit is separate from the duration of a goal.
                    Cite the reading and its date when available. Describe unknowns honestly. Category totals cannot identify missing items.
                    Use home shop prices for a planet's bag when the player asks about selling at that shop. It has no planet ID.
                    """)
                connection = opened
            } catch { await opened.close(); throw error }
        } catch { if !Task.isCancelled { notice = "Couldn’t open this planet’s local tools." } }
    }

    @MainActor
    private func send() {
        let prompt = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let model, !prompt.isEmpty, response == nil else { return }
        draft = ""
        notice = nil
        messages.append(Message(speaker: "You", text: prompt))
        response = Task { @MainActor in
            defer { response = nil }
            do {
                _ = await evidence.take()
                let answer = try await model.respond(to: prompt)
                try Task.checkCancellation()
                let readings = await evidence.take()
                messages.append(Message(speaker: "Planet companion", text: answer.content, readings: readings))
            } catch {
                let observed = await evidence.take()
                if !observed.isEmpty { messages.append(Message(speaker: "Journal", text: observed.joined(separator: "\n"))) }
                notice = Task.isCancelled ? "Response stopped." : "Apple Intelligence couldn’t finish this response."
                if draft.isEmpty { draft = prompt }
            }
        }
    }
}
#endif
