import Foundation

extension CatchGuide.Answer {
    /// Collection status comes from individual journal marks. Public catch conditions are separate evidence.
    public func card(offset: Int, sample: Bool, names: GameNames? = nil) -> AnswerCard? {
        // The same-spot operation returns a route report, with a different shape from the catch list.
        guard spotReport == nil else { return nil }
        let eyebrow = String(localized: "What can I catch?", bundle: .module)
        let evidence = savedReference.map {
            [AnswerCard.Evidence(String(localized: "Saved creature reference", bundle: .module), $0)]
        } ?? []
        let needed = rows.filter { $0.status == .newToYou }.prefix(3)
        let unmarked = rows.filter { $0.status == nil || $0.status == .unknown }.prefix(3)
        let owned = rows.filter { $0.status == .discovered || $0.status == .donated }.prefix(3)
        var cautions = [String(localized: "Listed windows are possibilities. Check conditions and access in game.", bundle: .module)]
        cautions += currentConditionNotes(copy: .player)
        if !rows.isEmpty || nextOffset != nil || offset > 0 {
            cautions.append(String(localized: "Excerpt · See the written answer or guide for more.", bundle: .module))
        }
        if youHave == nil {
            cautions.append(String(localized: "Open a planet to check your saved collection marks.", bundle: .module))
        } else if let shownWithoutOnesYouHave {
            let count = shownWithoutOnesYouHave.formatted(.number.locale(PlayerLanguage.locale))
            cautions.append(String(localized: "Discovered and donated catches hidden. Remaining matches: \(count)", bundle: .module))
        }
        if unmatchedNotes > 0 {
            cautions.append(String(localized: "Some saved creature notes could not be matched.", bundle: .module))
        }
        if sample { cautions.append(String(localized: "Sample creatures", bundle: .module)) }
        if question.seasonNotice != nil && !question.wholeYear {
            cautions.append(question.season == nil ? String(localized: "Current season unavailable. Check it in game.", bundle: .module)
                : String(localized: "Season inferred from the published calendar. Check it in game.", bundle: .module))
        }
        let headline = rows.isEmpty
            ? String(localized: "No catches on this page", bundle: .module)
            : String(localized: "Catches for these conditions", bundle: .module)
        let sections: [AnswerCard.Section] = [
            .init(String(localized: "Still needed", bundle: .module), rows: needed.map { catchCardRow($0, names: names) }),
            .init(String(localized: "No saved mark", bundle: .module), rows: unmarked.map { catchCardRow($0, names: names) }),
            .init(String(localized: "Already discovered or donated", bundle: .module), rows: owned.map { catchCardRow($0, names: names) }),
        ]
        return AnswerCard(kind: .catchNow, eyebrow: eyebrow, headline: headline, summary: cardConditions,
                          sections: sections, cautions: cautions, evidence: evidence,
                          actions: [.openCatchGuide])
    }

    var cardConditions: [String] {
        let kind: String? = switch question.kind {
        case .fish: String(localized: "Fish", bundle: .module)
        case .bug: String(localized: "Bugs", bundle: .module)
        case .shore: String(localized: "Shore creatures", bundle: .module)
        case nil: nil
        }
        let season = question.season?.cardLabel
            ?? (question.wholeYear ? String(localized: "Whole year", bundle: .module) : nil)
        let time = question.hour.map { hour in
            let clock = "\(hour):00"
            if let server = question.clock?.server {
                return String(localized: "\(clock) in game · \(server.title())", bundle: .module)
            }
            return String(localized: "\(clock) in game", bundle: .module)
        }
        return [kind, question.habitat.map { CreatureGuide.habitatTitle($0, copy: .player) }, question.region?.title(copy: .player),
                season, time, question.weather?.cardLabel].compactMap { $0 }
    }

