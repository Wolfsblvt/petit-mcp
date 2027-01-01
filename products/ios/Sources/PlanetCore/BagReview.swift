import Foundation

/// A whole public row supplies prices, gift traits and, where available, recipe slots.
private struct BagListing: Decodable, Sendable {
    let item: CatalogueValue
    let food: IngredientTables.Row?
    let recipe: RecipeGuide.Recipe?
    let summary: QuestPantry.Listing?

    init(from decoder: Decoder) throws {
        item = try CatalogueValue(from: decoder)
        guard let id = item["id"]?.string else { throw CatalogueReader.Failure.unavailable }
        food = try? IngredientTables.Row(from: decoder)
        recipe = id.hasPrefix("recipe.") ? (try? RecipeGuide.Recipe(from: decoder)) : nil
        summary = id.hasPrefix("recipe.") ? (try? QuestPantry.Listing(from: decoder)) : nil
    }
}

struct BagDish {
    let name: String
    let slots: [RecipeRequirement]
    let learned: Bool
    var blocked = false
    let exact: Bool

    /// A cooking link alone is a lead. Each dish competes against the same spare units.
    func suggestion(for id: String, linked: Bool, spare: [String: Int], copy: AdviceLanguage = .tool) -> (rank: Int, label: String)? {
        let choices = Set(slots.flatMap(\.choices).map(\.id))
        guard choices.contains(id) else { return linked ? (4, copy.core("%@ (link)", name)) : nil }
        let needed = slots.map(\.quantity)
        let uses = allocate(slots, needed: needed, counts: spare.filter { choices.contains($0.key) }).used
        let covered = zip(needed, uses).allSatisfy { quantity, use in
            quantity == use.values.reduce(0, +)
        }
        let rank = (covered ? 0 : 2) + (learned ? 0 : 1)
        let complete = exact && slots.allSatisfy { !$0.partial && $0.requiresGradeCheck != true }
        let evidence = covered ? (complete ? copy.core("counts fit") : copy.core("lead")) : copy.core("check ingredients")
        return (rank, copy.core(learned ? "%@ (%@, learned)" : "%@ (%@, check unlock)", name, evidence))
    }
}

struct Earnings {
    let question: CatchGuide.Question
    let minutes: Int?
    let shop: HomeShopReading?
    let priceTime: Date
    let hasPlanet: Bool
    var presentation: AdviceLanguage = .tool
    var named: Set<String> = []
    var menu: DishGuide?
    var grades: [CropGrade] = []
    var notices: [String] = []
    var unavailable: Set<String> = []
}

fileprivate enum BagReport {
    case review(text: String, display: String?)
    case earnings(DoughPlan)
    case visit(text: String, display: String?)
}

extension CatalogueReader {
    /// Compare the same protected remainder with current bids, public catches and one-dish alternatives.
    public func earnDough(plan: PlayGoals?, said: SaidStacks, keep: [String: Int], question: CatchGuide.Question,
                          minutes: Int?, shop: HomeShopReading?, priceTime: Date) async throws -> String {
        try await doughPlan(plan: plan, said: said, keep: keep, question: question, minutes: minutes,
                            shop: shop, priceTime: priceTime).text
    }

    public func doughPlan(plan: PlayGoals?, said: SaidStacks = [], keep: [String: Int] = [:],
                          question: CatchGuide.Question, minutes: Int? = nil, shop: HomeShopReading?,
                          priceTime: Date, at now: Date = .now,
                          presentation: AdviceLanguage = .tool) async throws -> DoughPlan {
        var question = await question.resolvingSeason(using: self)
        question.bestPaidFirst = true
        let earnings = Earnings(question: question, minutes: minutes, shop: shop, priceTime: priceTime,
                                hasPlanet: plan != nil, presentation: presentation)
        async let codes = RedeemCodes.load(using: self)
        let result = try await readBag(plan: plan, card: nil, said: said, keep: keep, language: question.language,
                                       offset: 0, now: now, earnings: earnings)
        guard case .earnings(var answer) = result else { throw Failure.unavailable }
        answer.codes = (try? await codes)?.doughLine(currency: GameMoney.name("Dough", language: question.language),
                                                       at: now, language: presentation)
        try Task.checkCancellation()
        return answer
    }

    /// Match the player's words locally. A failed name lookup must never silently restore an older count.
    public func reviewBag(plan stored: PlayGoals?, card: PlanetReading?, said: SaidStacks, keep: [String: Int],
                          language: String, offset: Int, at now: Date = .now) async throws -> String {
        try await reviewBagAnswer(plan: stored, card: card, said: said, keep: keep, language: language, offset: offset,
                                  at: now, showPlayer: false).text
    }

