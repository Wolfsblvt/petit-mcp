import Foundation

/// A relative change reported by the player. A quantity is never a replacement count.
public struct BagChange: Sendable, Codable, Equatable {
    public let name: String
    public let amount: Int

    public init(name: String, amount: Int) {
        self.name = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        self.amount = amount
    }

    var spellings: [String] {
        let lower = name.lowercased()
        var forms = [name]
        if lower.hasSuffix("ies"), name.count > 4 { forms.append(String(name.dropLast(3)) + "y") }
        if lower.hasSuffix("es"), name.count > 3 { forms.append(String(name.dropLast(2))) }
        if lower.hasSuffix("s"), name.count > 3 { forms.append(String(name.dropLast())) }
        if lower.hasSuffix("y"), name.count > 2 { forms.append(String(name.dropLast()) + "ies") }
        if !lower.hasSuffix("s") { forms.append(name + "s") }
        return forms
    }
}

/// Keep the original result and the exact stack revisions together with the counts in one atomic write.
struct BagChangeReceipt: Codable, Sendable, Equatable {
    struct Revision: Codable, Sendable, Equatable {
        let name: String
        let before, after: BagCrop
        let crop: Bool
        var archivedDough: Bool?
    }

    let request: [BagChange]
    let answer: String
    var revisions: [Revision]
    var undone = false

    func replay(_ changes: [BagChange]) -> String {
        guard changes == request else { return "That change_id belongs to another change. Use a new UUID for a new request." }
        if undone { return "This change was taken back. It won’t be applied again." }
        if revisions.isEmpty { return "This change predates the restored plan. It won’t be applied again. Check the current counts." }
        return "Already applied. Nothing changed again. Original receipt:\n" + answer
    }

    func afterRestore() -> Self {
        var copy = self
        copy.revisions = []
        return copy
    }
}

private struct StackChange {
    let entry: NameMatching.Entry
    var amount: Decimal
}

extension PlayGoalJournal {
    /// Resolve public names outside the write, then decide against the current bag and check for a concurrent retry.
    public func changeBag(_ changes: [BagChange], id: UUID, language: String, reader: CatalogueReader,
                          in scope: PlayGoalScope, now: Date = .now) async throws -> String {
        guard scope.role != nil, (1...50).contains(changes.count),
              changes.allSatisfy({ (1...300).contains($0.name.count) && $0.amount != 0 && $0.amount.magnitude <= 1 << 62 })
        else { throw InputError.invalidBagCount }
        let request = changes.map { BagChange(name: RecipeGuide.catalogueNameKey($0.name), amount: $0.amount) }
            .sorted { ($0.name, $0.amount) < ($1.name, $1.amount) }
        if let receipt = try read(scope).bagChanges?[id] { return receipt.replay(request) }

        let index = try await reader.matchNames(changes.flatMap(\.spellings), inventoryOnly: true, language: language)
        var stacks: [StackChange] = []
        var lines: [String] = []
        for change in changes {
            let forms = change.spellings
            let exact = index.matched[change.name]
            let ambiguous = index.unresolved.first { $0.name == change.name && $0.reason == .ambiguous }
            let alternatives = forms.dropFirst().compactMap { index.matched[$0] }
            let possible = ambiguous?.candidates ?? alternatives
            guard let entry = exact ?? (Set(possible.map(\.id)).count == 1 ? possible.first : nil) else {
                let options = possible.isEmpty ? nil : possible.prefix(5).map(\.line).joined(separator: "; ")
                lines.append("\(change.name) · Nothing changed. " + (options.map { "Which one? " + $0 } ?? "No exact match. Ask for the name shown in the bag."))
                continue
            }
            if let position = stacks.firstIndex(where: { $0.entry.id == entry.id }) {
                stacks[position].amount += Decimal(change.amount)
            } else {
                stacks.append(StackChange(entry: entry, amount: Decimal(change.amount)))
            }
        }
        var grades: [CropGrade] = []
        if stacks.contains(where: { $0.entry.id.hasPrefix("crop.") || $0.entry.id.hasPrefix("forage.") }) {
            // A linked crop or a catalogue count remains identifiable without the market table.
            grades = (try? await reader.cropGrades()) ?? []
        }
        try Task.checkCancellation()
        var answer = ""
        _ = try update(scope) { plan in
            if let receipt = plan.bagChanges?[id] {
                answer = receipt.replay(request)
                return
            }
            var revisions: [BagChangeReceipt.Revision] = []
            for change in stacks {
                let entry = change.entry
                let market = grades.first { $0.id == entry.id }?.itemID
                let crops = plan.cropBag.filter {
                    $0.catalogueItemID == entry.id || ($0.catalogueItemID == nil && $0.itemID == market)
                }
                let ingredients = plan.recordedIngredients.filter { $0.itemID == entry.id }
                let counts = crops + ingredients
                guard counts.count == 1, let old = counts.first else {
                    let reason = counts.isEmpty ? "No saved count. The total is unknown." : "Several saved counts disagree or overlap."
                    lines.append("\(entry.name) · \(reason) Nothing changed. Ask how many are in the bag now.")
                    continue
                }
                let total = Decimal(old.quantity) + change.amount
                guard total >= 0, total <= Decimal(Int.max) else {
                    let reason = total < 0 ? "Using \(-change.amount) would go below zero." : "The total is too large."
                    lines.append("\(entry.name) · Saved count \(old.quantity). \(reason) Nothing changed. Ask for the current count without subtracting again.")
                    continue
                }
                let quantity = NSDecimalNumber(decimal: total).intValue
                if quantity == old.quantity {
                    lines.append("\(entry.name) · \(quantity) unchanged.")
                    continue
                }
                let gift = plan.possibleGiftUse(of: old, ingredientID: entry.id, ingredientName: entry.name, at: now)
                // A gain can't settle whether a gift was already deducted. Keep the earlier evidence for later plans.
                let date = gift != nil && change.amount > 0 ? old.observedAt : max(old.observedAt, now)
                let updated = BagCrop(itemID: old.itemID, name: old.name ?? entry.name, quantity: quantity,
                                      observedAt: date, iconSample: old.iconSample,
                                      catalogueItemID: crops.isEmpty ? nil : entry.id)
                let revision = BagChangeReceipt.Revision(name: entry.name, before: old, after: updated, crop: !crops.isEmpty,
                                                         archivedDough: old.itemID == PlayGoals.doughID && date > old.observedAt ? true : nil)
                plan.replaceStack(revision, with: updated)
                revisions.append(revision)
                let warning = gift == nil ? "" : " Recount in game. A reported gift may still need subtracting."
                lines.append("\(entry.name): \(old.quantity) → \(quantity)." + warning)
            }
            if !revisions.isEmpty {
                lines.append("To take this back, use undo_bag_change with change_id \(id.uuidString).")
            }
            answer = lines.joined(separator: "\n")
            if !revisions.isEmpty {
                var receipts = plan.bagChanges ?? [:]
                receipts[id] = BagChangeReceipt(request: request, answer: answer, revisions: revisions)
                plan.bagChanges = receipts
            }
        }
        return answer
    }

