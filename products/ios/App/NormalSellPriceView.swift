import PlanetCore
import SwiftUI

/// Local journals whose planet bags can appear beside a public price.
struct NormalSellPriceBags {
    let planets: [FirstMoveView.Planet]
    let files: DeviceJournal
    let cards: DeviceJournal
}

/// One public price lookup from either the Market or the Almanac.
struct NormalSellPriceLink: View {
    var bags: NormalSellPriceBags?
    var item = ""

    var body: some View {
        NavigationLink("What does it sell for?") { NormalSellPriceView(bags: bags, item: item) }
            .accessibilityIdentifier("open-normal-sell-price")
    }
}

/// When today's crop prices end. It needs no sign-in and no saved shop.
struct CropPriceTimes: View {
    let bags: NormalSellPriceBags?

    /// Every saved planet on one server, or the server the player picked for a guide.
    private var server: BeforeResetGuide.Server? {
        let servers = Set(bags?.planets.map(\.role.server) ?? [])
        return servers.count == 1 ? servers.first.flatMap { BeforeResetGuide.Server(region: $0) }
            : servers.isEmpty ? GameServerChoice.saved(for: .personal) : nil
    }

    var body: some View {
        TimelineView(.everyMinute) { context in
            Text(BeforeResetGuide.priceChanges(server: server, at: context.date, copy: .player))
                .accessibilityIdentifier("crop-price-times")
        }
    }
}

private struct NormalSellPriceView: View {
    private struct Lookup: Equatable {
        let item: NormalSellIndex.Item
        let language: String
        let attempt: Int
    }

    private struct Answer {
        let lookup: Lookup
        let price: Result<Int?, any Error>
    }

    private struct Bag: Identifiable {
        let id: PlayGoalScope
        let title: String
        let plan: PlayGoals
    }

    let bags: NormalSellPriceBags?
    @Environment(\.gameNames) private var gameNames
    @State private var query = ""
    @State private var picked: NormalSellIndex.Item?
    @State private var index: NormalSellIndex?
    @State private var indexFailure: String?
    @State private var indexAttempt = 0
    @State private var priceAttempt = 0
    @State private var answer: Answer?
    @State private var shop: HomeShopReading?
    @State private var savedBags: [Bag] = []
    @State private var shopUnreadable = false
    @State private var bagUnreadable = false
    @FocusState private var typing: Bool

    init(bags: NormalSellPriceBags?, item: String) {
        self.bags = bags
        _query = State(initialValue: item)
    }

    private var matches: NormalSellIndex.Matches? {
        guard index?.language == gameNames.code else { return nil }
        return index?.matches(query)
    }