    public func reviewBagAnswer(plan stored: PlayGoals?, card: PlanetReading?, said: SaidStacks, keep: [String: Int],
                                language: String, offset: Int, at now: Date = .now, showPlayer: Bool)
        async throws -> (text: String, display: String?) {
        let player = showPlayer ? PlayerPassage.begin() : nil
        let result = try await readBag(plan: stored, card: card, said: said, keep: keep, language: language,
                                       offset: offset, now: now, earnings: nil, player: player)
        guard case .review(let review, let display) = result else { throw Failure.unavailable }
        guard offset == 0 else { return (review, display.flatMap { player?.finish($0) }) }
        let storage = try await largerStorage(language: language, player: player)
        return (review + "\n" + storage.text,
                display.flatMap { answer in storage.display.flatMap { player?.finish(answer + "\n" + $0) } })
    }

    /// Clearing out helps once. A larger house is the only listed upgrade that adds room.
    private func largerStorage(language: String, player: PlayerPassage?) async throws -> (text: String, display: String?) {
        let table: CatalogueValue?
        do {
            table = try await read(CatalogueValue.self, path: "datasets/upgrades", route: "datasets", params: [], language: language)
        } catch {
            try Task.checkCancellation()
            table = nil
        }
        func render(_ copy: AdviceLanguage) -> String {
            let houses = table.map { BiggerProject.houseLines($0, language: language, copy: copy).dropFirst() }
            guard let houses, !houses.isEmpty else {
                return copy.core("More room · The house table is unavailable, so what each house adds to Storage is unknown.")
            }
            let lead = copy.isTool
                ? "More room · Each larger house raises Storage. No listed upgrade enlarges the bag itself. Ask which house they live in."
                : copy.core("A larger house gives you more Storage. There is no listed upgrade for the bag itself. Tell Sprout which house you live in.")
            return ([lead] + houses + ["https://miracleparade.com/data/upgrades"]).joined(separator: "\n")
        }
        return (render(.tool), player.map { render(.passage($0)) })
    }

    /// The same protected remainder for a friend's visit. Only fixed public tables are requested.
    public func friendVisit(hosting: Bool, plan: PlayGoals?, said: SaidStacks, keep: [String: Int],
                            question: CatchGuide.Question, show: [String]) async throws -> String {
        try await friendVisit(hosting: hosting, plan: plan, said: said, keep: keep, question: question,
                              show: show, showPlayer: false).text
    }

    public func friendVisit(hosting: Bool, plan: PlayGoals?, said: SaidStacks, keep: [String: Int],
                            question: CatchGuide.Question, show: [String], showPlayer: Bool, onPage: Bool = false) async throws
        -> (text: String, display: String?) {
        var shared = await question.resolvingSeason(using: self)
        shared.sameSpot = true
        let result = try await readBag(plan: plan, card: nil, said: said, keep: keep, language: question.language, offset: 0,
                                       now: .now, earnings: nil,
                                       visit: FriendVisit(hosting: hosting, question: shared, show: show, showPlayer: showPlayer,
                                                          onPage: onPage))
        guard case .visit(let text, let display) = result else { throw Failure.unavailable }
        return (text, display)
    }

    /// What to bring or get ready, one line for each row of a page.
    public func friendVisitPage(hosting: Bool, plan: PlayGoals?, question: CatchGuide.Question) async throws -> [String] {
        let report = try await friendVisit(hosting: hosting, plan: plan, said: [], keep: [:], question: question,
                                           show: [], showPlayer: true, onPage: true)
        return (report.display ?? "").components(separatedBy: "\n").filter { !$0.isEmpty }
    }

    /// The same protected remainder at normal sell prices. A minimum is a total, so a dish may use part of it.
    func sellingReview(plan: PlayGoals, minimums: [String: Int], language: String, at now: Date, showPlayer: Bool)
        async throws -> (text: String, display: String?) {
        let player = showPlayer ? PlayerPassage.begin() : nil
        let result = try await readBag(plan: plan, card: nil, said: [], keep: [:], language: language, offset: 0, now: now,
                                       earnings: nil, minimums: minimums, player: player)
        guard case .review(let text, let display) = result else { throw Failure.unavailable }
        return (text, display.flatMap { player?.finish($0) })
    }

