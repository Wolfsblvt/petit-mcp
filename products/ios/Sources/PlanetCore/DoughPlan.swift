import Foundation

/// Each cook and sale competes for the same spare units. Keep the full set of holds on the page.
public struct DoughPlan: Sendable {
    public let introduction: String
    public let sales, market, holds, recounts, checks, conditions, catches, gathering, cooking: [String]
    public let notices: [String]
    public let unavailable: Set<String>
    /// One priced example from each approach, in the same order as the written comparison.
    let cardOptions: [AnswerCard.Choice.Option]
    let bidExpiry: Date?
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

    /// Amounts use different units and conditions, so the picture compares without naming a winner.
    public func card(sample: Bool, shopUnavailable: Bool) -> AnswerCard {
        var cautions = [String(localized: "Excerpt · See the written answer for all options and what to keep.", bundle: .module)]
        if !holds.isEmpty {
            cautions.append(String(localized: "Keep supplies reserved for your goals and collection.", bundle: .module))
        }
        if !recounts.isEmpty || !checks.isEmpty {
            cautions.append(String(localized: "Some bag counts or items need a check.", bundle: .module))
        }
        if shopUnavailable || !unavailable.isEmpty || !notices.isEmpty {
            cautions.append(String(localized: "Some sources were unavailable or saved. Check the written answer before selling.", bundle: .module))
        }
        if sample {
            cautions.append(String(localized: "Sample prices at the time of the reading.", bundle: .module))
        }
        let basis = String(localized: "Listed prices and estimates. What you can earn in a visit is unknown.", bundle: .module)
        let actions: [AnswerCard.Action] = [.openDoughGuide]
        let headline = cardOptions.isEmpty ? String(localized: "No priced options confirmed", bundle: .module)
            : String(localized: "Compare ways to earn Dough", bundle: .module)
        return AnswerCard(kind: .dough, eyebrow: String(localized: "Earn Dough tonight", bundle: .module),
                          headline: headline, picture: cardOptions.isEmpty ? nil : .choice(.init(cardOptions)),
                          summary: [basis], cautions: cautions,
                          expires: sample ? nil : bidExpiry.map {
                              .init(String(localized: "Quoted crop bids end", bundle: .module), $0)
                          }, actions: actions)
    }
}

/// Each route uses the same spare stock. A dish trades away the listed raw sale, and a catch may be needed first.
struct DoughOuting {
    var holds: [String: String] = [:]
    var catches: [String] = []
    var gathering: [String] = []
    var catchOption: AnswerCard.Choice.Option?
    var gatherOption: AnswerCard.Choice.Option?
}

extension BagReview {
    private func earningItemName(_ id: String, fallback: String, earning: Earnings) -> String {
        guard earning.presentation == .player else { return name(id) ?? fallback }
        if let grade = earning.grades.first(where: { $0.id == id }) { return grade.name }
        return GameNames().playerName(id, fallback: name(id) ?? fallback)
    }

    func unitPrice(_ key: String) -> Double? {
        let price = items[key]?["sellPrice"] ?? items[key]?["sell_price"]
        return price?.listedPrice ?? price?["game"]?.listedPrice
    }

