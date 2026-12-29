import Foundation

/// One dated bag and one list for all the open recipe and setup goals.
public struct GoalShopping: Sendable {
    public enum Section: CaseIterable, Hashable, Sendable {
        case buy, elsewhere, checkBag, checkPlan

        public func title(copy: AdviceLanguage) -> String {
            switch self {
            case .buy: copy.core("Buy")
            case .elsewhere: copy.core("Get elsewhere")
            case .checkBag: copy.core("Check your bag")
            case .checkPlan: copy.core("Check your plans")
            }
        }
    }

    public struct Row: Identifiable, Sendable {
        public let id: Int
        public var section: Section
        public let itemID: String?
        public internal(set) var name: String
        public var quantity: Int?
        public var goals: [PlayGoal]
        let choices: [RecipeIngredient]
        var offers: [ShopListing] = []
        var pickedOffer: ShopListing?
        var methods: [Method] = []
        var places: [PlaceEntry] = []
        var publicItem: PlaceEntry?
        var unpricedShops: [String] = []
        public var recipes: [RecipeGuide.CraftLead] = []

        public var shelfID: String? { (pickedOffer ?? offers.first)?.shelf }

        public func title(names: GameNames, copy: AdviceLanguage) -> String {
            let label = if let itemID, !copy.isTool {
                if let title = publicItem?.name?.localized(names.code), title != itemID { title }
                else { names.playerName(itemID, fallback: name == itemID ? copy.core("Unnamed item") : name) }
            } else if let itemID {
                "\(name) [\(itemID)]"
            } else { !copy.isTool && RecipeGuide.isGatheringItemID(name) ? copy.core("Unnamed item") : name }
            return quantity.map { copy.core("%@ × %@", copy.number($0), label) } ?? label
        }

        public func detail(names: GameNames, copy: AdviceLanguage) -> [String] {
            let offerLines = offers.map { offer in
                let price = offer.price
                let shop = if copy.isTool { offer.englishShop }
                    else if offer.englishShop == "Sample stall" { copy.core("Sample stall") }
                    else if price.shop == "Glenn’s Goods" { copy.core("Glenn’s Goods") }
                    else { price.shop }
                let unit = copy.isTool ? price.currency :
                    (offer.displayCurrency == price.currency ? GameMoney.name(price.currency, language: names.code) : offer.displayCurrency)
                let text = price.amount > 0
                    ? copy.core("%@ · %@ %@ each", shop, copy.number(price.amount), unit)
                    : copy.core("%@ · price to check", shop)
                return text + (offer.conditional ? copy.core(" · availability unconfirmed") : "")
            }
            var lines = offerLines
            lines += unpricedShops.map { copy.core("%@ · price to check", copy.core($0)) }
            if let pickedOffer, offers.count > 1 {
                let price = pickedOffer.price
                let unit = copy.isTool ? price.currency :
                    (pickedOffer.displayCurrency == price.currency ? GameMoney.name(price.currency, language: names.code) : pickedOffer.displayCurrency)
                lines.append(copy.core("Estimate uses %@ %@ each.", copy.number(price.amount), unit))
            } else if section == .buy, pickedOffer == nil, offers.contains(where: { !$0.conditional }) {
                lines.append(copy.core("Choose an offer before adding it to a total."))
            }
            lines += methods.map { $0.title(copy: copy) }
            let placeNames = places.compactMap { place in copy.isTool ? place.name?.eng : place.name?.localized(names.code) }
            if !placeNames.isEmpty {
                lines.append(copy.core("Places to try: %@", copy.names(placeNames)))
            }
            if !recipes.isEmpty {
                let titles = recipes.map { recipe in
                    if copy.isTool { return "\(recipe.title) [\(recipe.slug)]" }
                    let title = recipe.displayTitle(names.code)
                    return title == recipe.slug ? copy.core("Unnamed recipe") : title
                }
                lines.append(copy.core("Craft with: %@", copy.names(titles)))
            }
            if itemID == nil, !choices.isEmpty {
                let labels = choices.map { choice in
                    copy.isTool ? "\(choice.name) [\(choice.id)]" :
                        names.playerName(choice.id, fallback: choice.name == choice.id ? copy.core("Unnamed item") : choice.name)
                }
                lines.append(copy.core("Options to check: %@", copy.names(labels)))
            }
            if section == .elsewhere && lines.isEmpty { lines.append(copy.core("Check how to get this in game.")) }
            let titles = goals.map { GoalShopping.goalTitle($0, names: names, copy: copy) }
            lines.append(copy.core("For: %@", copy.names(titles)))
            return lines
        }
    }