    private func readBag(plan stored: PlayGoals?, card: PlanetReading?, said: SaidStacks, keep: [String: Int],
                         language: String, offset: Int, now: Date, earnings: Earnings?,
                         visit: FriendVisit? = nil, minimums: [String: Int]? = nil, player: PlayerPassage? = nil) async throws -> BagReport {
        var earning = earnings
        var visit = visit
        // Both answers are still useful without a bag.
        let worksWithoutBag = earnings != nil || visit != nil
        var plan = stored ?? PlayGoals()
        var warnings: [String] = []
        var shownWarnings: [String] = []
        func warn(_ render: (AdviceLanguage) -> String) {
            warnings.append(render(.tool))
            if let player { shownWarnings.append(render(.passage(player))) }
        }
        var uncertain = Set<String>()
        var named: [String: String] = [:]
        if !said.isEmpty {
            do {
                let current = try await resolve(said, language: language, allowSavedIndex: earning != nil, player: player)
                if let notice = Self.savedNotice("Item names", dates: [current.savedAt], check: "Check names in game.") {
                    earning?.notices.append(notice)
                }
                plan = plan.saying(current, at: now)
                uncertain = current.uncertainIDs
                warnings += current.unresolved
                shownWarnings += current.displayUnresolved ?? []
                named = current.names.filter { current.named.contains($0.key) }
                earning?.named = current.named
            } catch {
                try Task.checkCancellation()
                let warning = "Couldn’t match these counts. Check the names and count again when the public index is available."
                guard worksWithoutBag else { return .review(text: warning, display: player.map { $0.core(warning) }) }
                warnings.append(warning)
                uncertain.formUnion(plan.latestCatalogueStacks.keys)
            }
        }
        if worksWithoutBag && (!plan.cropBag.isEmpty || !plan.harvestCountsWithoutMarketGrade.isEmpty) {
            do {
                let table = try await CropTable.load(using: self, language: language)
                let grades = table.harvestGrades(language: language)
                if let notice = Self.savedNotice("Crop grades", dates: [table.savedAt], check: "Check grades in game.") {
                    earning?.notices.append(notice)
                }
                earning?.grades = grades
                // Link an older market-only count on this copy. Adding a second count would look like a conflict.
                let byMarket = Dictionary(uniqueKeysWithValues: grades.map { ($0.itemID, $0.id) })
                plan.reportedCrops = plan.cropBag.map { crop in
                    var linked = crop
                    if linked.catalogueItemID == nil { linked.catalogueItemID = byMarket[crop.itemID] }
                    return linked
                }
            } catch {
                try Task.checkCancellation()
                warnings.append("Market grades unavailable. Check normal prices in game.")
                visit?.incomplete = true
            }
        }
        let unsaved = named.filter { !plan.countedItemIDs.contains($0.key) }.values.sorted()
        if !unsaved.isEmpty { warn { $0.core("No saved count for %@. Ask how many they have.", $0.names(unsaved)) } }
        let stacks = (plan.ingredientBag + plan.cropBag).sorted {
            ($0.catalogueItemID ?? $0.itemID, $0.observedAt) < ($1.catalogueItemID ?? $1.itemID, $1.observedAt)
        }
        guard !stacks.isEmpty || worksWithoutBag else {
            let empty = "Tell me some item names and counts, or open a planet with saved counts."
            return .review(text: (warnings + [empty]).joined(separator: "\n"), display: player.map {
                (shownWarnings + [$0.core(empty)]).joined(separator: "\n")
            })
        }
        var pantry = QuestPantry(language: language)
        var groups = IngredientTables()
        var items: [String: CatalogueValue] = [:]
        var recipes: [String: RecipeGuide.Recipe] = [:]
        var titles: [String: String] = [:]
        var missing: [String] = []
        // Fixed paths, even for a bag containing just one item.
        let kinds = stacks.isEmpty ? ["forage", "critter"] : ["crop", "forage", "critter", "recipe", "item", "furniture", "clothing"]
        for kind in kinds {
            do {
                let rows: [BagListing]
                if earning != nil {
                    let result = try await wholeTable([BagListing].self, path: kind, route: kind + "-list", language: language)
                    rows = result.table
                    if let notice = Self.savedNotice(kind.capitalized, dates: [result.savedAt], check: "Check prices in game.") {
                        earning?.notices.append(notice)
                    }
                } else {
                    rows = try await read([BagListing].self, path: kind, route: kind + "-list", params: [], language: language)
                }
                if let table = IngredientTables.Table(rawValue: kind) {
                    groups.add(rows.compactMap(\.food), from: table, language: language)
                }
                for row in rows {
                    guard let id = row.item["id"]?.string, id.hasPrefix(kind + ".") else { continue }
                    items[id] = row.item
                    if let food = row.food, IngredientTables.Table(rawValue: kind) != nil { pantry.add(food) }
                    if let recipe = row.recipe { recipes[id] = recipe }
                    if let summary = row.summary {
                        pantry.add(summary)
                        titles[id] = summary.name?[language] ?? summary.name?["eng"] ?? summary.slug
                    }
                }
            } catch {
                try Task.checkCancellation()
                missing.append(kind)
            }
        }
        var neighbors: [GiftFinder.Neighbor] = []
        if earning != nil {
            if !stacks.isEmpty {
                do {
                    let menu = try await RecipeGuide(reader: self).dishGuide(language: language)
                    earning?.menu = menu
                    if let notice = Self.savedNotice("Cooking", dates: [menu.savedAt], check: "Check dishes in game.") {
                        earning?.notices.append(notice)
                    }
                }
                catch {
                    try Task.checkCancellation()
                    missing.append("cooking")
                }
            }
        } else if visit == nil && minimums == nil {
            do {
                let table = try await GiftFinder.neighbors(using: self, language: language)
                if let roster = card?.roster {
                    for name in roster.names {
                        let matches = table.filter { $0.keys.contains(ReportedVisit.nameKey(name)) }
                        if matches.count == 1, let match = matches.first { neighbors.append(match) }
                        else { warn { $0.core("Check Neighbor %@", name) } }
                    }
                    if roster.unnamedCount > 0 { warn { $0.core("Some residents are unnamed.") } }
                }
            } catch {
                try Task.checkCancellation()
                missing.append("Neighbor")
            }
        }
        if !missing.isEmpty {
            earning?.unavailable = Set(missing)
            if !Set(missing).isDisjoint(with: ["crop", "forage", "critter", "recipe"]) { visit?.incomplete = true }
            warn { $0.core("Unavailable tables · %@", $0.names(missing)) }
        }

        let summaries = pantry.bagDishes()
        let names = Dictionary(grouping: recipes.values, by: { RecipeGuide.catalogueNameKey($0.title) })
        var dishes: [String: BagDish] = [:]
        for (id, recipe) in recipes where !recipe.isMaterialCraft {
            let exact = (recipe.dish?.slots ?? []).map { slot in
                var completed = slot
                completed.complete(using: groups)
                return completed.requirement
            }
            let name = titles[id] ?? recipe.title
            let legacy = plan.recipeCollectionEntry(named: recipe.title, recipeID: id,
                uniqueName: names[RecipeGuide.catalogueNameKey(recipe.title)]?.count == 1)
            let mark = plan.recipeBookEntries.first { $0.recipeID == id }
            let state = PlayGoals.recipeKnowledge(mark, legacy: legacy, at: now)
            if state == .conflicting || state == .pending { warn { $0.core("Check recipe mark · %@", name) } }
            dishes[id] = BagDish(name: name, slots: exact.isEmpty ? summaries[id] ?? [] : exact,
                                 learned: state == .learned,
                                 blocked: state == .locked || state == .conflicting || state == .pending,
                                 exact: !exact.isEmpty)
        }
        for mark in plan.recipeBookEntries where mark.mark == .learned && dishes[mark.recipeID] == nil {
            if let recipe = recipes[mark.recipeID], recipe.isMaterialCraft, mark.instant.map({ $0 <= now }) == true {
                dishes[mark.recipeID] = BagDish(name: titles[mark.recipeID] ?? mark.name,
                                                slots: recipe.materialRequirements, learned: true, exact: true)
                continue
            }
            warn { $0.core("Check learned recipe · %@", mark.name) }
        }
        let bag = BagReview(plan: plan, stacks: stacks, items: items, dishes: dishes, recipes: recipes,
                            neighbors: neighbors, card: card, language: language, now: now)
        let result = bag.report(keep: keep, uncertain: uncertain, warnings: warnings, offset: offset, earnings: earning,
                                visit: visit, minimums: minimums, hasPlan: stored != nil)
        guard let player, case .review(let original, _) = result else { return result }
        let display = bag.report(keep: keep, uncertain: uncertain, warnings: shownWarnings, offset: offset, earnings: nil,
                                 minimums: minimums, hasPlan: stored != nil, reviewCopy: .passage(player))
        guard case .review(let text, _) = display else { return result }
        return .review(text: original, display: text)
    }
}

