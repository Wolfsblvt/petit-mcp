import Foundation

/// One private play plan to carry between installations. Local journal UUIDs stay on the device.
private struct PlayPlanFile: Codable {
    let format: String
    let exportedAt: Date
    let role: PlanetReading.Role?
    let plan: PlayGoals
}

public enum PlayPlanFileError: LocalizedError {
    case unreadable, wrongPlan(PlanetReading.Role?), planChanged

    public var errorDescription: String? {
        switch self {
        case .unreadable: "Choose a Planet Journal play-plan file with valid goals and counts."
        case .wrongPlan(let role):
            role.map { "Open the play plan for planet \($0.uid) on \($0.server) to import this file." }
                ?? "Open My play plan on the journal home screen to import this device plan."
        case .planChanged: "This plan changed while the file was open. Import the file again to review the current plan."
        }
    }
}

/// Both sides of the replacement, bound to the local journal the player selected.
public struct PlayPlanRestore: Sendable {
    let scope: PlayGoalScope
    public let current: PlayGoals
    public let incoming: PlayGoals
    public let exportedAt: Date
}

extension PlayGoalJournal {
    public func exportPlan(in scope: PlayGoalScope, at date: Date = .now) throws -> Data {
        let file = PlayPlanFile(format: "petit-play-plan-v1", exportedAt: date, role: scope.role, plan: try read(scope))
        return try JSONEncoder().encode(file)
    }

    public func previewPlan(from url: URL, in scope: PlayGoalScope) throws -> PlayPlanRestore {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try previewPlan(Data(contentsOf: url), in: scope)
    }

    public func previewPlan(_ data: Data, in scope: PlayGoalScope) throws -> PlayPlanRestore {
        guard let file = try? JSONDecoder().decode(PlayPlanFile.self, from: data),
              file.format == "petit-play-plan-v1", file.plan.hasValidRecords else { throw PlayPlanFileError.unreadable }
        guard file.role == scope.role else { throw PlayPlanFileError.wrongPlan(file.role) }
        if file.role != nil && !file.plan.watches.isEmpty { throw PlayPlanFileError.unreadable }
        if file.role == nil, !file.plan.cropBag.isEmpty || !file.plan.ingredientBag.isEmpty ||
            !file.plan.visits.isEmpty || !file.plan.collectionNotes.isEmpty {
            throw PlayPlanFileError.unreadable
        }
        return try PlayPlanRestore(scope: scope, current: read(scope), incoming: file.plan, exportedAt: file.exportedAt)
    }
}

private extension PlayGoals {
    var hasValidRecords: Bool {
        guard checklist?.valid != false, minutes.map({ (1...1440).contains($0) }) != false,
              Set(goals.map(\.id)).count == goals.count else { return false }
        guard Set(collectionNotes.map(\.id)).count == collectionNotes.count,
              collectionNotes.allSatisfy({ !$0.name.isEmpty && $0.name == $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }) else {
            return false
        }
        guard Set(watches.map(\.itemID)).count == watches.count,
              watches.allSatisfy({ !$0.itemID.isEmpty && !$0.name.isEmpty && $0.minimum > 0 }) else { return false }
        for bag in [cropBag, ingredientBag] {
            guard Set(bag.map(\.itemID)).count == bag.count,
                  bag.allSatisfy({ !$0.itemID.isEmpty && $0.quantity >= 0 }) else { return false }
        }
        return goals.allSatisfy { goal in
            guard !goal.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  (1...5).contains(goal.priority), goal.minutes.map({ (1...1440).contains($0) }) != false,
                  goal.recipe == nil || goal.giftVisit == nil else { return false }
            if let grades = goal.marketIDs, Set(grades.values).count != grades.count { return false }
            if let gift = goal.giftVisit {
                guard !gift.giftID.isEmpty, gift.marketIDs?.keys.allSatisfy({ $0 == gift.giftID }) != false else { return false }
            }
            return (goal.recipe?.requirements ?? []).allSatisfy { slot in
                Set(slot.choices.map(\.id)).count == slot.choices.count && slot.choices.allSatisfy { !$0.id.isEmpty }
            }
        }
    }
}