    /// Restore only revisions still present. A later count, removal or change takes precedence.
    public func undoBagChange(_ id: UUID, in scope: PlayGoalScope) throws -> String {
        guard let receipt = try read(scope).bagChanges?[id] else { return "No saved change with that ID on this planet." }
        if receipt.undone { return "Already taken back. Nothing changed again." }
        if receipt.revisions.isEmpty { return "This plan was restored since the change. Check the current counts before correcting them." }
        var lines: [String] = []
        _ = try update(scope) { plan in
            for revision in receipt.revisions {
                let stack = revision.after
                let current = revision.crop ? plan.cropBag : plan.ingredientBag
                if revision.archivedDough == true, plan.earlierDough?.first != revision.before {
                    lines.append("\(revision.name) · The earlier count changed. Left alone.")
                    continue
                }
                guard current.contains(stack) else {
                    let count = current.first { $0.itemID == stack.itemID }.map { "Current count \($0.quantity)." } ?? "Count unknown."
                    lines.append("\(revision.name) · Changed since. Left alone. " + count)
                    continue
                }
                plan.replaceStack(revision, with: revision.before)
                lines.append("\(revision.name): \(stack.quantity) → \(revision.before.quantity). Earlier count and date restored.")
            }
            plan.bagChanges?[id]?.undone = true
        }
        return lines.joined(separator: "\n")
    }
}

private extension PlayGoals {
    mutating func replaceStack(_ revision: BagChangeReceipt.Revision, with stack: BagCrop) {
        if stack.itemID == Self.doughID {
            let undoing = stack == revision.before
            let replacing = undoing ? revision.after : revision.before
            let keep = doughCounts.filter { $0.observedAt != stack.observedAt &&
                (!undoing || $0.observedAt != replacing.observedAt) }
            replaceDoughCounts(keep + [stack])
        } else if revision.crop {
            reportedCrops = cropBag.map { $0.itemID == stack.itemID ? stack : $0 }
        } else {
            reportedIngredients = ingredientBag.map { $0.itemID == stack.itemID ? stack : $0 }
        }
    }
}
