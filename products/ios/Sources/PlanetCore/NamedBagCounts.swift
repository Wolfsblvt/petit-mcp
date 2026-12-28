import Foundation

/// Counts the player read off stacks by the names the game displays, matched on the device and recorded in one write.
public struct NamedBagCounts: Sendable {
    public struct Unresolved: Sendable, Equatable {
        public let name: String
        public let reason: String
        let playerReason: String
    }

    public struct Saved: Sendable, Equatable {
        public let name: String
        public let id: String
        public let quantity: Int
    }

    public let saved: [Saved]
    public let keptNewerCount: [String]
    public let unresolved: [Unresolved]

    public var report: [String] {
        var lines = ["\(saved.count) stack\(saved.count == 1 ? "" : "s") recorded for this planet"]
        lines += saved.map { "\($0.name) × \($0.quantity) · catalogue ID \($0.id)" }
        if !keptNewerCount.isEmpty {
            lines.append("A newer count was kept for " + keptNewerCount.joined(separator: ", ") + ". The older reading changed nothing.")
        }
        if !unresolved.isEmpty {
            lines.append("Not recorded · the count stays as it was")
            lines += unresolved.map { "\($0.name) · \($0.reason)" }
        }
        return lines
    }

    public var playerReport: [String] {
        let copy = AdviceLanguage.player
        var lines = [copy.core("Bag counts saved: %@.", copy.number(saved.count))]
        lines += saved.map { "\($0.name) × \(copy.number($0.quantity))" }
        if !keptNewerCount.isEmpty {
            lines.append(copy.core("Kept newer counts for %@.", copy.names(keptNewerCount)))
        }
        lines += unresolved.map { "\($0.name) · \($0.playerReason)" }
        if !saved.isEmpty {
            lines.append(copy.core("Ask me to correct or remove a saved count by its item name."))
        }
        return lines
    }
}

extension PlayGoalJournal {
    /// Match each name with exactly one public item, then record every resolved stack together.
    /// Names that are unclear, conflict with another reading of the same item or cannot be kept in the bag record nothing.
    public func recordNamedCounts(_ readings: [(name: String, quantity: Int)], reader: CatalogueReader,
                                  in scope: PlayGoalScope, language: String = "eng", screenshotTakenAt: Date? = nil,
                                  now: Date = .now, doughObservedAt: Date? = nil) async throws -> NamedBagCounts {
        guard scope.role != nil, !readings.isEmpty, readings.allSatisfy({ $0.quantity >= 0 }) else {
            throw InputError.invalidBagCount
        }
        let dough = GameMoney.name("Dough", language: language)
        let doughNames = Set(["dough", dough.lowercased(), PlayGoals.doughID])
        let otherNames = readings.map { $0.name }.filter { !doughNames.contains($0.lowercased()) }
        if let doughObservedAt, !otherNames.isEmpty || screenshotTakenAt != nil || doughObservedAt > now {
            throw InputError.invalidBagCount
        }
        let matching: NameMatching?
        if otherNames.isEmpty { matching = nil }
        else { matching = try await reader.matchNames(otherNames, inventoryOnly: true, language: language) }
        let copy = AdviceLanguage.player
        var unresolved = (matching?.unresolved ?? []).map { match -> NamedBagCounts.Unresolved in
            let reason: String
            let playerReason: String
            switch match.reason {
            case .noExactMatch:
                reason = "no exact match in the catalogue"
                playerReason = copy.core("No count saved. What name is shown in your Bag?")
            case .ambiguous:
                let choices = match.candidates.prefix(5)
                reason = "several entries match: " + choices.map(\.line).joined(separator: "; ")
                playerReason = copy.core("No count saved. Which item did you mean? %@", copy.names(choices.map(\.name)))
            }
            return NamedBagCounts.Unresolved(name: match.name, reason: reason, playerReason: playerReason)
        }
        // Two readings of one item must agree, whatever names the game gave them.
        var byItem: [(id: String, name: String, readings: [(name: String, quantity: Int)])] = []
        for reading in readings {
            let entry = matching?.matched[reading.name]
            let isDough = doughNames.contains(reading.name.lowercased())
            guard let id = isDough ? PlayGoals.doughID : entry?.id,
                  let name = isDough ? dough : entry?.name else { continue }
            if let index = byItem.firstIndex(where: { $0.id == id }) {
                byItem[index].readings.append(reading)
            } else {
                byItem.append((id, name, [reading]))
            }
        }
        var counts: [(id: String, name: String, quantity: Int)] = []
        for group in byItem {
            let quantities = Set(group.readings.map { $0.quantity })
            if quantities.count == 1, let quantity = quantities.first {
                counts.append((group.id, group.name, quantity))
            } else {
                let labels = group.readings.map { "\($0.name) × \($0.quantity)" }.joined(separator: ", ")
                unresolved.append(.init(name: group.name, reason: "conflicting quantities: " + labels,
                                        playerReason: copy.core("No count saved. Which of these counts is correct? %@", labels)))
            }
        }
        let items = try await reader.backpackItems(counts.map { (id: $0.id, name: $0.name) })
        var stacks: [(item: CatalogueReader.BackpackItem, quantity: Int)] = []
        for (count, item) in zip(counts, items) {
            if let item { stacks.append((item, count.quantity)) }
            else {
                unresolved.append(.init(name: count.name, reason: "the backpack cannot keep this kind of entry",
                                        playerReason: copy.core("This kind of entry can’t be kept in the Bag. No count saved.")))
            }
        }
        guard !stacks.isEmpty else { return NamedBagCounts(saved: [], keptNewerCount: [], unresolved: unresolved) }
        let result = try recordNamedStacks(stacks, in: scope, now: doughObservedAt ?? now, screenshotTakenAt: screenshotTakenAt)
        let names = Dictionary(uniqueKeysWithValues: counts.map { ($0.id, $0.name) })
        let saved = result.recorded.map { stack in
            let id = stack.catalogueItemID ?? stack.itemID
            let name = language == "eng" ? stack.label : names[id] ?? stack.label
            return NamedBagCounts.Saved(name: name, id: id, quantity: stack.quantity)
        }
        return NamedBagCounts(saved: saved, keptNewerCount: result.keptNewerCount, unresolved: unresolved)
    }
}
