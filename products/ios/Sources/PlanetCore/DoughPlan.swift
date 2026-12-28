import Foundation

/// Each cook and sale competes for the same spare units. Keep the full set of holds on the page.
public struct DoughPlan: Sendable {
    public let introduction: String
    public let sales, market, holds, recounts, checks, conditions, catches, gathering, cooking: [String]
    public let notices: [String]
    public let unavailable: Set<String>
    /// Listed codes that pay Dough, in one line.
    public internal(set) var codes: String?

    public var text: String {
        var lines = [introduction] + sales + market
        lines += holds.prefix(3)
        lines += recounts.prefix(3)
        lines += checks.prefix(3)
        lines += conditions + catches + gathering + cooking + [codes].compactMap { $0 }
        return lines.joined(separator: "\n")
    }
}

/// Each route uses the same spare stock. A dish trades away the listed raw sale, and a catch may be needed first.
struct DoughOuting {
    var holds: [String: String] = [:]
    var catches: [String] = []
    var gathering: [String] = []
}

extension BagReview {
    func unitPrice(_ key: String) -> Double? {
        let price = items[key]?["sellPrice"] ?? items[key]?["sell_price"]
        return price?.listedPrice ?? price?["game"]?.listedPrice
    }

    func outingOptions(_ earning: Earnings) -> DoughOuting {
        let question = earning.question
        let currency = GameMoney.name("Dough", language: language)
        let creatures = items.values.filter { $0["kind"]?.string == "critter" }
        let marks = CatchGuide.marks(for: creatures, plan: plan, language: language)
        var result = DoughOuting()
        result.holds = collectionHolds(marks.evidence)
        let catches = CatchGuide.answer(question, table: creatures, plan: earning.hasPlanet ? plan : nil,
                                        skipOnesIHave: false, limit: creatures.count, offset: 0, notice: nil)
        result.catches += catches.elsewhere
        let priced = catches.rows.filter { ($0.sellPrice ?? 0) > 0 && $0.kind != nil }
        for row in priced.prefix(3) {
            let rules = items[row.id]?["spawn"]?.array ?? []
            let windows = CatchGuide.listedWindows(rules.filter { rule in
                guard let object = rule.object else { return false }
                return CatchGuide.ruleFit(object, question) != nil
            })
            let habitat = row.place ?? "check habitat"
            let status = result.holds[row.id].map { "keep first for " + $0 } ?? row.status?.rawValue ?? "unknown"
            let fit = row.unconfirmed.isEmpty ? row.fit?.rawValue ?? "check conditions" : "check " + row.unconfirmed.joined(separator: ", ")
            var line = "Catch \(row.name) · \(row.sellPrice?.formatted() ?? "?") \(currency) at one star · \(habitat) · \(fit) · \(status)"
            if let window = windows.first { line += " · " + window }
            result.catches.append(line)
        }
        for row in priced.filter({ result.holds[$0.id] != nil }).prefix(3) where !priced.prefix(3).contains(where: { $0.id == row.id }) {
            result.catches.append("Keep the first \(row.name) for \(result.holds[row.id] ?? "your collection").")
        }
        if marks.unmatched > 0 { result.catches.append("Check \(marks.unmatched) unmatched creature notes before selling.") }
        if priced.isEmpty { result.catches.append("No priced catches matched these conditions.") }

        // The forage table includes crops, planted flowers and wardrobe rewards. Require a gathering clue.
        let goods = items.values.filter { $0["kind"]?.string == "forage" }
        var away: [String] = []
        var gathering: [(price: Double, id: String, line: String)] = []
        for (id, item) in items where id.hasPrefix("forage.") {
            guard let price = unitPrice(id), price > 0 else { continue }
            guard item.facts(["Crop", "Grown from", "Growth"], language: language).isEmpty,
                  let clue = item.facts(["Grows on", "Found in", "Picked from", "Dropped by", "Dropped when chopping"],
                                        language: language).first else { continue }
            let seasons = CatchGuide.seasonNames(item["seasons"])
            if let season = question.season, let seasons, !seasons.contains(season.rawValue) { continue }
            var places = HomeGalaxy.places(item)
            if places.isEmpty, let source = item.facts(["Grows on", "Dropped when chopping", "Picked from"], language: "eng").first {
                let trees = HomeGalaxy.treePlaces(goods, sources: HomeGalaxy.treeNames(source))
                places = Set(trees.values.flatMap { $0 })
            }
            if let region = question.region, !places.isEmpty, !places.contains(region) {
                if let other = question.home.other, places == [other] { away.append(name(id) ?? id) }
                continue
            }
            let season = seasons.map { " · " + $0.joined(separator: ", ") } ?? ""
            let line = "Gather \(name(id) ?? id) · \(price.formatted()) \(currency) each · \(clue)\(season) · check access"
            gathering.append((price, id, line))
        }
        if let line = question.home.elsewhere(away) { result.gathering.append(line) }
        gathering.sort { (-$0.price, $0.id) < (-$1.price, $1.id) }
        result.gathering += gathering.prefix(3).map(\.line)
        if gathering.isEmpty { result.gathering.append("No priced gathering clues matched.") }
        return result
    }