    enum Method: Sendable {
        case gather, catchCreature, grow

        func title(copy: AdviceLanguage) -> String {
            switch self {
            case .gather: copy.core("Gather")
            case .catchCreature: copy.core("Catch")
            case .grow: copy.core("Grow")
            }
        }
    }

    public struct Total: Identifiable, Sendable {
        public let id: String
        let currency: String
        let amount: Int?
        var balance: BagCrop?

        public func text(names: GameNames, copy: AdviceLanguage) -> String {
            let unit = copy.isTool ? currency : GameMoney.name(currency, language: names.code)
            guard let amount else { return copy.core("%@ · total too large", unit) }
            let cost = copy.core("%@ %@", copy.number(amount), unit)
            guard let balance else { return cost + copy.core(" · no current wallet count") }
            let comparison = balance.quantity >= amount
                ? copy.core("recorded balance covers this")
                : copy.core("%@ %@ short", copy.number(amount - balance.quantity), unit)
            return cost + copy.core(" · %@ counted on %@ · %@", copy.number(balance.quantity),
                                    copy.stamp(balance.observedAt), comparison)
        }
    }

    public let sample: Bool
    public let hasOpenGoals: Bool
    public let hasMaterialGoals: Bool
    public let withoutMaterials: [PlayGoal]
    public var rows: [Row]
    public var totals: [Total] = []
    public var partialReference = false
    var sources: [URL] = []

    public func heading(copy: AdviceLanguage) -> String {
        if !hasOpenGoals { return copy.core("There are no open goals to shop for.") }
        if hasMaterialGoals && rows.isEmpty && totals.isEmpty { return copy.core("Recorded counts cover the saved materials.") }
        if sample { return copy.core("Sample planet · shopping list") }
        return copy.core("Shopping list for open goals")
    }

    public func note(copy: AdviceLanguage) -> String {
        copy.core("Check uncounted stacks first. Totals use your recorded counts and listed prices. Check stock and purchase limits in game.")
    }

    public func referenceNote(copy: AdviceLanguage) -> String {
        copy.core("Some public reference tables were unavailable. Check prices and sources in game.")
    }

    public func report(names: GameNames = .init(), copy: AdviceLanguage = .tool) -> String {
        var lines = [heading(copy: copy)]
        for section in Section.allCases {
            let group = rows.filter { $0.section == section }
            guard !group.isEmpty else { continue }
            lines.append("\n" + section.title(copy: copy))
            for row in group {
                lines.append(row.title(names: names, copy: copy) + " · " + row.detail(names: names, copy: copy).joined(separator: " · "))
            }
        }
        if !totals.isEmpty {
            lines.append("\n" + copy.core("Totals by currency"))
            lines += totals.map { $0.text(names: names, copy: copy) }
        }
        if !withoutMaterials.isEmpty {
            lines.append("\n" + copy.core("Goals without saved materials"))
            lines += withoutMaterials.map { Self.goalTitle($0, names: names, copy: copy) }
        }
        if partialReference { lines.append(referenceNote(copy: copy)) }
        if hasOpenGoals { lines.append(note(copy: copy)) }
        if copy.isTool, !sources.isEmpty { lines += ["Public references:"] + sources.map(\.absoluteString) }
        return lines.joined(separator: "\n")
    }