struct BagReview {
    let plan: PlayGoals
    let stacks: [BagCrop]
    let items: [String: CatalogueValue]
    let dishes: [String: BagDish]
    let recipes: [String: RecipeGuide.Recipe]
    let neighbors: [GiftFinder.Neighbor]
    let card: PlanetReading?
    let language: String
    let now: Date

    func name(_ id: String) -> String? { items[id]?["name"]?.localized(language) }

    private func unitSellPrice(_ id: String) -> Int? {
        guard let price = items[id]?["sellPrice"] ?? items[id]?["sell_price"],
              let amount = (price["value"] ?? price["game"] ?? price).whole, amount >= 0 else { return nil }
        return amount
    }

    private func listedRarity(_ id: String) -> String? {
        guard id.hasPrefix("critter."), let item = items[id] else { return nil }
        return CatchGuide.rarity(of: item)
    }

    /// Add the player's dated gallery evidence without turning it into an automatic bag hold.
    private func galleryAdvice(for id: String, canReserve: Bool, keep: [String: Int], copy: AdviceLanguage) -> String? {
        guard id.hasPrefix("critter.") else { return nil }
        let marks = plan.museumDonations.filter { $0.creatureID == id && $0.instant != nil }
        guard let latestDate = marks.compactMap(\.instant).max() else {
            let status = copy.core("Omni-Gallery · no saved mark. Donation status is unknown.")
            guard canReserve else { return status }
            let choice = copy.isTool ? toolGalleryReserve(id, keep: keep) :
                copy.core("Check the exhibit before cooking or selling. You can ask Sprout to set one aside for this plan.")
            return status + " " + choice
        }
        let latest = marks.filter { $0.instant == latestDate }
        let states = Set(latest.map(\.mark))
        if states.count > 1 {
            return copy.core("Omni-Gallery · conflicting marks from %@. Check in game before deciding what to keep.", copy.stamp(latestDate))
        }
        guard let mark = latest.first?.mark else { return nil }
        switch mark {
        case .notDonated:
            let status = copy.core("Omni-Gallery · marked not donated · %@.", copy.stamp(latestDate))
            guard canReserve else { return status }
            let choice = copy.isTool ? toolGalleryReserve(id, keep: keep) :
                copy.core("If you want to donate a first catch, ask Sprout to set one aside for this plan.")
            return status + " " + choice
        case .donated:
            return copy.core("Omni-Gallery · marked donated · %@. Before selling or cooking this catch, compare its stars or Radiant quality with the exhibit in game.",
                             copy.stamp(latestDate))
        }
    }

