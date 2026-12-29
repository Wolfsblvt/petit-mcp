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
    public let report: String
    public let estimatedAt: Date?

    public init(counts: [BagCrop], target: Int? = nil, missing: Int? = nil, at now: Date = .now,
                currency: String = "Dough", dateLabel: (Date) -> String = { $0.ISO8601Format() }, copy: AdviceLanguage = .tool) {
        let day: TimeInterval = 86_400
        let dated = counts.filter { $0.observedAt <= now }.sorted { $0.observedAt > $1.observedAt }
        guard let latest = dated.first else {
            estimatedAt = nil
            report = copy.core("No %@ count yet. Save a count from the game.", currency)
            return
        }
        let gap = target.map { $0 > latest.quantity ? $0 - latest.quantity : 0 } ?? missing
        let latestLine = copy.core("%@ %@ on %@.", latest.quantity, currency, dateLabel(latest.observedAt))
        guard let earlier = dated.dropFirst().first(where: { latest.observedAt.timeIntervalSince($0.observedAt) >= day }) else {
            estimatedAt = nil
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
            estimatedAt = nil
            report = summary + copy.core(" The last count covered the target.")
        } else if change <= 0 {
            estimatedAt = nil
            report = summary + (change == 0 ? copy.core(" The balance was flat.") : copy.core(" The balance fell.")) + copy.core(" There’s no date at this pace.")
        } else if let gap {
            let seconds = ceil(Double(gap) * days / Double(change)) * day
            let estimate = latest.observedAt.addingTimeInterval(seconds)
            // The portable timestamp contract ends at year 9999.
            if estimate.timeIntervalSince1970 >= 253_402_300_800 {
                estimatedAt = nil
                report = summary + copy.core(" The estimate is too far ahead to show a date.")
            } else if estimate <= now {
                estimatedAt = nil
                report = summary + copy.core(" That pace would have reached the target by now. Count again to check.")
            } else {
                estimatedAt = estimate
                report = summary + copy.core(" If that pace continues, about %@ for the missing %@ %@.", dateLabel(estimate), gap, currency)
            }
        } else {
            estimatedAt = nil
            report = summary
        }
    }
}
