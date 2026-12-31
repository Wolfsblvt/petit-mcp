import PlanetCore
import SwiftUI

/// “Where do I buy it?” as a page of its own: every shelf, one shelf's prices, one item, or what an amount buys.
/// The planner that answers Sprout fills it, so the two never disagree.
struct ShopGuideView: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    /// One shelf to stay on. The first page lists every shelf.
    var shelf: ShopAnswer.Shelf?

    private enum Goods: String, CaseIterable {
        case anything = "Anything", furniture = "Furniture", clothing = "Clothing", outfits = "Outfits", seeds = "Seeds"

        var kind: String? { self == .anything ? nil : rawValue.lowercased() }

        var title: String {
            switch self {
            case .anything: String(localized: "Anything")
            case .furniture: String(localized: "Furniture")
            case .clothing: String(localized: "Clothing")
            case .outfits: String(localized: "Outfits")
            case .seeds: String(localized: "Seeds")
            }
        }
    }

    /// What the player asked for. Typed fields join it when they are submitted.
    private struct Asked: Equatable {
        var item = ""
        /// Set when the player picked one of several items that share a name.
        var itemID: String?
        var goods = Goods.anything
        var currency = ""
        var amount: Int?
        var saved = false

        var comparing: Bool { amount != nil || saved }
    }

    private struct Run: Equatable {
        let asked: Asked
        let language: String
        let attempt: Int
    }

    @State private var itemDraft = ""
    @State private var amountDraft = ""
    @State private var asked = Asked()
    @State private var head: ShopAnswer?
    @State private var standing: [ShopAnswer.Offer] = []
    @State private var conditional: [ShopAnswer.Offer] = []
    @State private var nextOffset: Int?
    @State private var currencies: [String] = []
    @State private var loadingMore = false
    @State private var failure: String?
    @State private var hint: String?
    @State private var attempt = 0
    @FocusState private var typing: Bool

    init(journal: PlayGoalJournal, scope: PlayGoalScope, shelf: ShopAnswer.Shelf? = nil,
         initialItem: (id: String, name: String)? = nil) {
        self.journal = journal
        self.scope = scope
        self.shelf = shelf
        if let initialItem {
            _itemDraft = State(initialValue: initialItem.name)
            _asked = State(initialValue: Asked(item: initialItem.name, itemID: initialItem.id))
        }
    }

    private var run: Run { Run(asked: asked, language: gameNames.code, attempt: attempt) }

    var body: some View {
        GuidePage(.shopping, title: shelf?.shop ?? String(localized: "Where do I buy it?")) {
            Section {
                TextField("Item name", text: $itemDraft)
                    .submitLabel(.search).focused($typing).onSubmit(apply)
                    .accessibilityIdentifier("shop-item")
                Picker("Kind", selection: $asked.goods) {
                    ForEach(Goods.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if !currencies.isEmpty {
                    Picker("Pay with", selection: $asked.currency) {
                        Text("Any currency").tag("")
                        if !asked.currency.isEmpty && !currencies.contains(asked.currency) { Text(asked.currency).tag(asked.currency) }
                        ForEach(currencies, id: \.self) { Text($0).tag($0) }
                    }
                    .accessibilityIdentifier("shop-currency")
                }
                NumberField(title: String(localized: "Amount to spend"), text: $amountDraft, typing: $typing)
                    .accessibilityIdentifier("shop-amount")
                if scope.role != nil {
                    Toggle("Use the count saved on this planet", isOn: $asked.saved)
                    if asked.saved && asked.amount != nil {
                        Text("Using the amount you typed. Clear it to use the saved count.").font(.footnote)
                    }
                }
                if let hint { Text(hint).foregroundStyle(.secondary) }
                Button("Show offers", action: apply)
                    .buttonStyle(GuideMainButtonStyle())
                    .accessibilityIdentifier("shop-apply")
                if asked != Asked() {
                    Button(shelf == nil ? String(localized: "Show every shop") : String(localized: "Show the whole shelf"), action: clear)
                }
            } header: {
                GuideHeading(shelf == nil ? String(localized: "What are you looking for?") : String(localized: "On this shelf"))
            } footer: {
                Text("Names are matched on this device against the public shop table. An amount is compared with each offer on its own.")
            }
            if let failure {
                Section {
                    Text(failure)
                    Button("Reload") { attempt += 1 }
                }
            }
            if let head {
                if let notice = head.notice(copy: .player) { Text(notice.withPlainDates).font(.footnote) }
                answer(head)
                Section {
                    if shelf == nil {
                        NavigationLink {
                            SeedShoppingLoader(journal: journal, scope: scope)
                        } label: { GuideLinkLabel("Plan seed shopping", symbol: "leaf") }
                    }
                    if !head.giftariumRead { Text(ShopAnswer.giftariumMissing(copy: .player)).font(.footnote) }
                    Link("Miracle Parade · Shops", destination: ReferenceTable.source("shops"))
                    Link("Miracle Parade · Giftarium", destination: ReferenceTable.source("neighbor-services"))
                } footer: {
                    Text(ShopAnswer.caution(copy: .player))
                }
            } else if failure == nil {
                ProgressView("Reading the shop table…")
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { typing = false } }
        }
        .task(id: run) {
            failure = nil
            do {
                let answer = try await read(asked, offset: 0)
                try Task.checkCancellation()
                head = answer
                standing = answer.standing
                conditional = answer.conditional
                nextOffset = answer.nextOffset
                if !answer.currencies.isEmpty && asked.currency.isEmpty { currencies = answer.currencies }
            } catch {
                if !Task.isCancelled { failure = PlayerError.message(error, fallback: "Couldn’t complete this check. Try again.") }
            }
        }
    }

    @ViewBuilder private func answer(_ head: ShopAnswer) -> some View {
        switch head.kind {
        case .shelves(let shelves):
            GuideSection("Shops and shelves") {
                ForEach(shelves) { shelf in
                    NavigationLink {
                        ShopGuideView(journal: journal, scope: scope, shelf: shelf)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(shelf.shop).font(.headline)
                            let currencies = shelf.currencies.formatted(.list(type: .and).locale(PlayerLanguage.locale))
                            Text("\(shelf.listings) listings · \(currencies)").font(.subheadline)
                            ForEach(shelf.cheapest) { lowest in
                                let amount = lowest.amount.formatted(.number.locale(PlayerLanguage.locale))
                                Text(lowest.conditional
                                     ? String(localized: "From \(amount) \(lowest.currency) · \(lowest.name) · temporary")
                                     : String(localized: "From \(amount) \(lowest.currency) · \(lowest.name)"))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            if !head.shopLevels(copy: .player).isEmpty {
                Section { ForEach(head.shopLevels(copy: .player), id: \.self) { Text($0) } }
            }
        case .chooseItem(let choices):
            GuideSection("Which one do you mean?") {
                ForEach(choices) { choice in
                    Button(choice.name) {
                        itemDraft = choice.name
                        asked.item = choice.name
                        asked.itemID = choice.itemID
                    }
                }
            }
        case .chooseCurrency(let options):
            Section {
                ForEach(options, id: \.self) { option in
                    Button(option) { asked.currency = option }
                }
            } header: {
                GuideHeading("Which currency?")
            } footer: {
                Text("An amount buys from one currency at a time.")
            }
        case .noListing:
            Section { Text("No matching listing. Try another name, or clear a choice above.") }
        case .missingItem(let item, let missing):
            Section { missingItem(item, missing) }
        case .noBalance(let currency):
            Section { Text("No \(currency) count is saved for this planet. Type an amount, or count it in your bag first.") }
        case .staleBalance(let currency, let date):
            Section { Text("The \(currency) count dated \(date.withPlainDates) needs a fresh look before shopping. Type an amount, or count it again.") }
        case .offers:
            Section {
                // The count answers the question. The amount it was compared with qualifies it.
                GuideAnswer(matching(head)) {
                    if let budget = head.budget {
                        if let savedAt = budget.savedAt, let source = budget.savedSource(copy: .player) {
                            Text("Saved on this planet · \(budget.amount.formatted()) \(budget.currency)")
                            Text("\(savedAt.formatted(date: .abbreviated, time: .shortened)) · \(source). Check the current balance in game.")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else {
                            Text("Your amount · \(budget.amount.formatted()) \(budget.currency)")
                        }
                    }
                }
                ForEach(head.cheapest) { lowest in
                    let amount = lowest.amount.formatted(.number.locale(PlayerLanguage.locale))
                    Text(lowest.conditional
                         ? String(localized: "Cheapest in \(lowest.currency) · \(lowest.name) · \(amount) · temporary")
                         : String(localized: "Cheapest in \(lowest.currency) · \(lowest.name) · \(amount)"))
                        .font(.subheadline)
                }
                if !head.cheapest.isEmpty {
                    Text("Choose one currency above to see what it buys, cheapest first.").font(.footnote).foregroundStyle(.secondary)
                }
            }
            if !standing.isEmpty {
                GuideSection("Standing offers") { ForEach(standing) { offer($0) } }
            }
            if !conditional.isEmpty {
                Section {
                    ForEach(conditional) { offer($0) }
                } header: {
                    GuideHeading("Temporary or introductory offers")
                } footer: {
                    Text("Check their conditions in game.")
                }
            }
            if nextOffset != nil {
                Button(loadingMore ? String(localized: "Reading more…") : String(localized: "Show more offers"), action: more)
                    .disabled(loadingMore)
                    .accessibilityIdentifier("shop-more")
            }
        }
    }

    private func offer(_ offer: ShopAnswer.Offer) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(offer.name).font(.headline)
            Text("\(offer.price.amount.formatted()) \(offer.price.unit)").font(.body.weight(.semibold)).monospacedDigit()
            Text(([offer.price.shop] + offer.price.terms(copy: .player)).joined(separator: " · "))
                .font(.footnote).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func missingItem(_ item: String, _ missing: ShopAnswer.Missing) -> some View {
        switch missing {
        case .otherShop: Text("This shelf doesn’t list \(item). Go back to search every shop.")
        case .unsold(let name, _): Text("\(name) is in the game, but no listed shop sells it. Look for it in the field, in rewards or in a recipe.")
        case .similar(let names):
            Text("No item is called exactly \(item). Did you mean one of these?")
            ForEach(names, id: \.self) { name in
                Button(name) {
                    itemDraft = name
                    asked.item = name
                    asked.itemID = nil
                }
            }
        case .unknownName: Text("The catalogue doesn’t know \(item). Check how the game spells it.")
        case .unchecked: Text("No matching listing. Try another name, or clear a choice above.")
        }
    }

    private func matching(_ head: ShopAnswer) -> String {
        if head.budget != nil && head.matching == 0 { return String(localized: "No matching offers within that amount") }
        return String(localized: "\(head.matching) matching offers", locale: PlayerLanguage.locale)
    }

    private func read(_ asked: Asked, offset: Int) async throws -> ShopAnswer {
        // A saved count is compared on this device. Only the fixed public tables are requested.
        let plan = asked.saved && scope.role != nil ? try await journal.read(scope) : nil
        let item = asked.itemID ?? (asked.item.isEmpty ? nil : asked.item)
        return try await CatalogueReader.shared.shopAnswer(
            shop: shelf?.id, item: item, kind: asked.goods.kind, currency: asked.currency.isEmpty ? nil : asked.currency,
            budget: asked.amount, affordable: asked.saved, plan: plan, limit: 30, offset: offset, language: gameNames.code)
    }

    private func apply() {
        typing = false
        let amount = amountDraft.trimmingCharacters(in: .whitespaces)
        guard amount.isEmpty || (Int(amount).map { (0...1_000_000_000).contains($0) } ?? false) else {
            hint = String(localized: "Use a whole amount of zero or more.")
            return
        }
        hint = nil
        let item = itemDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if item != asked.item { asked.itemID = nil }
        asked.item = item
        asked.amount = Int(amount)
    }

    private func clear() {
        typing = false
        hint = nil
        itemDraft = ""
        amountDraft = ""
        asked = Asked()
    }

    private func more() {
        guard let offset = nextOffset, !loadingMore else { return }
        let running = run
        loadingMore = true
        Task { @MainActor in
            defer { loadingMore = false }
            do {
                let answer = try await read(running.asked, offset: offset)
                guard running == run else { return }
                standing += answer.standing
                conditional += answer.conditional
                nextOffset = answer.nextOffset
            } catch {
                failure = PlayerError.message(error, fallback: "Couldn’t complete this check. Try again.")
            }
        }
    }
}

/// Seed shopping reached from the shop page. Crop care opens the same list with its own table already read.
struct SeedShoppingLoader: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    var initialCounts: [String: String] = [:]
    var suggestedSeedNames: [String: String] = [:]
    @State private var table: CropTable?
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        Group {
            if let table {
                SeedShoppingView(table: table, sample: false, journal: journal, scope: scope,
                                 suggestedSeedNames: suggestedSeedNames, counts: initialCounts)
            } else {
                GuidePage(.growing, title: "Seed shopping") {
                    if let failure {
                        Text(failure)
                        Button("Try again") { attempt += 1 }
                    } else {
                        ProgressView("Reading seed details…")
                    }
                }
            }
        }
        .task(id: [String(attempt), gameNames.code]) {
            failure = nil
            do {
                let result = try await CropTable.load(language: gameNames.code)
                try Task.checkCancellation()
                table = result
            } catch {
                if !Task.isCancelled { failure = PlayerError.message(error, fallback: "Couldn’t complete this check. Try again.") }
            }
        }
    }
}

/// Keep the caption beside the number. A placeholder disappears once something is typed.
struct NumberField: View {
    let title: String
    @Binding var text: String
    let typing: FocusState<Bool>.Binding
    var spoken: String?

    var body: some View {
        LabeledContent(title) {
            TextField("Optional", text: $text)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .focused(typing)
                .accessibilityLabel(spoken ?? title)
        }
    }
}
