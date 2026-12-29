import Foundation

extension PlayGoals {
    /// Dated observations, newest first. The current count remains in the ordinary wallet slot.
    public var doughCounts: [BagCrop] {
        [dough].compactMap { $0 } + (earlierDough ?? [])
    }

    mutating func replaceDoughCounts(_ counts: [BagCrop]) {
        let ordered = counts.sorted { $0.observedAt > $1.observedAt }
        let older = Array(ordered.dropFirst())
        earlierDough = older.isEmpty ? nil : older
        let ingredients = ingredientBag.filter { $0.itemID != Self.doughID } + Array(ordered.prefix(1))
        reportedIngredients = ingredients.isEmpty ? nil : ingredients
    }
}

/// A conditional date based on net balance change, matching the private and community wallet rule.
public struct DoughOutlook: Sendable {
    enum Projection: Sendable {
        case noCount, needPace, covered, noDate, tooFar, recount, estimated(Date), noTarget
    }

    public let report: String
    let projection: Projection

    public var estimatedAt: Date? {
        if case .estimated(let date) = projection { return date }
        return nil
    }

    public init(counts: [BagCrop], target: Int? = nil, missing: Int? = nil, at now: Date = .now,
                currency: String = "Dough", dateLabel: (Date) -> String = { $0.ISO8601Format() }, copy: AdviceLanguage = .tool) {
        let day: TimeInterval = 86_400
        let dated = counts.filter { $0.observedAt <= now }.sorted { $0.observedAt > $1.observedAt }
        guard let latest = dated.first else {
            projection = .noCount
            report = copy.core("No %@ count yet. Save a count from the game.", currency)
            return
        }
        let gap = target.map { $0 > latest.quantity ? $0 - latest.quantity : 0 } ?? missing
        let latestLine = copy.core("%@ %@ on %@.", latest.quantity, currency, dateLabel(latest.observedAt))
        guard let earlier = dated.dropFirst().first(where: { latest.observedAt.timeIntervalSince($0.observedAt) >= day }) else {
            projection = gap == 0 ? .covered : .needPace
            report = latestLine + (gap == 0 ? copy.core(" The last count covered the target.") : "")
                + copy.core(" Save two counts at least 24 hours apart to estimate a pace.")
            return
        }
        let days = latest.observedAt.timeIntervalSince(earlier.observedAt) / day
        let change = latest.quantity - earlier.quantity
        let pace = Double(change) / days
        let signedChange = (change > 0 ? "+" : "") + change.formatted()
        let paceLabel = copy.usesLocalizedProse
            ? pace.formatted(.number.precision(.fractionLength(0...2)).locale(PlayerLanguage.locale))
            : pace.formatted(.number.precision(.fractionLength(0...2)))
        let summary = copy.core("%@ %@ on %@ to %@ Net change %@ (%@ per day), including spending.", earlier.quantity, currency, dateLabel(earlier.observedAt), latestLine, signedChange, paceLabel)
        if gap == 0 {
            projection = .covered
            report = summary + copy.core(" The last count covered the target.")
        } else if change <= 0 {
            projection = .noDate
            report = summary + (change == 0 ? copy.core(" The balance was flat.") : copy.core(" The balance fell.")) + copy.core(" There’s no date at this pace.")
        } else if let gap {
            let seconds = ceil(Double(gap) * days / Double(change)) * day
            let estimate = latest.observedAt.addingTimeInterval(seconds)
            // The portable timestamp contract ends at year 9999.
            if estimate.timeIntervalSince1970 >= 253_402_300_800 {
                projection = .tooFar
                report = summary + copy.core(" The estimate is too far ahead to show a date.")
            } else if estimate <= now {
                projection = .recount
                report = summary + copy.core(" That pace would have reached the target by now. Count again to check.")
            } else {
                projection = .estimated(estimate)
                report = summary + copy.core(" If that pace continues, about %@ for the missing %@ %@.", dateLabel(estimate), gap, currency)
            }
        } else {
            projection = .noTarget
            report = summary
        }
    }
}

/// House prices from the public upgrade table, projected against the same saved pace as a custom target.
public struct HouseAffordability: Sendable {
    private let table: CatalogueValue?
    private let savedAt: Date?

    public static func load(using reader: CatalogueReader, language: String) async throws -> Self {
        do {
            let (table, savedAt) = try await reader.wholeTable(CatalogueValue.self, path: "datasets/upgrades", route: "datasets", language: language)
            return Self(table: table, savedAt: savedAt)
        } catch {
            try Task.checkCancellation()
            return Self(table: nil, savedAt: nil)
        }
    }

    public func lines(counts: [BagCrop], language: String, at now: Date, copy: AdviceLanguage) -> [String] {
        let houses = table.map { BiggerProject.houses($0, language: language, copy: copy) } ?? []
        let currency = GameMoney.name("Dough", language: language)
        let rows = houses.compactMap { house -> String? in
            guard let price = house.dough, price > 0 else { return nil }
            let rating = house.rating == 0 ? copy.core("no Home Rating needed") : copy.core("Home Rating %@", copy.number(house.rating))
            let outlook = DoughOutlook(counts: counts, target: price, at: now, currency: currency, dateLabel: copy.stamp, copy: copy)
            let date: String
            switch outlook.projection {
            case .noCount: date = copy.core("Save a Dough count to check affordability.")
            case .needPace: date = copy.core("Save two counts at least 24 hours apart to estimate a pace.")
            case .covered: date = copy.core("The last count covered the target.")
            case .noDate, .noTarget: date = copy.core("There’s no date at this pace.")
            case .tooFar: date = copy.core("The estimate is too far ahead to show a date.")
            case .recount: date = copy.core("That pace would have reached the target by now. Count again to check.")
            case .estimated(let estimate):
                let day = copy.isTool ? estimate.ISO8601Format() : estimate.formatted(.dateTime.year().month().day().locale(PlayerLanguage.locale))
                date = copy.core("About %@ if that pace continues.", day)
            }
            return [house.name, "\(copy.number(price)) \(currency)", rating, date].joined(separator: " · ")
        }
        guard !rows.isEmpty else { return [copy.core("Couldn’t open public house prices. Your saved Dough counts are still available.")] }
        var notes = [copy.core("Home Rating unlocks the order. The date only estimates when you could cover the price. Check which house you live in.")]
        if let savedAt { notes.append(copy.core("House prices · Saved reference from %@.", copy.stamp(savedAt))) }
        if copy.isTool { notes.append("Miracle Parade · " + ReferenceTable.source("upgrades").absoluteString) }
        return rows + notes
    }
}