    /// Ask the existing sale planner for a whole route, preserving its expiry and home-only fallback.
    private func market(_ earning: Earnings, spare: [String: Int]) -> (bids: [String: HarvestBreakdown.Line], note: String?) {
        guard var shop = earning.shop else { return ([:], nil) }
        var byMarket: [String: String] = [:]
        var harvest: [HarvestStack] = []
        for grade in earning.grades where (spare[grade.id] ?? 0) > 0 {
            byMarket[grade.itemID] = grade.id
            harvest.append(HarvestStack(crop: grade.itemID, quantity: spare[grade.id] ?? 0))
        }
        guard !harvest.isEmpty else { return ([:], nil) }
        let time = earning.priceTime
        let homeOnly = shop.board.map { $0.observedAt > time || time >= (shop.comparisonEnd ?? time) } ?? true
        if homeOnly { shop.board = nil }
        let advice = shop.harvestAdvice(harvest, at: time, exactItemIDs: true, travel: SaleTravel(homeOnly: homeOnly))
        guard let route = advice.harvest else { return ([:], advice.text) }
        var bids: [String: HarvestBreakdown.Line] = [:]
        for line in route.lines {
            guard let marketID = line.marketID, let id = byMarket[marketID], line.unitPrice != nil else { continue }
            bids[id] = line
        }
        var note = "Starmigo · \(route.homeTime.ISO8601Format()) · expires \(route.endsAt.ISO8601Format()) · check this shop"
        if let board = route.boardTime { note += " · board \(board.ISO8601Format())" }
        if let warning = route.warning { note += " · " + warning }
        return (bids, note)
    }

    private func cooking(_ earning: Earnings, prices: [String: Double], spare: [String: Int]) -> [String] {
        let currency = GameMoney.name("Dough", language: language)
        let level = plan.chefLevelEvidence(stated: nil, at: now)?.level
        let guide = earning.menu
        let menu = Dictionary(grouping: guide?.dishes ?? [], by: \.id)
        let readings = CookingReadings(plan.cookingReports, at: now)
        let cookware = readings.cookware
        let counts = spare.filter { $0.value > 0 }
        var choices: [(about: Bool, better: Bool, rank: Int, upside: Double, gain: Double, id: String, line: String)] = []
        for (id, dish) in dishes where !dish.blocked && recipes[id]?.isMaterialCraft != true {
            guard !dish.slots.isEmpty else { continue }
            let entry = menu[id]?.first
            if entry?.fixedSellPrice != nil || entry?.cookingCategory == "Miracle Feast" { continue }
            if let level, let required = entry?.level, required > level { continue }
            if CookingReadings.cookwareCheck(for: entry?.cookware, in: cookware) != nil { continue }
            let needed = dish.slots.map(\.quantity)
            let uses = allocate(dish.slots, needed: needed, counts: counts).used
            guard zip(needed, uses).allSatisfy({ $0.0 == $0.1.values.reduce(0, +) }) else { continue }
            var used: [String: Int] = [:]
            for slot in uses {
                for (id, amount) in slot { used[id, default: 0] += amount }
            }
            let normal = ingredientTotal(used, price: unitPrice)
            let raw = ingredientTotal(used) { prices[$0] ?? unitPrice($0) }
            let sale = entry.flatMap { guide?.sale(for: $0, readings: readings) } ?? DishSale()
            let estimate = sale.estimate(raw: normal)
            let gain = raw.flatMap { price in estimate.map { $0.lowerBound - price } } ?? -Double.infinity
            let upside = raw.flatMap { price in estimate.map { $0.upperBound - price } } ?? -Double.infinity
            let better = gain > 0
            let ingredients = used.keys.sorted().map { "\(used[$0] ?? 0) × \(name($0) ?? $0)" }.joined(separator: ", ")
            let check = !dish.exact || dish.slots.contains { $0.partial || $0.requiresGradeCheck == true }
            let rank = (dish.learned ? 0 : 2) + (check ? 1 : 0)
            let unlock = dish.learned ? "learned" : "check unlock"
            let detail = check ? " · check card quantities and grades" : ""
            let action = better ? "Cook instead" : "Compare cooking"
            let line = "\(action) · \(dish.name) · \(ingredients) · \(sale.line(normalRaw: normal, sellRaw: raw, currency: currency)) · \(unlock)\(detail)"
            // A dish that uses an item the player named answers their question first.
            let about = earning.named.isEmpty || !earning.named.isDisjoint(with: used.keys)
            choices.append((about, better, rank, upside, gain, id, line))
        }
        choices.sort { ($0.about ? 0 : 1, $0.better ? 0 : 1, $0.rank, -$0.upside, -$0.gain, $0.id)
            < ($1.about ? 0 : 1, $1.better ? 0 : 1, $1.rank, -$1.upside, -$1.gain, $1.id) }
        return choices.prefix(3).map(\.line)
    }

