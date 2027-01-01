import PlanetCore
import PlanetTools
import SwiftUI

enum AskAlmanacPage {
    case index
    case house(PlanetReading.Role?)
}

private struct AskAlmanacKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (AskAlmanacPage) -> AnyView)? = nil
}

extension EnvironmentValues {
    /// Ask links back to the same Almanac the journal already presents.
    var askAlmanac: (@MainActor @Sendable (AskAlmanacPage) -> AnyView)? {
        get { self[AskAlmanacKey.self] }
        set { self[AskAlmanacKey.self] = newValue }
    }
}

/// The few existing pages and public guide passages an on-device fallback can offer.
struct SproutAnswerDetails {
    enum Page {
        case almanac, house, market, firstMove, cropCare
        case guides(GameGuideSearch?), topic(GameGuideSearch)
        case reference(SproutSignpost.Page)
        case recipe(String?), price(String?), gifts(String?)
        case quickGifts(String)
        case catching(habitat: String?), leaving(CreatureGuide.Season?)
    }

    let pages: [Page]
    var guide: GameGuideSearch.Result?
}

struct SproutAnswerLinks: View {
    @Environment(\.askAlmanac) private var almanac
    let details: SproutAnswerDetails
    let scope: PlayGoalScope
    let cards: [PlanetReading]
    let goals: PlayGoalJournal
    let sample: Bool

    var body: some View {
        if let guide = details.guide {
            if guide.language == .eng && GameLanguage.preferred([PlayerLanguage.identifier]) != .eng {
                Text("These passages are in English.").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(Array(guide.passages.enumerated()), id: \.offset) { entry in
                let passage = entry.element
                Text(passage.title).font(.headline)
                Text(passage.sentences).textSelection(.enabled)
                if !passage.bundledSources.isEmpty {
                    ForEach(passage.bundledSources, id: \.url) { source in
                        Link(source.title, destination: source.url)
                    }
                } else if let source = passage.sourceURL {
                    Link("Read the full guide", destination: source)
                }
            }
        }
        ForEach(Array(details.pages.enumerated()), id: \.offset) { entry in page(entry.element) }
    }

    @ViewBuilder private func page(_ page: SproutAnswerDetails.Page) -> some View {
        switch page {
        case .almanac:
            if let almanac { NavigationLink("Almanac") { almanac(.index) } }
        case .guides(let guide):
            NavigationLink("Game guides") { GameGuidesView(journal: goals, scope: scope, sample: sample, openingOn: guide) }
        case .topic(let topic):
            NavigationLink(topic.title) { GameGuidesView(journal: goals, scope: scope, sample: sample, openingOn: topic) }
        case .cropCare:
            NavigationLink("Crop care") { CropCareView(journal: goals, scope: scope, sample: sample) }
        case .reference(let reference):
            referenceLink(reference)
        case .house:
            NavigationLink("What does the next house cost?") {
                if let almanac { almanac(.house(scope.role)) }
                else { HouseGuideView(planets: [], initial: nil, files: DeviceJournal(.files), cards: .connectedCards) }
            }
        case .market:
            NavigationLink("Market") { HomeShopView() }
        case .firstMove:
            NavigationLink("Plan my next move offline") {
                PlanetQuestions(scope: scope, cards: cards, goals: goals, sample: sample, directAnswer: true)
            }
        case .recipe(let dish):
            NavigationLink("Recipe guide") {
                RecipeGuideView(journal: goals, scope: scope, sample: sample, openingOn: sample ? nil : dish)
            }
        case .price(let item):
            NormalSellPriceLink(bags: nil, item: item ?? "")
        case .gifts(let neighbor):
            NavigationLink("Neighbor gift guide") {
                NeighborGuideView(journal: goals, scope: scope, sample: sample, initialName: sample ? "" : (neighbor ?? ""),
                                  rosterCard: cards.first { $0.roster != nil }, readings: cards)
            }
        case .quickGifts(let slug):
            NavigationLink("Quick gifts") {
                EasyGiftGuideView(journal: goals, scope: scope, initialNeighbor: slug)
            }
        case .catching(let habitat):
            NavigationLink("What can I catch?") {
                CatchGuideView(journal: goals, scope: scope, sample: sample, question: .init(habitat: habitat))
            }
        case .leaving(let season):
            NavigationLink("What can I catch?") {
                CatchGuideView(journal: goals, scope: scope, sample: sample, question: leavingQuestion(season))
            }
        }
    }

    @ViewBuilder private func referenceLink(_ page: SproutSignpost.Page) -> some View {
        switch page {
        case .birthdays:
            NavigationLink("Resident birthdays") { PublicBirthdaysView() }
        case .codes:
            NavigationLink("Redeem codes") { RedeemCodesView() }
        case .calendar:
            NavigationLink("Game calendar") { GameEventCalendarView() }
        case .daily:
            NavigationLink("Daily tasks") { DailyGuideView(journal: goals, scope: scope, sample: sample) }
        case .planting:
            NavigationLink("What should I plant?") { PlantingView(journal: goals, scope: scope, sample: sample) }
        case .clothes:
            NavigationLink("Where do I buy it?") { ShopGuideView(journal: goals, scope: scope) }
            NavigationLink("Plan an outfit") { OutfitPlanView(journal: goals, scope: scope) }
        case .shop:
            NavigationLink("Where do I buy it?") { ShopGuideView(journal: goals, scope: scope) }
        case .pantry:
            NavigationLink("What can I make?") { PantryView(journal: goals, scope: scope, sample: sample) }
        case .evening:
            NavigationLink("What can I catch?") {
                CatchGuideView(journal: goals, scope: scope, sample: sample, question: .init(hour: 21))
            }
        case .reset:
            NavigationLink("Plan before reset") { BeforeResetView(journal: goals, scope: scope, sample: sample) }
        }
    }

    private func leavingQuestion(_ season: CreatureGuide.Season?) -> CatchGuide.Question {
        var question = CatchGuide.Question(season: season)
        question.goneNextSeason = true
        return question
    }
}

/// Both on-device Ask screens use the same local answers.
@MainActor
struct SproutFallback {
    let scope: PlayGoalScope
    let cards: [PlanetReading]
    let goals: PlayGoalJournal
    let sample: Bool
    let gameLanguage: String