    func catchCardRow(_ row: CatchGuide.Row, names: GameNames?) -> AnswerCard.Row {
        var details = [row.place].compactMap { $0 }.map { AnswerCard.Detail($0) }
        let fit: String? = switch row.fit {
        case .listed: String(localized: "Matches a listed window", bundle: .module)
        case .open: String(localized: "No limit listed for these conditions", bundle: .module)
        case .unconfirmed: String(localized: "Conditions unconfirmed", bundle: .module)
        case nil: nil
        }
        if let fit { details.append(.init(fit)) }
        if !row.outNow { details.append(.init(String(localized: "Not out right now", bundle: .module))) }
        let windows = row.spawnRules.filter { rule in
            guard let object = rule.object, let window = CatchGuide.ruleFit(object, question) else { return false }
            return row.fit == nil || window.fit == row.fit
        }
        details += CatchGuide.listedWindows(Array(windows.prefix(2)), localized: true).map { .init($0) }
        let markKinds: Set<String> = switch row.status {
        case .newToYou: ["wanted", "not_donated"]
        case .donated: ["donated"]
        case .discovered: ["discovered"]
        case .unknown, nil: []
        }
        if let latest = row.marks.filter({ markKinds.contains($0.kind) }).compactMap({ PlanetReading.instant($0.observedAt) }).max() {
            let stamp = latest.formatted(.dateTime.year().month().day().hour().minute().locale(PlayerLanguage.locale))
            details.append(.init(String(localized: "Collection mark recorded \(stamp)", bundle: .module)))
        }
        let value: String
        let mark: AnswerCard.Mark
        switch row.status {
        case .newToYou:
            value = String(localized: "Still needed", bundle: .module)
            mark = .short
        case .donated:
            value = String(localized: "Donated", bundle: .module)
            mark = .ready
        case .discovered:
            value = String(localized: "Discovered", bundle: .module)
            mark = .ready
        case .unknown, nil:
            value = String(localized: "No saved mark", bundle: .module)
            mark = .check
        }
        return .init(names?.playerName(row.id, fallback: row.name) ?? row.name, mark: mark, value: value, details: details)
    }
}

extension CreatureGuide.Season {
    var cardLabel: String {
        switch self {
        case .spring: String(localized: "Spring", bundle: .module)
        case .summer: String(localized: "Summer", bundle: .module)
        case .autumn: String(localized: "Autumn", bundle: .module)
        case .winter: String(localized: "Winter", bundle: .module)
        }
    }
}

extension CreatureGuide.Weather {
    var cardLabel: String {
        switch self {
        case .rain: String(localized: "Rain", bundle: .module)
        case .snow: String(localized: "Snow", bundle: .module)
        case .dry: String(localized: "Dry", bundle: .module)
        }
    }
}