    static func goalTitle(_ goal: PlayGoal, names: GameNames, copy: AdviceLanguage) -> String {
        if copy.isTool { return "\(goal.title) [\(goal.id)]" }
        if let recipe = goal.recipe, recipe.source == nil, goal.title == recipe.defaultGoalTitle {
            switch recipe.slug {
            case "sample-garden-loaf": return copy.core("Cook Sample Garden Loaf")
            case "sample-wheat-crackers": return copy.core("Cook Sample Wheat Crackers")
            default: break
            }
        }
        return names.playerGoal(goal)
    }
}

extension RecipeGuide {
    /// Immediate offline comparison for the page while optional prices and places load.
    public nonisolated func recordedGoalShopping(_ plan: PlayGoals, sample: Bool = false, at now: Date = .now) -> GoalShopping {
        GoalShopping.prepare(plan, goals: plan.goals.filter(\.isOpen), recipes: [:], sample: sample, at: now)
    }

    /// Read public reference material and join it to the private plan entirely on this device.
    public func goalShopping(_ plan: PlayGoals, goalIDs: Set<UUID>? = nil, sample: Bool = false,
                             language: String = "eng", at now: Date = .now) async throws -> GoalShopping {
        let goals = plan.goals.filter { $0.isOpen && (goalIDs?.contains($0.id) ?? true) }
        var refreshed: [String: SavedRecipe] = [:]
        var attempted = Set<String>()
        var missingRecipe = false
        for saved in goals.compactMap(\.recipe) where !sample && saved.source != nil {
            // A complete saved detail already carries the public card's quantities and alternatives.
            guard saved.requirements?.isEmpty != false || saved.requirements?.contains(where: {
                $0.quantity == nil || $0.partial || $0.requiresGradeCheck == true
            }) == true else { continue }
            guard attempted.insert(saved.slug).inserted else { continue }
            do { refreshed[saved.slug] = SavedRecipe(try await recipe(saved.slug)).updating(saved) }
            catch { try Task.checkCancellation(); missingRecipe = true }
        }

        let setupNames = goals.flatMap { $0.setup?.items ?? [] }.filter(\.canMatchShoppingName).map(\.name)
        var matches: [String: NameMatching.Entry] = [:]
        var referenceGap = missingRecipe
        if !sample, !setupNames.isEmpty {
            do { matches = try await reader.giftNames(setupNames, language: language, close: 0).matches.matched }
            catch { try Task.checkCancellation(); referenceGap = true }
        }
        var list = GoalShopping.prepare(plan, goals: goals, recipes: refreshed, setupItems: matches, sample: sample, at: now)
        list.partialReference = referenceGap
        if !matches.isEmpty { list.sources.append(URL(string: "https://api.miracleparade.com/v1/search-index")!) }
        guard list.rows.contains(where: { $0.itemID != nil || !$0.choices.isEmpty }) else { return list }

        let references: GoalShoppingReferences
        if sample {
            references = .sample
        } else {
            references = try await shoppingReferences(language: language)
        }
        list.apply(references)
        for index in list.totals.indices {
            let total = list.totals[index]
            let balance: BagCrop?
            if total.id == ShopListing.currencyKey("Dough") {
                balance = plan.dough
            } else if sample {
                balance = nil
            } else {
                balance = try? await reader.savedBalance(total.currency, in: plan, language: "eng").0
                try Task.checkCancellation()
            }
            if let balance, plan.countWarning(balance, ingredientID: balance.itemID,
                                              ingredientName: balance.name, at: now) == nil {
                list.totals[index].balance = balance
            }
        }
        return list
    }