    private func toolGalleryReserve(_ id: String, keep: [String: Int]) -> String {
        var proposed = keep
        proposed[id] = 1
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(proposed) else {
            return "To save a gallery catch, add \(id) to keep_in_bag alongside your current reserves."
        }
        return "If you want to keep one for the gallery, use keep_in_bag \(String(decoding: data, as: UTF8.self))."
    }

    /// Compare the whole current bag before paging, using units counted before reservations.
    private func valuables(in held: [BagCrop], copy: AdviceLanguage) -> [String] {
        let priced = held.compactMap { row -> (name: String, price: Int)? in
            let id = row.catalogueItemID ?? row.itemID
            guard let price = unitSellPrice(id) else { return nil }
            return (name(id) ?? row.label, price)
        }
        let creatures = held.compactMap { row -> (name: String, rarity: String)? in
            let id = row.catalogueItemID ?? row.itemID
            guard let rarity = listedRarity(id) else { return nil }
            return (name(id) ?? row.label, rarity)
        }
        var lines: [String] = []
        if let highest = priced.map(\.price).max() {
            let names = priced.filter { $0.price == highest }.map(\.name)
            lines.append(copy.core("Highest listed normal price in the checked counts · %@ · %@ %@ each",
                                   copy.names(names), copy.number(highest), GameMoney.name("Dough", language: language)))
        } else {
            lines.append(copy.core("No normal price is listed for an item with a usable count."))
        }
        let rare = creatures.filter { $0.rarity == "rare" }.map(\.name)
        let uncommon = creatures.filter { $0.rarity == "uncommon" }.map(\.name)
        if !rare.isEmpty {
            lines.append(copy.core("Rarest listed creatures in the checked counts · rare · %@", copy.names(rare)))
        } else if !uncommon.isEmpty {
            lines.append(copy.core("Rarest listed creatures in the checked counts · uncommon · %@", copy.names(uncommon)))
        } else {
            lines.append(copy.core("No counted creature with a usable count has a listed rarity."))
        }
        lines.append(copy.core("Only creatures are rated for rarity here. Unlisted prices, unrecorded items and counts that need checking can change the answer."))
        return lines
    }

    private func gifts(for id: String, copy: AdviceLanguage = .tool) -> String? {
        guard let item = items[id] else { return nil }
        let tags = GiftFinder.itemTags(item)
        var exact: [String] = []
        var clues: [String] = []
        for neighbor in neighbors {
            let (reaction, reasons) = neighbor.reaction(to: id, tags: tags)
            guard reaction == .loved || reaction == .liked else { continue }
            if reasons.contains(where: \.exact) { exact.append(neighbor.name) }
            else { clues.append(neighbor.name) }
        }
        let options = exact.isEmpty ? clues : exact
        guard !options.isEmpty else { return nil }
        let label = exact.isEmpty ? copy.core("Trait clue %@", copy.names(Array(options.prefix(3))))
            : copy.core("Gift %@", copy.names(Array(options.prefix(3))))
        return label + (options.count > 3 ? " +\(options.count - 3)" : "")
    }