    func outingOptions(_ earning: Earnings) -> DoughOuting {
        let copy = earning.presentation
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
            let matchedRules = rules.filter { rule in
                guard let object = rule.object else { return false }
                return CatchGuide.ruleFit(object, question) != nil
            }
            let windows = CatchGuide.listedWindows(matchedRules, localized: copy == .player)
            let habitat = row.place ?? copy.core("check habitat")
            let status = result.holds[row.id].map { copy.core("keep first for ") + $0 } ?? {
                switch row.status {
                case .newToYou: copy.core("new to you")
                case .discovered: copy.core("discovered")
                case .donated: copy.core("donated")
                case .unknown, nil: copy.core("unknown")
                }
            }()
            let fit: String
            if !row.unconfirmed.isEmpty {
                fit = copy.core("check ") + copy.names(row.unconfirmed)
            } else {
                switch row.fit {
                case .listed: fit = copy.core("listed")
                case .open: fit = copy.core("open")
                case .unconfirmed: fit = copy.core("unconfirmed")
                case nil: fit = copy.core("check conditions")
                }
            }
            var line = copy.core("Catch %@ · %@ %@ at one star · %@ · %@ · %@", row.name, row.sellPrice?.formatted() ?? "?", currency, habitat, fit, status)
            if let window = windows.first { line += " · " + window }
            result.catches.append(line)
            if result.catchOption == nil, let price = row.sellPrice {
                let amount = price.formatted(.number.locale(PlayerLanguage.locale))
                let window = CatchGuide.listedWindows(matchedRules, localized: true).first
                var notes = [row.place, window, String(localized: "Check access, conditions and collection marks.", bundle: .module)]
                    .compactMap { $0 }
                if result.holds[row.id] != nil {
                    notes.append(String(localized: "Keep the first catch for your collection.", bundle: .module))
                }
                result.catchOption = .init(String(localized: "Catch · \(row.name)", bundle: .module),
                    amount: String(localized: "\(amount) \(currency) at one star", bundle: .module), notes: notes)
            }
        }
        for row in priced.filter({ result.holds[$0.id] != nil }).prefix(3) where !priced.prefix(3).contains(where: { $0.id == row.id }) {
            result.catches.append(copy.core("Keep the first %@ for %@.", row.name,
                                            result.holds[row.id] ?? copy.core("your collection")))
        }
        if marks.unmatched > 0 { result.catches.append(copy.coreCount("Check %1$lld unmatched creature notes before selling.", marks.unmatched)) }
        if priced.isEmpty { result.catches.append(copy.core("No priced catches matched these conditions.")) }