    private func shoppingReferences(language: String) async throws -> GoalShoppingReferences {
        async let shops = try? reader.shopListings(language: language)
        async let crafts = try? craftingIndex()
        // Fixed public collections, including place names. This route never sends the computed gaps.
        let paths = ["forage", "crop", "critter", "item", "furniture", "clothing", "planetoid", "islet"]
        var items: [String: PlaceEntry] = [:]
        var sources: [URL] = []
        var partial = false
        for path in paths {
            do {
                let result = try await reader.wholeTable([PlaceEntry].self, path: path, route: path + "-list", language: language)
                for item in result.table { items[item.id] = item }
                if let url = URL(string: "https://api.miracleparade.com/v1/" + path) { sources.append(url) }
            } catch {
                try Task.checkCancellation()
                partial = true
            }
        }
        let (listed, recipes) = await (shops, crafts)
        try Task.checkCancellation()
        if listed != nil { sources.append(ReferenceTable.source("shops")) }
        if listed?.giftariumRead == true { sources.append(ReferenceTable.source("neighbor-services")) }
        if recipes != nil { sources.append(URL(string: "https://api.miracleparade.com/v1/recipe")!) }
        return .init(items: items, offers: listed?.rows ?? [], crafts: recipes ?? [], sources: sources,
                     partial: partial || listed?.giftariumRead != true || recipes == nil)
    }
}

private struct GoalShoppingReferences: Sendable {
    let items: [String: PlaceEntry]
    let offers: [ShopListing]
    let crafts: [RecipeGuide.CraftLead]
    let sources: [URL]
    let partial: Bool

    static var sample: Self {
        let price = FurniturePrice(shop: "Sample stall", currency: "Dough", amount: 10,
                                   temporary: false, restocks: nil, level: nil, limit: nil)
        let rows = (try? JSONDecoder().decode([PlaceEntry].self, from: Data("""
            [{"id":"crop.1","name":{"eng":"Wheat","deu":"Weizen"}},
             {"id":"item.99001","name":{"eng":"Sample Ribbon","deu":"Übungsband"}}]
            """.utf8))) ?? []
        return .init(items: Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) }),
                     offers: [.init(shelf: "sample-stall", englishShop: "Sample stall", name: "Wheat",
                                    english: "Wheat", id: "crop.1", price: price, displayCurrency: "Dough")],
                     crafts: [], sources: [], partial: false)
    }
}

extension GoalShopping {
    fileprivate mutating func apply(_ references: GoalShoppingReferences) {
        sources += references.sources
        partialReference = partialReference || references.partial
        let offers = Dictionary(grouping: references.offers, by: \.id)
        let recipes = Dictionary(grouping: references.crafts, by: \.outputID)
        for index in rows.indices {
            guard let id = rows[index].itemID else { continue }
            let item = references.items[id]
            rows[index].publicItem = item
            if let name = item?.name?.eng { rows[index].name = name }
            var matches = offers[id] ?? []
            if let item, let amount = item.purchasePrice,
               !matches.contains(where: { !$0.conditional && ShopListing.currencyKey($0.price.currency) == ShopListing.currencyKey("Dough") }) {
                let shop = "Glenn’s Goods"
                let price = FurniturePrice(shop: shop, currency: "Dough", amount: amount,
                                           temporary: false, restocks: nil, level: nil, limit: nil)
                matches.append(.init(shelf: "glenn", englishShop: shop, name: rows[index].name,
                                     english: rows[index].name, id: id, price: price, displayCurrency: "Dough"))
            }
            let standing = matches.filter { !$0.conditional }
            rows[index].offers = matches
            rows[index].places = (item?.locations ?? []).compactMap { references.items[$0.id] }
            rows[index].recipes = recipes[id] ?? []
            if id.hasPrefix("crop."), item != nil || sample { rows[index].methods = [.grow] }
            if id.hasPrefix("critter."), item != nil { rows[index].methods = [.catchCreature] }
            if id.hasPrefix("forage."), let item, !(item.locations ?? []).isEmpty || !item.methods.isEmpty {
                rows[index].methods = [.gather]
            }
            if matches.isEmpty, let item {
                if item.lists(.glenn) { rows[index].unpricedShops.append("Glenn’s Goods") }
                if item.lists(.giftarium) { rows[index].unpricedShops.append("Giftarium") }
            }
            guard rows[index].section == .elsewhere, !matches.isEmpty || !rows[index].unpricedShops.isEmpty else { continue }
            rows[index].section = .buy
            // A cheaper price in another currency is not a comparable offer.
            let currencies = Set(standing.map { ShopListing.currencyKey($0.price.currency) })
            if currencies.count == 1 { rows[index].pickedOffer = standing.min { $0.price.amount < $1.price.amount } }
        }

        let purchases = Dictionary(grouping: rows.filter { $0.pickedOffer != nil }, by: {
            ShopListing.currencyKey($0.pickedOffer?.price.currency ?? "")
        })
        let direct = Dictionary(uniqueKeysWithValues: totals.map { ($0.id, $0) })
        totals = Set(purchases.keys).union(direct.keys).sorted().compactMap { key in
            let fixed = direct[key]
            guard let rows = purchases[key] else { return fixed }
            guard let currency = fixed?.currency ?? rows.first?.pickedOffer?.price.currency else { return nil }
            if let fixed, fixed.amount == nil { return fixed }
            var amount = fixed?.amount ?? 0
            for row in rows {
                guard let price = row.pickedOffer?.price.amount, let quantity = row.quantity else { continue }
                let cost = price.multipliedReportingOverflow(by: quantity)
                let sum = amount.addingReportingOverflow(cost.partialValue)
                if cost.overflow || sum.overflow { return Total(id: key, currency: currency, amount: nil) }
                amount = sum.partialValue
            }
            return Total(id: key, currency: currency, amount: amount)
        }
    }
}