    /// A stack that may have changed since it was counted is named, and stays out of the total.
    private func sellingReport(_ minimums: [String: Int], reasons: [String: [String: Int]], recount: [String: String],
                               checks: [String], copy: AdviceLanguage) -> String {
        let currency = GameMoney.name("Dough", language: language)
        let learned = Set(dishes.values.filter(\.learned).map(\.name))
        var priced: [(id: String, unit: Double, worth: Double, line: String)] = []
        var open: [String] = []
        var seen = Set<String>()
        for row in stacks.sorted(by: { $0.observedAt > $1.observedAt }) {
            let id = row.catalogueItemID ?? row.itemID
            guard RecipeGuide.isPublicItemID(id), seen.insert(id).inserted, row.quantity > 0 else { continue }
            var line = copy.core("%@ [%@] · %@ counted", name(id) ?? row.label, id, copy.number(row.quantity))
            let price = items[id]?["sellPrice"] ?? items[id]?["sell_price"]
            guard let unit = price?.listedPrice ?? price?["game"]?.listedPrice else {
                open.append(line + copy.core(" · no normal price listed"))
                continue
            }
            line += copy.core(" · %@ each", unit.formatted())
            if let warning = recount[id] {
                open.append(line + " · " + warning)
                continue
            }
            let holds = reasons[id] ?? [:]
            let minimum = max(minimums[id] ?? 0, minimums[row.itemID] ?? 0)
            let kept = min(row.quantity, max(holds.values.reduce(0, +), minimum))
            let worth = unit * Double(row.quantity - kept)
            if kept > 0 { line += copy.core(" · keep %@", copy.number(kept)) }
            line += copy.core(" · %@ to sell · %@ %@", copy.number(row.quantity - kept), worth.formatted(), currency)
            var why = holds.keys.sorted().map { copy.core(learned.contains($0) ? "%@ (learned dish)" : "%@ (open goal)", $0) }
            if minimum > 0 { why.append(copy.core("your minimum")) }
            if !why.isEmpty { line += copy.core(" · kept for %@", why.joined(separator: "; ")) }
            priced.append((id, unit, worth, line))
        }
        priced.sort { first, second in
            if first.worth != second.worth { return first.worth > second.worth }
            if first.unit != second.unit { return first.unit > second.unit }
            return first.id < second.id
        }
        let total = priced.reduce(0.0) { $0 + $1.worth }
        var lines = [copy.core("Normal catalogue sell prices · %@", currency), copy.core(RecipeGuide.normalPriceCaveat)]
        lines += priced.map { $0.line }
        lines.append(copy.core("Normal total if the rest is sold · %@ %@", total.formatted(), currency))
        lines += open + checks.prefix(5)
        if checks.count > 5 { lines.append(copy.coreCount("%1$lld more checks · review your goals and recipe book.", checks.count - 5)) }
        return lines.joined(separator: "\n")
    }