extension ShopAnswer {
    /// Budget fits apply to individual published offers. The catalogue does not establish current stock.
    public func card(offset: Int, names: GameNames? = nil, copy: AdviceLanguage = .tool) -> AnswerCard {
        let eyebrow = String(localized: "Where do I buy it?", bundle: .module)
        let actions: [AnswerCard.Action] = [.openShopGuide]
        var cautions = [String(localized: "Check stock, unlocks and purchase limits in game.", bundle: .module)]
        if !giftariumRead {
            cautions.append(String(localized: "Giftarium prices unavailable.", bundle: .module))
        }
        let headline: String
        var sections: [AnswerCard.Section] = []
        switch kind {
        case .offers:
            if standing.count > 5 || conditional.count > 3 || nextOffset != nil || offset > 0 {
                cautions.append(String(localized: "Excerpt · See the written answer or guide for more.", bundle: .module))
            }
            if matching == 0 {
                headline = String(localized: "No offers fit that amount", bundle: .module)
            } else if standing.isEmpty && conditional.isEmpty {
                headline = String(localized: "No offers on this page", bundle: .module)
            } else if budget != nil {
                headline = String(localized: "Offers within your budget", bundle: .module)
                cautions.append(String(localized: "Each offer fits on its own.", bundle: .module))
            } else {
                headline = String(localized: "Published shop prices", bundle: .module)
            }
            sections = [
                .init(String(localized: "Regular listings", bundle: .module), rows: standing.prefix(5).map { offerRow($0, names: names, copy: copy) }),
                .init(String(localized: "Temporary or introductory offers", bundle: .module),
                      rows: conditional.prefix(3).map { offerRow($0, names: names, copy: copy) }),
            ]
        case .shelves(let shelves):
            headline = String(localized: "Published shelves", bundle: .module)
            sections = [.init(rows: shelves.prefix(8).map { shelf in
                .init(shelf.shop, details: shelf.cheapest.map { offer in
                    let amount = offer.amount.formatted(.number.locale(PlayerLanguage.locale))
                    return .init("\(offer.name) · \(amount) \(offer.currency)")
                })
            })]
            if shelves.count > 8 || !shopLevels.isEmpty {
                cautions.append(String(localized: "Excerpt · See the written answer or guide for more.", bundle: .module))
            }
        case .chooseItem(let items):
            headline = String(localized: "Which item do you mean?", bundle: .module)
            sections = [.init(rows: items.map { .init($0.name) })]
        case .chooseCurrency(let currencies):
            headline = String(localized: "Choose one currency to compare", bundle: .module)
            sections = [.init(rows: currencies.map { .init($0) })]
        case .noBalance(let currency):
            headline = String(localized: "No confirmed balance · \(currency)", bundle: .module)
        case .staleBalance(let currency, let date):
            headline = String(localized: "Recheck the saved balance · \(currency)", bundle: .module)
            let stamp = copy.usesLocalizedProse ? PlanetReading.instant(date).map(copy.stamp) ?? date : date
            sections = [.init(rows: [.init(stamp, mark: .check)])]
        case .noListing:
            headline = String(localized: "No matching public listing", bundle: .module)
        case .missingItem(let item, let reason):
            headline = String(localized: "No matching listing · \(item)", bundle: .module)
            switch reason {
            case .otherShop:
                cautions.append(String(localized: "Try searching without a shop.", bundle: .module))
            case .similar(let names):
                sections = [.init(String(localized: "Similar names", bundle: .module), rows: names.map { .init($0) })]
            default:
                cautions.append(String(localized: "See the written answer for details.", bundle: .module))
            }
        }
        var evidence: [AnswerCard.Evidence] = []
        if let savedReference {
            evidence.append(.init(String(localized: "Oldest saved shop reference", bundle: .module), savedReference))
        }
        let figure = budget.map { "\($0.amount.formatted(.number.locale(PlayerLanguage.locale))) \($0.currency)" }
        let summary = budget.map { budget in
            [budget.savedAt == nil ? String(localized: "Your budget", bundle: .module)
                : String(localized: "Saved balance · Check in game", bundle: .module)]
        } ?? []
        if let budget, let savedAt = budget.savedAt {
            evidence.append(.init(budget.savedSource.map { copy.core($0) } ?? String(localized: "Saved balance", bundle: .module), savedAt))
        }
        return AnswerCard(kind: .shopping, eyebrow: eyebrow, headline: headline, figure: figure, summary: summary,
                          sections: sections, cautions: cautions, evidence: evidence, actions: actions)
    }

    private func offerRow(_ offer: Offer, names: GameNames?, copy: AdviceLanguage) -> AnswerCard.Row {
        let price = offer.price
        let amount = price.amount.formatted(.number.locale(PlayerLanguage.locale))
        var details = [AnswerCard.Detail(price.shop)]
        if let terms = price.schedule(copy: copy) { details.append(.init(terms)) }
        // The shop table publishes terms as words. A rotating shelf or a temporary label is no confirmed deadline.
        if price.temporary {
            details.append(.init(String(localized: "Offer end unconfirmed · Check in game", bundle: .module)))
        }
        if let level = price.level, level > 1 {
            let number = level.formatted(.number.locale(PlayerLanguage.locale))
            details.append(.init(String(localized: "Shop level \(number)", bundle: .module)))
        }
        if let limit = price.limit, limit > 0 {
            let number = limit.formatted(.number.locale(PlayerLanguage.locale))
            details.append(.init(String(localized: "Limit per purchase · \(number)", bundle: .module)))
        }
        return .init(names?.playerName(offer.itemID, fallback: offer.name) ?? offer.name, mark: offer.conditional ? .check : .plain,
                     value: "\(amount) \(price.unit)", details: details)
    }
}