    func answer(_ question: String) async -> JournalMessage {
        let language = GameLanguage.preferred([PlayerLanguage.identifier])
        // English is always understood beside the asked language. An English question can still use the chosen game names.
        let catalogueLanguage = language == .eng ? (GameLanguage(rawValue: gameLanguage) ?? language) : language
        guard let intent = SproutSignpost(question, language: language) else {
            return await choices(for: question, language: language, catalogueLanguage: catalogueLanguage)
        }
        if let quickGift = intent.quickGift(in: question, language: language) {
            let neighbor = EasyGifts.localized(quickGift.row.names, language: gameLanguage)
            let pick = quickGift.row.first
            let item = EasyGifts.localized(pick.item, language: gameLanguage)
            let how = EasyGifts.localized(pick.how, language: language.rawValue)
            let why = EasyGifts.localized(pick.why, language: language.rawValue)
            let heading = String(localized: "First pick for \(neighbor)")
            let caution = String(localized: "Check your bag, unlocks and gift availability in the game.")
            var lines = sample ? [String(localized: "Sample planet")] : []
            lines += ["\(heading) · \(item)", pick.evidenceLabel, "\(how) \(why)", caution]
            return message(lines.joined(separator: "\n"), pages: [.quickGifts(quickGift.slug)])
        }
        guard let signpost = await intent.resolvingName(in: question, language: catalogueLanguage) else {
            return await choices(for: question, language: language, catalogueLanguage: catalogueLanguage)
        }
        switch signpost {
        case .journalPrivacy:
            return message(String(localized: "Other players can’t see the journal on your phone. Sprout can use pages to help you, except pages marked Just for you. If you share a copy or switch to an online chat provider, what you send is handled separately."))
        case .cannotAct(let action):
            let page: SproutAnswerDetails.Page = action == .crops ? .cropCare :
                .guides(GameGuideSearch.help(for: action, language: language))
            return message(String(localized: "I can’t take actions in the game. This guide can help you do it yourself."),
                           pages: [page])
        case .page(let page):
            return message(String(localized: "This page can help with that."), pages: [.reference(page)])
        case .gifts(let name):
            guard let name else {
                return message(String(localized: "Choose a Neighbor in the gift guide."), pages: [.gifts(nil)])
            }
            return message(String(localized: "The gift guide shows which gifts are listed for this Neighbor."), pages: [.gifts(name)])
        case .market:
            return message(String(localized: "Open the Market to check today’s bids."), pages: [.market])
        case .house:
            return message(String(localized: "The house guide lists the upgrades and their costs."), pages: [.house])
        case .guide(let topic):
            if let guide = try? await CatalogueReader.shared.searchGuides(topic), !guide.passages.isEmpty {
                return message(String(localized: "I found this in the game guides:"), guide: guide)
            }
            return message(String(localized: "I couldn’t find the matching passage right now."), pages: [.guides(topic), .almanac])
        case .recipe(let dish):
            guard let dish else {
                return message(String(localized: "I couldn’t find one matching dish. You can check the recipe guide."),
                               pages: [.recipe(nil)])
            }
            return await lookup(signpost, page: .recipe(dish.title),
                                missing: String(localized: "I couldn’t find one matching dish. You can check the recipe guide."))
        case .recipeIfNamed:
            return await choices(for: question, language: language, catalogueLanguage: catalogueLanguage)
        case .price(let item):
            guard let item else {
                // Without the item list nobody can say whether the game has it.
                let listed = try? await CatalogueReader.shared.normalSellIndex(language: GameLanguage.eng.rawValue)
                return message(listed == nil ? String(localized: "I couldn’t check that selling price.")
                    : String(localized: "I couldn’t match your question to one item in the game. Search for its name here. If nothing comes up, the game probably doesn’t have it."),
                               pages: [.price(nil)])
            }
            return await lookup(signpost, page: .price(item),
                                missing: String(localized: "I couldn’t check that selling price."))
        case .catchNow(let habitat):
            return await lookup(signpost, page: .catching(habitat: habitat),
                                missing: String(localized: "I couldn’t check what’s out right now. Set your game server in the catch guide if it’s missing."))
        case .leaving(let season):
            guard let season else {
                return message(String(localized: "Choose a season in the catch guide to see which creatures are leaving."),
                               pages: [.leaving(nil)])
            }
            return await lookup(signpost, page: .leaving(season),
                                missing: String(localized: "I couldn’t check which creatures are leaving."))
        case .firstMove:
            return await lookup(signpost, page: .firstMove,
                                missing: String(localized: "I couldn’t check your next move here."))
        }
    }