    /// One allocation for all commitments, before paging. Planned batches already cover a learned dish.
    fileprivate func report(keep: [String: Int], uncertain: Set<String>, warnings: [String], offset: Int, earnings: Earnings?,
                            visit: FriendVisit? = nil, minimums: [String: Int]? = nil, hasPlan: Bool = true,
                            reviewCopy: AdviceLanguage = .tool) -> BagReport {
        let copy = earnings?.presentation ?? reviewCopy
        var checks = warnings
        var needs: [(slot: RecipeRequirement, amount: Int?, reason: String)] = []
        var planned = Set<String>()
        func reserve(_ slots: [RecipeRequirement], batches: Int, reason: String) {
            if slots.isEmpty || slots.contains(where: { $0.partial || $0.quantity == nil || $0.choices.isEmpty || $0.requiresGradeCheck == true }) {
                checks.append(copy.core("Check requirements · %@", reason))
            }
            for slot in slots {
                let amount = (slot.quantity ?? 0).multipliedReportingOverflow(by: batches)
                needs.append((slot, amount.overflow || amount.partialValue <= 0 ? nil : amount.partialValue, reason))
            }
        }
        func hold(_ id: String, _ amount: Int, _ reason: String) {
            let item = RecipeIngredient(id: id, name: name(id) ?? id)
            reserve([.init(label: item.name, quantity: amount, choices: [item], partial: false)], batches: 1, reason: reason)
        }
        let outing = earnings.map { outingOptions($0) }
        var firstFinds = outing?.holds ?? [:]
        if visit != nil {
            let creatures = items.values.filter { $0["kind"]?.string == "critter" }
            firstFinds = collectionHolds(CatchGuide.marks(for: creatures, plan: plan, language: language).evidence)
        }
        if !firstFinds.isEmpty {
            let held = Set(stacks.map { $0.catalogueItemID ?? $0.itemID })
            for (id, reason) in firstFinds.sorted(by: { $0.key < $1.key }) where held.contains(id) {
                hold(id, 1, reason)
            }
        }
        for id in keep.keys.sorted() { hold(id, keep[id] ?? 0, copy.core("your reserve")) }
        var unclear: [String] = []
        for goal in plan.goals where goal.isOpen {
            let before = checks.count
            if let recipe = goal.recipe {
                let id = recipe.recipeID ?? recipes.values.first(where: { $0.slug == recipe.slug })?.id
                if let id { planned.insert(id) }
                let slots = recipe.requirements ?? id.flatMap { dishes[$0]?.slots ?? recipes[$0]?.materialRequirements } ?? []
                reserve(slots, batches: goal.batchSize, reason: goal.title)
            }
            if let gift = goal.giftVisit { hold(gift.giftID, 1, goal.title) }
            for item in goal.setup?.items ?? [] {
                if let id = item.selectedID { hold(id, item.quantity, goal.title) }
                else { checks.append(copy.core("Check %@ · %@", item.name, goal.title)) }
            }
            for id in goal.decoratingLook?.pieces ?? [] { hold(id, 1, goal.title) }
            if checks.count > before { unclear.append(goal.title) }
            if goal.recipe == nil && goal.giftVisit == nil && goal.setup == nil && goal.decoratingLook == nil {
                checks.append(copy.core("No item list · %@", goal.title))
            }
        }
        for id in dishes.keys.sorted() where !planned.contains(id) {
            guard let dish = dishes[id], dish.learned else { continue }
            reserve(dish.slots, batches: 1, reason: dish.name)
        }

        let grouped = Dictionary(grouping: stacks) { $0.catalogueItemID ?? $0.itemID }
        var counts: [String: Int] = [:]
        var held: [BagCrop] = []
        var recount: [String: String] = [:]
        for (id, rows) in grouped {
            guard let latest = rows.max(by: { $0.observedAt < $1.observedAt }) else { continue }
            if uncertain.contains(id) || rows.filter({ $0.observedAt == latest.observedAt }).count > 1 {
                recount[id] = copy.core("Recount · conflicting stacks")
            } else if latest.isPersonalItem || !RecipeGuide.isGatheringItemID(id) {
                recount[id] = copy.core("Check identity and uses")
            } else if id.hasPrefix("currency.") {
                recount[id] = copy.core("Balance")
            } else if let warning = plan.countWarning(latest, ingredientID: id, ingredientName: name(id), at: now, copy: reviewCopy) {
                recount[id] = warning
            } else if plan.possibleGiftUse(of: latest, ingredientID: id, ingredientName: items[id]?["name"]?.english, at: now) != nil {
                recount[id] = copy.core("Recount after gift")
            } else {
                counts[id] = latest.quantity
                if latest.quantity > 0 { held.append(latest) }
            }
        }
        let allocation = allocate(needs.map(\.slot), needed: needs.map(\.amount), counts: counts)
        var spare = counts
        var reasons: [String: [String: Int]] = [:]
        var short = Set<String>()
        for (need, use) in zip(needs, allocation.used) {
            for (id, amount) in use {
                spare[id, default: 0] -= amount
                reasons[id, default: [:]][need.reason, default: 0] += amount
            }
            if need.amount != use.values.reduce(0, +) { short.insert(need.reason) }
        }
        if !short.isEmpty {
            let names = copy.names(Array(short.sorted().prefix(3)))
            checks.append(short.count > 3 ? copy.core("Check missing counts for %@ and others", names)
                : copy.core("Check missing counts for %@", names))
        }

        if let earnings, let outing {
            return .earnings(earningsReport(earnings, outing: outing, spare: spare, reasons: reasons, recount: recount, checks: checks))
        }
        if let visit {
            let text = visitReport(visit, hasPlan: hasPlan, spare: spare, reasons: reasons, recount: recount, checks: checks, unclear: unclear)
            let display = visit.showPlayer ? PlayerPassage.render {
                visitReport(visit, hasPlan: hasPlan, spare: spare, reasons: reasons, recount: recount, checks: checks, unclear: unclear, copy: $0)
            } : nil
            return .visit(text: text, display: display)
        }
        if let minimums {
            return .review(text: sellingReport(minimums, reasons: reasons, recount: recount, checks: checks, copy: copy), display: nil)
        }
        let page = stacks.dropFirst(offset).prefix(12)
        let unit = GameMoney.name("Dough", language: language)
        var lines = [copy.isTool ? "Bag · \(stacks.count) stacks · Miracle Parade. Spare after listed plans only. Never discard on this evidence."
                     : copy.coreCount("Your bag · %1$lld stacks. These are the units left after your saved plans. Check before giving away or selling anything.",
                         stacks.count),
                     copy.core("Check counts, grades, recipes and other uses. Gifts, dishes and normal prices are alternatives.")]
        if offset == 0 { lines += valuables(in: held.sorted { $0.itemID < $1.itemID }, copy: copy) }
        if let card { lines.append(copy.core("Neighbors · %@", copy.stamp(card.observedAt))) }
        else { lines.append(copy.core("No dated roster for gifts.")) }
        lines += checks.prefix(5)
        if checks.count > 5 { lines.append(copy.coreCount("%1$lld more checks · review your goals and recipe book.", checks.count - 5)) }
        var shown = Set<String>()
        for row in page {
            let id = row.catalogueItemID ?? row.itemID
            let label = name(id) ?? (copy.isTool || row.name != nil ? row.label : copy.core("Unnamed item"))
            let stamp = copy.stamp(row.observedAt)
            var parts = [copy.isTool ? "\(label) [\(id)] ×\(row.quantity) · \(stamp)"
                         : copy.core("%@ ×%@ · %@", label, copy.number(row.quantity), stamp)]
            var showedUnitPrice = false
            if row.origin == .thisCheck { parts.append(copy.core("said now, unsaved")) }
            else if row.origin != nil { parts.append(row.sourceLabel(copy: copy)) }
            if let warning = recount[id] { parts.append(warning) }
            else if grouped[id]?.contains(where: { $0.observedAt > row.observedAt }) == true {
                parts.append(copy.core("older count"))
            } else if let amount = spare[id] {
                let holds = reasons[id] ?? [:]
                for reason in holds.keys.sorted().prefix(3) { parts.append(copy.core("keep %@ for %@", copy.number(holds[reason] ?? 0), reason)) }
                if holds.count > 3 {
                    let total = (counts[id] ?? 0) - amount
                    parts.append(copy.coreCount("%2$@ held across %1$lld plans · check remaining goals", holds.count, copy.number(total)))
                }
                let remainder = copy.core("%@ spare", copy.number(amount))
                parts.append(remainder)
                if amount > 0 {
                    let item = items[id]
                    if let value = unitSellPrice(id), value > 0 {
                        parts.append(copy.core("%@ %@ each, %@ total", value.formatted(), unit, (Double(value) * Double(amount)).formatted()))
                        showedUnitPrice = true
                    }
                    if let gift = gifts(for: id, copy: copy) { parts.append(gift) }
                    let links = Set((item?["cooksInto"]?.array ?? []).compactMap { $0["id"]?.string })
                    let options = dishes.compactMap { key, dish -> (String, Int, String)? in
                        guard recipes[key]?.isMaterialCraft != true else { return nil }
                        return dish.suggestion(for: id, linked: links.contains(key), spare: spare).map { (key, $0.rank, $0.label) }
                    }.sorted { ($0.1, $0.2, $0.0) < ($1.1, $1.2, $1.0) }
                    for (key, _, detail) in options.prefix(3) {
                        let shownDetail = copy.isTool ? detail
                            : (dishes[key]?.suggestion(for: id, linked: links.contains(key), spare: spare, copy: copy)?.label ?? detail)
                        parts.append(shown.insert(key).inserted ? shownDetail : dishes[key]?.name ?? key)
                    }
                    if options.count > 3 { parts.append(copy.coreCount("+%1$lld dishes", options.count - 3)) }
                    if parts.last == remainder { parts.append(copy.core("uses unknown")) }
                }
            }
            if !showedUnitPrice, let value = unitSellPrice(id) {
                parts.append(copy.core("Listed normal price · %@ %@ each", copy.number(value), unit))
            }
            if id.hasPrefix("critter.") {
                let canReserve = (spare[id] ?? 0) > 0 && (keep[id] ?? 0) == 0
                if let advice = galleryAdvice(for: id, canReserve: canReserve, keep: keep, copy: copy) {
                    parts.append(advice)
                }
                switch listedRarity(id) {
                case "rare": parts.append(copy.core("Listed rarity · rare"))
                case "uncommon": parts.append(copy.core("Listed rarity · uncommon"))
                default: parts.append(copy.core("No rarity listed"))
                }
            }
            lines.append(parts.joined(separator: " · "))
        }
        if page.isEmpty { lines.append(copy.isTool ? "No stacks at this offset. Start at offset 0." : copy.core("There are no more stacks on this page. Ask Sprout to start from the first stack.")) }
        else if offset + page.count < stacks.count { lines.append(copy.isTool ? "More stacks · offset \(offset + page.count)" : copy.core("Ask Sprout for the rest of the bag.")) }
        return .review(text: lines.joined(separator: "\n"), display: nil)
    }
}