    private func ingredientTotal(_ used: [String: Int], price: (String) -> Double?) -> Double? {
        var total = 0.0
        for (id, count) in used {
            guard let unit = price(id) else { return nil }
            total += unit * Double(count)
        }
        return total
    }

    func earningsReport(_ earning: Earnings, outing: DoughOuting, spare: [String: Int],
                        reasons: [String: [String: Int]], recount: [String: String], checks: [String]) -> DoughPlan {
        let currency = GameMoney.name("Dough", language: language)
        let question = earning.question
        let time = earning.minutes.map { "\($0) min · " } ?? ""
        let introduction = "\(time)Miracle Parade · prices per item. No rates or session total. Keep needed catches and check unknown marks."
        var lines: [String] = []
        let route = market(earning, spare: spare)
        var prices: [String: Double] = [:]
        for (id, count) in spare where count > 0 {
            if let price = route.bids[id]?.unitPrice { prices[id] = Double(price) }
            else if let value = unitPrice(id), value > 0 { prices[id] = value }
        }
        let ordered = prices.keys.sorted {
            (earning.named.contains($0) ? 0 : 1, -(prices[$0] ?? 0), $0) < (earning.named.contains($1) ? 0 : 1, -(prices[$1] ?? 0), $1)
        }
        let latest = plan.latestCatalogueStacks
        for id in ordered.prefix(max(3, earning.named.count)) {
            guard let row = latest[id], let price = prices[id] else { continue }
            let source = route.bids[id]?.destination ?? (id.hasPrefix("critter.") ? "normal, one star · check marks" : "normal")
            let label = name(id) ?? row.label
            let date = row.origin == .thisCheck ? "said now, unsaved" : row.observedAt.ISO8601Format()
            lines.append("Sell \(spare[id] ?? 0) spare \(label) · \(price.formatted()) \(currency) each · \(source) · \(date)")
        }
        if ordered.isEmpty { lines.append(stacks.isEmpty ? "No counts yet. Count what you have and note gifts to keep. With an empty bag, start with the codes and with any catch. The best-paid ones may be rare." : "No priced spare stacks.") }
        let unpriced = spare.keys.filter { (spare[$0] ?? 0) > 0 && prices[$0] == nil }
        if !unpriced.isEmpty { lines.append("Check prices for \(unpriced.count) other spare stacks.") }
        let sales = lines
        let market = [route.note].compactMap { $0 }
        lines = []
        for id in reasons.keys.sorted() {
            guard let held = reasons[id] else { continue }
            let why = held.keys.sorted().map { "\(held[$0] ?? 0) for \($0)" }.joined(separator: ", ")
            let date = latest[id]?.observedAt.ISO8601Format() ?? "check count"
            lines.append("Keep \(name(id) ?? id) · \(why) · \(date)")
        }
        let holds = lines
        let recounts = recount.keys.sorted().map { id in
            "\(name(id) ?? id) · \(recount[id] ?? "Recount")"
        }
        lines = []
        if question.region != .starsea { lines.append(question.home.note) }
        if !question.labels.isEmpty { lines.append(question.labels.joined(separator: " · ")) }
        var unknown: [String] = []
        if let seasonNotice = question.seasonNotice { lines.append(seasonNotice) }
        if question.season == nil && !question.wholeYear { unknown.append("season changes species and forage") }
        if question.hour == nil { unknown.append("game hour changes catch windows") }
        if question.weather == nil { unknown.append("weather changes appearances") }
        unknown.append("unlocked places limit where you can go")
        lines.append("Check " + unknown.joined(separator: " · "))
        var dishes = cooking(earning, prices: prices, spare: spare)
        if dishes.isEmpty && !stacks.isEmpty { dishes.append("No dish matched these spare ingredients.") }
        else if !dishes.isEmpty { dishes.insert("Estimates are for a successful cook. Raw uses a quoted bid where available.", at: 0) }
        return DoughPlan(introduction: introduction, sales: sales, market: market, holds: holds, recounts: recounts,
                         checks: checks, conditions: lines, catches: outing.catches, gathering: outing.gathering,
                         cooking: dishes, notices: earning.notices, unavailable: earning.unavailable)
    }
}