    /// A guess is only offered as a choice. It never stands there as the answer.
    private func choices(for question: String, language: GameLanguage, catalogueLanguage: GameLanguage) async -> JournalMessage {
        var pages: [SproutAnswerDetails.Page] = []
        for suggestion in SproutSignpost.suggestions(for: question, language: language) {
            let named = await suggestion.resolvingName(in: question, language: catalogueLanguage) ?? suggestion
            if let link = page(for: named) { pages.append(link) }
        }
        guard !pages.isEmpty else {
            return message(String(localized: "I couldn’t find one clear answer. Try the Almanac or Game guides."),
                           pages: [.almanac, .guides(nil)])
        }
        return message(String(localized: "I’m not sure what you mean. Maybe one of these helps:"), pages: pages + [.almanac])
    }

    private func page(for signpost: SproutSignpost) -> SproutAnswerDetails.Page? {
        switch signpost {
        case .recipe(let dish): return .recipe(dish?.title)
        case .price(let item): return .price(item)
        case .gifts(let name): return .gifts(name)
        case .catchNow(let habitat): return .catching(habitat: habitat)
        case .leaving(let season): return .leaving(season)
        case .firstMove: return .firstMove
        case .market: return .market
        case .house: return .house
        case .page(let page): return .reference(page)
        case .guide(let topic): return .topic(topic)
        case .journalPrivacy, .cannotAct, .recipeIfNamed: return nil
        }
    }