    var body: some View {
        let matches = self.matches
        let lookup = (picked ?? matches?.exact).map {
            Lookup(item: $0, language: gameNames.code, attempt: priceAttempt)
        }
        GuidePage(.shopping, title: "What does it sell for?") {
            GuideSection("Look up an item") {
                TextField("Item name", text: $query)
                    .focused($typing)
                    .submitLabel(.search)
                    .onSubmit { typing = false }
                    .onChange(of: query) { _ in picked = nil }
                    .accessibilityIdentifier("normal-sell-query")
            }
            if let lookup { priceSection(lookup) }
            if let matches, let index {
                let choices = matches.items.filter { $0.id != lookup?.item.id }
                if matches.items.isEmpty && lookup == nil {
                    Section {
                        GuideAnswer("Nothing in the game seems to be called “\(query.trimmingCharacters(in: .whitespacesAndNewlines))”") {
                            let date = index.readAt.formatted(.dateTime.year().month().day().locale(PlayerLanguage.locale))
                            Text("No item in the public list has that name. Another spelling may still find it. List read on \(date).")
                                .accessibilityIdentifier("normal-sell-list-date")
                        }
                    }
                    if !index.examples.isEmpty { choiceSection(index.examples, examples: true) }
                } else if !choices.isEmpty {
                    choiceSection(choices, examples: query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } else if let indexFailure {
                Section {
                    Text(indexFailure)
                    Button("Try again") { indexAttempt += 1 }
                }
            } else {
                ProgressView("Opening the public item list…")
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { typing = false }
            }
        }
        .onChange(of: gameNames.code) { _ in picked = nil }
        .task(id: [gameNames.code, String(indexAttempt)]) { await loadIndex(language: gameNames.code) }
        .task(id: lookup) { if let lookup { await loadPrice(lookup) } }
        .task {
            do { shop = try await HomeShopJournal.appDisplay.read() }
            catch { shopUnreadable = true }
        }
        .task { await loadBags() }
    }

    private func choiceSection(_ items: [NormalSellIndex.Item], examples: Bool) -> some View {
        let byName = Dictionary(grouping: items, by: \.name)
        return GuideSection(examples ? "Try one of these" : "Choose an item") {
            ForEach(items) { item in
                Button {
                    picked = item
                    typing = false
                } label: {
                    VStack(alignment: .leading) {
                        Text(displayName(item))
                        if let siblings = byName[item.name], siblings.count > 1 {
                            if let number = item.catalogueNumber,
                               siblings.filter({ $0.catalogueNumber == number }).count == 1 {
                                Text("Catalogue no. \(number)").font(.footnote)
                            } else {
                                Text(item.id).font(.footnote)
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                .accessibilityIdentifier("normal-sell-pick-\(item.id)")
            }
        }
    }

    @ViewBuilder private func priceSection(_ lookup: Lookup) -> some View {
        Section {
            if let answer, answer.lookup == lookup {
                switch answer.price {
                case .success(let price):
                    GuideAnswer(displayName(lookup.item)) {
                        if let price {
                            let amount = price.formatted(.number.locale(PlayerLanguage.locale))
                            let currency = GameMoney.name("Dough", language: lookup.language)
                            Text("\(amount) \(currency) for one").font(.title3.bold())
                                .accessibilityIdentifier("normal-sell-amount")
                            Text("The normal price for one of this kind. Today’s shop or a visiting buyer may pay differently.")
                                .font(.footnote)
                        } else if lookup.item.id.hasPrefix("recipe.") {
                            // A dish has a price range in the public tables. One cook is worth its own ingredients.
                            Text("What a dish brings depends on what goes into it: the normal prices of its ingredients, plus a bonus once you’ve cooked it often.")
                                .accessibilityIdentifier("normal-sell-dish")
                        } else {
                            Text("The public catalogue doesn’t list a normal sell price for this item.")
                        }
                    }
                    if price == nil && lookup.item.id.hasPrefix("recipe.") {
                        NavigationLink("Look at the recipe") { RecipeGuideView(openingOn: lookup.item.name) }
                    }
                case .failure(let error):
                    Text(priceFailure(error))
                    Button("Try again") { priceAttempt += 1 }
                }
            } else {
                ProgressView("Checking the normal price…")
            }
        }
        savedContext(lookup.item)
    }

    @ViewBuilder private func savedContext(_ item: NormalSellIndex.Item) -> some View {
        if let shop, let marketID = item.marketID, let bid = shop.bids.first(where: { $0.itemID == marketID }) {
            GuideSection("Saved shop reading") {
                Text(shop.price(for: bid, language: .player))
                Text("Read on \(shop.observedAt.formatted(.dateTime.locale(PlayerLanguage.locale)))")
                    .font(.footnote)
            }
        } else if shopUnreadable && item.marketID != nil {
            Text("Couldn’t open the saved shop reading.").font(.footnote)
        }
        ForEach(savedBags) { bag in
            if let stack = bag.plan.savedCount(for: item) {
                GuideSection("Bag") {
                    Text(bag.title)
                    let count = stack.quantity.formatted(.number.locale(PlayerLanguage.locale))
                    Text("\(count) counted on \(stack.observedAt.formatted(.dateTime.locale(PlayerLanguage.locale)))")
                    if let warning = bag.plan.countWarning(stack, ingredientID: item.id, ingredientName: item.name, copy: .player) {
                        Text(warning).font(.footnote)
                    }
                }
            }
        }
        if bagUnreadable {
            Text("Couldn’t open the saved Bag counts.").font(.footnote)
        }
    }

    private func loadBags() async {
        guard let bags, !bags.planets.isEmpty else { return }
        let names = await FirstMoveView.Planet.savedNames(for: bags.planets, files: bags.files, cards: bags.cards)
        var saved: [Bag] = []
        var unreadable = false
        for planet in bags.planets {
            guard !Task.isCancelled else { return }
            let journal = planet.origin == .planetCard ? bags.cards : bags.files
            do {
                let scope = PlayGoalScope(journalID: try await journal.journalID(), role: planet.role)
                let plan = try await PlayGoalJournal.device.read(scope)
                saved.append(Bag(id: scope, title: planet.displayTitle(named: names[planet]), plan: plan))
            } catch {
                unreadable = true
            }
        }
        guard !Task.isCancelled else { return }
        savedBags = saved
        bagUnreadable = unreadable
    }

    private func displayName(_ item: NormalSellIndex.Item) -> String {
        guard !item.hasTranslatedName, gameNames.code != "eng" else { return item.name }
        return String(localized: "\(item.name) (game name unconfirmed)")
    }

    private func priceFailure(_ error: any Error) -> String {
        if let issue = error as? CatalogueReader.Failure, case .rateLimited = issue {
            return issue.message(copy: .player)
        }
        return String(localized: "Couldn’t read the public price. Try again when you’re online.")
    }

    private func loadIndex(language: String) async {
        indexFailure = nil
        do {
            let loaded = try await CatalogueReader.shared.normalSellIndex(language: language)
            try Task.checkCancellation()
            index = loaded
        } catch {
            guard !Task.isCancelled else { return }
            indexFailure = String(localized: "Couldn’t open the public item list. Try again when you’re online.")
        }
    }

    private func loadPrice(_ lookup: Lookup) async {
        // A superseded search must not fill the answer for the next item.
        do {
            let price = try await CatalogueReader.shared.normalSellPrice(for: lookup.item, language: lookup.language)
            try Task.checkCancellation()
            answer = Answer(lookup: lookup, price: .success(price))
        } catch {
            guard !Task.isCancelled else { return }
            answer = Answer(lookup: lookup, price: .failure(error))
        }
    }
}