extension GoalShopping {
    private struct Need {
        let goal: PlayGoal
        let slot: RecipeRequirement
        let quantity: Int
        let markets: [String: String]
    }

    /// Keep confirmed needs, uncertain recipe slots and unidentified setup rows distinct.
    static func prepare(_ plan: PlayGoals, goals: [PlayGoal], recipes: [String: SavedRecipe], setupItems: [String: NameMatching.Entry] = [:],
                        sample: Bool, at now: Date) -> Self {
        let withoutMaterials = goals.filter { $0.recipe == nil && $0.setup == nil }
        var list = Self(sample: sample, hasOpenGoals: !goals.isEmpty,
                        hasMaterialGoals: withoutMaterials.count != goals.count, withoutMaterials: withoutMaterials, rows: [])
        var needs: [Need] = []
        var directDough: [Int] = []
        for goal in goals {
            if let saved = goal.recipe {
                let recipe = recipes[saved.slug] ?? saved
                if let source = recipe.source, !list.sources.contains(source) { list.sources.append(source) }
                if let slots = recipe.requirements, !slots.isEmpty {
                    for slot in slots {
                        let total = slot.quantity?.multipliedReportingOverflow(by: goal.batchSize)
                        if let total, !total.overflow, total.partialValue > 0, !slot.choices.isEmpty,
                           !slot.partial, slot.requiresGradeCheck != true {
                            needs.append(.init(goal: goal, slot: slot, quantity: total.partialValue,
                                               markets: recipe.marketIDs ?? [:]))
                        } else {
                            let quantity = total.flatMap { $0.overflow ? nil : $0.partialValue }
                            list.add(.checkPlan, quantity: quantity, goal: goal, label: slot.label, choices: slot.gatheringChoices)
                        }
                    }
                } else {
                    list.add(.checkPlan, quantity: nil, goal: goal, label: recipe.title)
                }
            }
            if let setup = goal.setup {
                if let source = setup.referenceURL, !list.sources.contains(source) { list.sources.append(source) }
                for entry in setup.items {
                    if entry.selectedID == PlayGoals.doughID {
                        directDough.append(entry.quantity)
                        continue
                    }
                    let match = entry.canMatchShoppingName ? setupItems[entry.name] : nil
                    guard let id = entry.selectedID ?? match?.id else {
                        list.add(.checkPlan, quantity: entry.quantity, goal: goal, label: entry.name)
                        continue
                    }
                    let item = RecipeIngredient(id: id, name: entry.selectedName ?? match?.name ?? entry.name)
                    let slot = RecipeRequirement(label: item.name, quantity: entry.quantity, choices: [item], partial: false)
                    needs.append(.init(goal: goal, slot: slot, quantity: entry.quantity,
                                       markets: entry.shoppingMarketID.map { [id: $0] } ?? [:]))
                }
            }
        }

        if !directDough.isEmpty {
            var amount: Int? = 0
            for quantity in directDough {
                amount = amount.flatMap {
                    let sum = $0.addingReportingOverflow(quantity)
                    return sum.overflow ? nil : sum.partialValue
                }
            }
            let balance = plan.dough.flatMap { stack in
                plan.countWarning(stack, ingredientID: stack.itemID, ingredientName: stack.name, at: now) == nil ? stack : nil
            }
            list.totals = [Total(id: ShopListing.currencyKey("Dough"), currency: "Dough", amount: amount, balance: balance)]
        }

        let linked = Dictionary(grouping: plan.cropBag, by: \.catalogueItemID)
        var links: [String: Set<String>] = [:]
        let items = needs.flatMap(\.slot.choices)
        for need in needs {
            for item in need.slot.choices {
                links[item.id, default: []].formUnion((linked[item.id] ?? []).map(\.itemID))
                if let market = need.markets[item.id] { links[item.id, default: []].insert(market) }
            }
        }
        // A market grade with conflicting aliases cannot be promised twice.
        let reverse = Dictionary(grouping: links.keys.flatMap { id in
            (links[id] ?? []).map { (item: id, market: $0) }
        }, by: \.market)
        var recordedCounts: [String: Int] = [:]
        var unchecked = Set<String>()
        for item in items {
            let aliases = links[item.id] ?? []
            if aliases.count <= 1, let stack = plan.count(for: item, marketID: aliases.first),
               (reverse[stack.itemID]?.count ?? 0) <= 1,
               plan.countWarning(stack, ingredientID: item.id, ingredientName: item.name, at: now) == nil {
                recordedCounts[item.id] = stack.quantity
            } else { unchecked.insert(item.id) }
        }
        unchecked.subtract(recordedCounts.keys)
        let used = allocate(needs.map(\.slot), needed: needs.map { Optional($0.quantity) },
                            counts: recordedCounts, unchecked: unchecked).used
        for (need, use) in zip(needs, used) {
            let uncounted = use.filter { unchecked.contains($0.key) }.values.reduce(0, +)
            let shortage = need.quantity - use.values.reduce(0, +)
            let choices = need.slot.gatheringChoices
            let exact = need.slot.choices.count == 1 ? need.slot.choices.first : nil
            if uncounted > 0 {
                list.add(.checkBag, quantity: uncounted, goal: need.goal, label: need.slot.label, item: exact, choices: choices)
            }
            if shortage > 0 {
                list.add(exact == nil ? .checkPlan : .elsewhere, quantity: shortage, goal: need.goal,
                         label: need.slot.label, item: exact, choices: choices)
            }
        }
        return list
    }

    private mutating func add(_ section: Section, quantity: Int?, goal: PlayGoal, label: String,
                              item: RecipeIngredient? = nil, choices: [RecipeIngredient] = []) {
        if let item, let quantity, let index = rows.firstIndex(where: { $0.itemID == item.id && $0.section == section }),
           let previous = rows[index].quantity {
            let total = previous.addingReportingOverflow(quantity)
            if !total.overflow {
                rows[index].quantity = total.partialValue
                if !rows[index].goals.contains(where: { $0.id == goal.id }) { rows[index].goals.append(goal) }
                return
            }
        }
        rows.append(.init(id: rows.count, section: section, itemID: item?.id, name: item?.name ?? label,
                          quantity: quantity, goals: [goal], choices: choices))
    }
}