    private func lookup(_ signpost: SproutSignpost, page: SproutAnswerDetails.Page, missing: String) async -> JournalMessage {
        do {
            try Task.checkCancellation()
            let shop = try? await HomeShopReading.forJournal(sample: sample)
            try Task.checkCancellation()
            let session = try await LocalPlanetSession.open(in: scope, readings: cards, goals: goals, homeShop: shop,
                samplePrices: sample, displayAdviceCards: true,
                catchServer: { [scope, sample] in sample ? nil : GameServerChoice.saved(for: scope) })
            let reply = try? await session.ownAnswer(to: signpost, language: gameLanguage)
            await session.close()
            if let reply {
                return message(reply.displayCards.isEmpty ? reply.displayText : "", pages: [page], reply: reply)
            }
        } catch {
            // The existing guide remains available even when the lookup could not open.
        }
        return message(missing, pages: [page])
    }

    private func message(_ text: String, pages: [SproutAnswerDetails.Page] = [],
                         guide: GameGuideSearch.Result? = nil, reply: LocalPlanetSession.Reply? = nil) -> JournalMessage {
        JournalMessage(speaker: "Sprout", text: text, readings: reply.map { [$0] } ?? [],
                       permitsJournalSave: false, sproutAnswer: SproutAnswerDetails(pages: pages, guide: guide))
    }
}

/// The on-device Ask entry when the operating system cannot provide the model.
struct SproutWithoutModel: View {
    @Environment(\.gameNames) private var gameNames
    @FocusState private var draftFocused: Bool
    @State private var messages: [JournalMessage] = []
    @State private var response: Task<Void, Never>?
    @State var draft: String
    let reason: String
    let offlineAnswer: Button<Text>
    let scope: PlayGoalScope
    let cards: [PlanetReading]
    let goals: PlayGoalJournal
    let sample: Bool
    let focusDraftOnOpen: Bool

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if messages.isEmpty {
                            offlineAnswer.buttonStyle(.bordered)
                            if !sample {
                                NavigationLink("Ask Sprout about reminders") { AskSproutRemindersView() }
                            }
                            Text(reason).foregroundStyle(.secondary)
                        }
                        ForEach(messages) { message in
                            JournalMessageRow(message: message, catalogue: nil, busy: response != nil, guidesOnly: false,
                                              scope: scope, cards: cards, goals: goals, sample: sample)
                        }
                        if response != nil { ProgressView("Reading your question…") }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
                .onChange(of: messages.last?.id) { _ in scroll.show(messages.last) }
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                TextField("Ask about this planet", text: $draft, axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(1...4)
                    .focused($draftFocused)
                    .accessibilityIdentifier("planet-chat-draft")
                Button("Send", action: send)
                    .disabled(response != nil || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding()
        }
        .task { if focusDraftOnOpen && messages.isEmpty { draftFocused = true } }
        .onDisappear { response?.cancel() }
    }

    private func send() {
        let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, response == nil else { return }
        draftFocused = false
        draft = ""
        messages.append(JournalMessage(speaker: "You", text: question, permitsJournalSave: false))
        response = Task { @MainActor in
            defer { response = nil }
            let fallback = SproutFallback(scope: scope, cards: cards, goals: goals, sample: sample, gameLanguage: gameNames.code)
            let answer = await fallback.answer(question)
            if !Task.isCancelled { messages.append(answer) }
        }
    }
}