        // The forage table includes crops, planted flowers and wardrobe rewards. Require a gathering clue.
        let goods = items.values.filter { $0["kind"]?.string == "forage" }
        var away: [String] = []
        var gathering: [(price: Double, id: String, name: String, clue: String, line: String)] = []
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
            let label = name(id) ?? id
            let line = copy.core("Gather %@ · %@ %@ each · %@%@ · check access", label, price.formatted(), currency, clue, season)
            gathering.append((price, id, label, clue, line))
        }
        if let line = question.home.elsewhere(away) { result.gathering.append(line) }
        gathering.sort { (-$0.price, $0.id) < (-$1.price, $1.id) }
        result.gathering += gathering.prefix(3).map(\.line)
        if gathering.isEmpty { result.gathering.append(copy.core("No priced gathering clues matched.")) }
        if let first = gathering.first {
            let amount = first.price.formatted(.number.locale(PlayerLanguage.locale))
            result.gatherOption = .init(String(localized: "Gather · \(first.name)", bundle: .module),
                amount: String(localized: "\(amount) \(currency) each", bundle: .module),
                notes: [first.clue, String(localized: "Check access and season.", bundle: .module)])
        }
        return result
    }

    /// Ask the existing sale planner for a whole route, preserving its expiry and home-only fallback.
    private func market(_ earning: Earnings, spare: [String: Int])
        -> (bids: [String: HarvestBreakdown.Line], note: String?, expiry: Date?) {
        let copy = earning.presentation
        guard var shop = earning.shop else { return ([:], nil, nil) }
        var byMarket: [String: String] = [:]
        var harvest: [HarvestStack] = []
        for grade in earning.grades where (spare[grade.id] ?? 0) > 0 {
            byMarket[grade.itemID] = grade.id
            harvest.append(HarvestStack(crop: grade.itemID, quantity: spare[grade.id] ?? 0))
        }
        guard !harvest.isEmpty else { return ([:], nil, nil) }
        let time = earning.priceTime
        let homeOnly = shop.board.map { $0.observedAt > time || time >= (shop.comparisonEnd ?? time) } ?? true
        if homeOnly { shop.board = nil }
        let advice = shop.harvestAdvice(harvest, at: time, exactItemIDs: true, travel: SaleTravel(homeOnly: homeOnly),
                                        language: copy)
        guard let route = advice.harvest else { return ([:], advice.text, nil) }
        var bids: [String: HarvestBreakdown.Line] = [:]
        for line in route.lines {
            guard let marketID = line.marketID, let id = byMarket[marketID], line.unitPrice != nil else { continue }
            bids[id] = line
        }
        var note = copy.core("Starmigo · %@ · expires %@ · check this shop", route.homeTime.ISO8601Format(), route.endsAt.ISO8601Format())
        if let board = route.boardTime { note += copy.core(" · board %@", board.ISO8601Format()) }
        if let warning = route.warning { note += " · " + warning }
        return (bids, note, bids.isEmpty ? nil : route.endsAt)
    }

    private func cooking(_ earning: Earnings, prices: [String: Double], spare: [String: Int])
        -> (lines: [String], option: AnswerCard.Choice.Option?) {
        let copy = earning.presentation
        let currency = GameMoney.name("Dough", language: language)
        let level = plan.chefLevelEvidence(stated: nil, at: now)?.level
        let guide = earning.menu
        let menu = Dictionary(grouping: guide?.dishes ?? [], by: \.id)
        let readings = CookingReadings(plan.cookingReports, at: now)
        let cookware = readings.cookware
        let counts = spare.filter { $0.value > 0 }
        var choices: [(about: Bool, better: Bool, rank: Int, upside: Double, gain: Double, id: String, line: String,
                       option: AnswerCard.Choice.Option)] = []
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
            let ingredients = used.keys.sorted().map { id in
                "\(used[id] ?? 0) × \(earningItemName(id, fallback: id, earning: earning))"
            }.joined(separator: ", ")
            let check = !dish.exact || dish.slots.contains { $0.partial || $0.requiresGradeCheck == true }
            let rank = (dish.learned ? 0 : 2) + (check ? 1 : 0)
            let unlock = dish.learned ? copy.core("learned") : copy.core("check unlock")
            let detail = check ? copy.core(" · check card quantities and grades") : ""
            let action = better ? copy.core("Cook instead") : copy.core("Compare cooking")
            let value = sale.line(normalRaw: normal, sellRaw: raw, currency: currency, language: copy)
            let line = "\(action) · \(dish.name) · \(ingredients) · \(value) · \(unlock)\(detail)"
            // A dish that uses an item the player named answers their question first.
            let about = earning.named.isEmpty || !earning.named.isDisjoint(with: used.keys)
            let numberStyle = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...2)).locale(PlayerLanguage.locale)
            let amount = estimate.map { range in
                let low = range.lowerBound.formatted(numberStyle)
                let high = range.upperBound.formatted(numberStyle)
                let value = low == high ? low : "\(low)–\(high)"
                return String(localized: "About \(value) \(currency) per dish", bundle: .module)
            }
            var notes = [ingredients]
            if let raw {
                let value = raw.formatted(numberStyle)
                notes.append(String(localized: "Ingredients sold raw · \(value) \(currency)", bundle: .module))
            }
            notes.append(String(localized: "Requires a successful cook. Check ingredients and unlocks.", bundle: .module))
            let option = AnswerCard.Choice.Option(String(localized: "Cook · \(dish.name)", bundle: .module),
                                                  amount: amount, notes: notes)
            choices.append((about, better, rank, upside, gain, id, line, option))
        }
        choices.sort { ($0.about ? 0 : 1, $0.better ? 0 : 1, $0.rank, -$0.upside, -$0.gain, $0.id)
            < ($1.about ? 0 : 1, $1.better ? 0 : 1, $1.rank, -$1.upside, -$1.gain, $1.id) }
        return (choices.prefix(3).map(\.line), choices.first?.option)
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
        let copy = earning.presentation
        let currency = GameMoney.name("Dough", language: language)
        let question = earning.question
        let time = earning.minutes.map { copy.core("%@ min", $0) + " · " } ?? ""
        let introduction = copy.core("%@Miracle Parade · prices per item. No rates or session total. Keep needed catches and check unknown marks.", time)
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
        var sellOption: AnswerCard.Choice.Option?
        for id in ordered.prefix(max(3, earning.named.count)) {
            guard let row = latest[id], let price = prices[id] else { continue }
            let source: String
            if let destination = route.bids[id]?.destination {
                source = destination == "home" ? copy.core("home") : destination
            } else {
                source = id.hasPrefix("critter.") ? copy.core("normal, one star · check marks") : copy.core("normal")
            }
            let label = earningItemName(id, fallback: row.label, earning: earning)
            let date = row.origin == .thisCheck ? copy.core("said now, unsaved") : copy.stamp(row.observedAt)
            lines.append(copy.core("Sell %@ spare %@ · %@ %@ each · %@ · %@", spare[id] ?? 0, label, price.formatted(), currency, source, date))
            if sellOption == nil {
                let amount = price.formatted(.number.locale(PlayerLanguage.locale))
                let count = (spare[id] ?? 0).formatted(.number.locale(PlayerLanguage.locale))
                let stamp = row.observedAt.formatted(.dateTime.year().month().day().hour().minute().locale(PlayerLanguage.locale))
                let countSource = row.origin == .thisCheck ? String(localized: "Reported for this answer, unsaved", bundle: .module)
                    : String(localized: "Bag count recorded \(stamp)", bundle: .module)
                let priceSource = route.bids[id] != nil ? String(localized: "Crop bid · Recheck before selling", bundle: .module)
                    : String(localized: "Listed sell price · Check in game", bundle: .module)
                sellOption = .init(String(localized: "Sell · \(count) spare \(label)", bundle: .module),
                    amount: String(localized: "\(amount) \(currency) each", bundle: .module), notes: [priceSource, countSource])
            }
        }
        if ordered.isEmpty { lines.append(stacks.isEmpty ? copy.core("No counts yet. Count what you have and note gifts to keep. With an empty bag, start with the codes and with any catch. The best-paid ones may be rare.") : copy.core("No priced spare stacks.")) }
        let unpriced = spare.keys.filter { (spare[$0] ?? 0) > 0 && prices[$0] == nil }
        if !unpriced.isEmpty { lines.append(copy.coreCount("Check prices for %1$lld other spare stacks.", unpriced.count)) }
        let sales = lines
        let market = [route.note].compactMap { $0 }
        lines = []
        for id in reasons.keys.sorted() {
            guard let held = reasons[id] else { continue }
            let why = held.keys.sorted().map { copy.core("%@ for %@", held[$0] ?? 0, $0) }.joined(separator: ", ")
            let date = latest[id].map { copy.stamp($0.observedAt) } ?? copy.core("check count")
            lines.append(copy.core("Keep %@ · %@ · %@", earningItemName(id, fallback: id, earning: earning), why, date))
        }
        let holds = lines
        let recounts = recount.keys.sorted().map { id in
            "\(earningItemName(id, fallback: id, earning: earning)) · \(recount[id] ?? "Recount")"
        }
        lines = []
        if question.region != .starsea { lines.append(question.home.note) }
        if !question.labels.isEmpty { lines.append(question.labels.joined(separator: " · ")) }
        var unknown: [String] = []
        if let seasonNotice = question.seasonNotice { lines.append(seasonNotice) }
        if question.season == nil && !question.wholeYear { unknown.append(copy.core("season changes species and forage")) }
        if question.hour == nil { unknown.append(copy.core("game hour changes catch windows")) }
        if question.weather == nil { unknown.append(copy.core("weather changes appearances")) }
        unknown.append(copy.core("unlocked places limit where you can go"))
        lines.append(copy.core("Check ") + unknown.joined(separator: " · "))
        let cooked = cooking(earning, prices: prices, spare: spare)
        var dishes = cooked.lines
        if dishes.isEmpty && !stacks.isEmpty { dishes.append(copy.core("No dish matched these spare ingredients.")) }
        else if !dishes.isEmpty { dishes.insert(copy.core("Estimates are for a successful cook. Raw uses a quoted bid where available."), at: 0) }
        return DoughPlan(introduction: introduction, sales: sales, market: market, holds: holds, recounts: recounts,
                         checks: checks, conditions: lines, catches: outing.catches, gathering: outing.gathering,
                         cooking: dishes, notices: earning.notices, unavailable: earning.unavailable,
                         cardOptions: [sellOption, outing.catchOption, outing.gatherOption, cooked.option].compactMap { $0 },
                         bidExpiry: route.expiry)
    }
}
