import Foundation

/// One catalogue gift deliberately selected for a visit. Ownership and delivery stay unknown.
public struct SavedGiftVisit: Codable, Equatable, Sendable {
    public let neighborSlug, neighborName, giftID, giftName: String
    public let reaction: NeighborGuide.Reaction
    public let savedAt: Date
    public let marketIDs: [String: String]?
    public var item: RecipeIngredient { .init(id: giftID, name: giftName) }
    var syntheticExample: Bool?
    public var source: URL? {
        syntheticExample == true ? nil : URL(string: "https://miracleparade.com/neighbors/")!.appendingPathComponent(neighborSlug)
    }
    public var packingNote: String { "Bring \(giftName) to \(neighborName). Catalogue reaction: \(reaction.rawValue)." }

    /// Word a saved visit for display without rewriting the saved gift or names.
    public func packingNote(copy: AdviceLanguage) -> String {
        guard copy.usesLocalizedProse else { return packingNote }
        return copy.core("Bring %@ to %@. Catalogue reaction: %@.", giftName, neighborName, reaction.label(copy: copy))
    }

    func isFor(_ visit: NeighborGuide.Visit) -> Bool {
        neighborSlug == visit.neighbor.slug && (syntheticExample ?? false) == visit.syntheticExample
    }

    func uses(_ itemID: String, marketID: String?) -> Bool {
        giftID == itemID || (marketID != nil && marketIDs?[giftID] == marketID)
    }
}

extension PlayGoalJournal {
    /// Change the gift for an open visit, preserving the player's title, budget and finished visits.
    @discardableResult
    public func planGiftVisit(_ visit: NeighborGuide.Visit, giftID: String, in scope: PlayGoalScope) throws -> PlayGoal {
        guard let gift = visit.gifts.first(where: { $0.id == giftID }) else { throw InputError.invalidGoal }
        let open = try read(scope).goals.filter {
            $0.isOpen && $0.giftVisit?.isFor(visit) == true
        }
        guard open.count <= 1 else { throw InputError.ambiguousGoal }
        var goal = open.first ?? PlayGoal(title: "Visit " + visit.neighbor.title)
        var savedGrades = visit.marketIDs?.filter { $0.key == giftID }
        if let prior = goal.giftVisit, prior.giftID == gift.id {
            if savedGrades == nil { savedGrades = prior.marketIDs }
            if prior.giftName == gift.title, prior.neighborName == visit.neighbor.title,
               prior.reaction == gift.reaction, prior.marketIDs == savedGrades { return goal }
        }
        goal.giftVisit = SavedGiftVisit(neighborSlug: visit.neighbor.slug, neighborName: visit.neighbor.title,
                                       giftID: gift.id, giftName: gift.title, reaction: gift.reaction, savedAt: Date(),
                                       marketIDs: savedGrades, syntheticExample: visit.syntheticExample ? true : nil)
        try save(goal, in: scope)
        return goal
    }
}
