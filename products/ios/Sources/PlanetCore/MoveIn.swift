import Foundation

/// A move-in wish has a stable catalogue identity even if the player renames the goal.
public struct MoveInWish: Codable, Equatable, Sendable {
    public let id, name: String
    public let savedAt: Date
}

/// Only a direct report supplies Bond or Starsea encounters. A visit or Card favor never does.
public struct MoveInProgress: Codable, Equatable, Sendable {
    public let neighbor: String
    public let bond, encounters: Int?
    public let observedAt: Date

    public init(neighbor: String, bond: Int?, encounters: Int? = nil, observedAt: Date = .now) {
        self.neighbor = neighbor.trimmingCharacters(in: .whitespacesAndNewlines)
        self.bond = bond
        self.encounters = encounters
        self.observedAt = observedAt
    }

    func valid(at now: Date) -> Bool {
        !neighbor.isEmpty && (bond != nil || encounters != nil) &&
            (bond ?? 0) >= 0 && (encounters ?? 0) >= 0 && observedAt <= now
    }

    public var gap: Int? { bond.map { max(0, 3 - $0) } }

    public var next: String { next(copy: .tool) }

    func next(copy: AdviceLanguage) -> String {
        guard let gap else { return copy.core("Check Bond in Starcove. The usual invitation needs Bond 3.") }
        if gap == 0 { return copy.core("Bond 3 reached at the last report. Check the invitation and a free slot in game.") }
        return gap == 1 ? copy.core("1 more Bond level to reach 3.") : copy.core("%@ more Bond levels to reach 3.", gap)
    }

    public var evidence: String { evidence(copy: .tool) }

    func evidence(copy: AdviceLanguage) -> String {
        let facts = [bond.map { copy.core("Bond %@", $0) }, encounters.map { copy.core("%@ Starsea encounters", $0) }]
        return facts.compactMap { $0 }.joined(separator: " · ") + " · " + copy.stamp(observedAt)
    }
}

public struct MoveInGalaxy: Codable, Equatable, Sendable {
    public let name: String
    public let observedAt: Date

    public init(name: String, observedAt: Date = .now) {
        self.name = name
        self.observedAt = observedAt
    }

    var valid: Bool { ["Hexia", "Taffeh"].contains(name) && observedAt <= .now }
}

extension PlayGoalJournal {
    /// Keep a dated reading for each Neighbor, independently of the player's choice.
    public func recordMoveIn(_ report: MoveInProgress?, galaxy: MoveInGalaxy?, in scope: PlayGoalScope) throws {
        guard report != nil || galaxy != nil, report?.valid(at: .now) != false, galaxy?.valid != false else {
            throw InputError.invalidGoal
        }
        _ = try update(scope) { plan in
            if let report {
                let key = RecipeGuide.catalogueNameKey(report.neighbor)
                var records = plan.moveInReports ?? []
                let stamp = PlanetReading.exportTimestamp(report.observedAt)
                let at = PlanetReading.instant(stamp) ?? report.observedAt
                if scope.role != nil, let level = report.bond {
                    let reading = NeighborBondReport(neighbor: report.neighbor, bondLevel: level,
                                                     source: .playerReport, observedAt: stamp)
                    guard reading.valid else { throw NeighborBondError.invalidReport }
                    var bonds = plan.bondReports
                    // This older entry point had no report ID. A retry of the same reading should still be safe.
                    if !bonds.contains(where: {
                        RecipeGuide.catalogueNameKey($0.neighbor) == key && $0.bondLevel == level &&
                            $0.instant == at && $0.source == .playerReport
                    }) {
                        bonds.append(reading)
                    }
                    plan.savedBondReports = bonds
                }
                if scope.role == nil || report.encounters != nil {
                    let stored = scope.role == nil ? report :
                        MoveInProgress(neighbor: report.neighbor, bond: nil, encounters: report.encounters, observedAt: at)
                    if let index = records.firstIndex(where: { RecipeGuide.catalogueNameKey($0.neighbor) == key }) {
                        guard stored.observedAt >= records[index].observedAt else { throw InputError.changedPlan }
                        records[index] = stored
                    } else {
                        records.append(stored)
                    }
                    plan.moveInReports = records
                }
            }
            if let galaxy {
                guard plan.moveInGalaxy.map({ $0.observedAt <= galaxy.observedAt }) != false else {
                    throw InputError.changedPlan
                }
                plan.moveInGalaxy = galaxy
            }
        }
    }

    /// Saving twice keeps the original goal, including the player's notes and priority.
    public func saveMoveIn(_ candidate: MoveIn.Candidate, in scope: PlayGoalScope) throws -> PlayGoal {
        if let goal = try read(scope).goals.first(where: { $0.isOpen && $0.moveIn?.id == candidate.id }) {
            return goal
        }
        var goal = PlayGoal(title: "Plan a move-in")
        goal.moveIn = MoveInWish(id: candidate.id, name: candidate.english, savedAt: .now)
        try save(goal, in: scope)
        return goal
    }
}

/// A comparison uses one plan and the readings for that planet. The public tables are interchangeable
/// between players and can be missing independently.
public struct MoveIn: Sendable {
    public static let warning = "Treat moving in as permanent. Slots are limited and players know no way to ask a Neighbor to leave. Check Starcove and a free slot in game before choosing. The decision is yours."
    public static let guide = "https://miracleparade.com/guides/inviting-neighbors"
    public static let route = "Check Starcove for Not Settled. Meet again in the Starsea for Bond 2. Chat, give a daily gift and finish the first Bond Memo for 3. After choosing, talk to them, collect the Building Kit from Mobai and place it."
    public static let shared = "Settling opens the Shared Diary. Homi Decor opens at Bond 6. Some perks also require residency, including Rebella’s stone guessing."

    public static func warning(copy: AdviceLanguage) -> String { copy.core(warning) }
    public static func route(copy: AdviceLanguage) -> String { copy.core(route) }
    public static func shared(copy: AdviceLanguage) -> String { copy.core(shared) }

    public struct Candidate: Identifiable, Sendable {
        public let id, name: String
        public let english: String
        let aliases: Set<String>
        let galaxy, starter, meeting: String?
        let letter: Bool
        let benefits, house, memos: [String]
        let perkSearch: [String]
        public let seen: Bool
        let residence: String
        let visit: Date?
        public let progress: MoveInProgress?
        let bond: NeighborBondReading?
        let seasonal: String?
        let seasonalBlocked: Bool
        public let goal: PlayGoal?

        public var gap: Int? { bond?.level.map { max(0, 3 - $0) } }

        public var next: String { next(copy: .tool) }

        func next(copy: AdviceLanguage) -> String {
            if seen { return copy.core("Seen on the Card. Check residency in Starcove before choosing.") }
            guard let gap else { return copy.core("Check Bond in Starcove. The usual invitation needs Bond 3.") }
            if gap == 0 { return copy.core("Bond 3 reached at the last report. Check the invitation and a free slot in game.") }
            return gap == 1 ? copy.core("1 more Bond level to reach 3.") : copy.core("%@ more Bond levels to reach 3.", gap)
        }

        public var details: String { details(copy: .tool) }

        public func details(copy: AdviceLanguage) -> String {
            var lines = [residence]
            if let goal, let wish = goal.moveIn {
                lines.append(copy.core("Goal saved %@ · %@", copy.stamp(wish.savedAt), goal.title))
            }
            if let visit { lines.append(copy.core("Last visit · %@", copy.stamp(visit))) }
            if let bond { lines.append(bond.report(copy: copy)) }
            if let progress, let encounters = progress.encounters {
                lines.append(copy.core("%@ reported Starsea encounters · %@", encounters, copy.stamp(progress.observedAt)))
            }
            if let seasonal { lines.append(seasonal) }
            lines.append(next(copy: copy))
            if let starter { lines.append(copy.core("Reported starter · %@", copy.core(starter))) }
            lines.append([galaxy, meeting ?? copy.core("Meeting route unknown")].compactMap { $0 }.joined(separator: " · "))
            lines += memos
            lines.append(benefits.isEmpty ? copy.core("Perks and skills unknown.") : benefits.joined(separator: "\n"))
            lines += house
            return lines.joined(separator: "\n")
        }

        /// Enough to compare at a glance. Ask about one Neighbor for everything known.
        func brief(copy: AdviceLanguage) -> String {
            let standing = seen ? copy.core("Seen on Card") : gap.map { $0 == 0 ? copy.core("Bond 3 reached") : copy.core("%@ Bond to go", $0) } ?? copy.core("Bond unknown")
            let facts: [String?] = [standing, bond?.report(copy: copy), goal == nil ? nil : copy.core("Saved wish"), galaxy,
                                    letter ? copy.core("PuffPost letter") : nil, benefits.first]
            return (copy.isTool ? "\(name) [\(id)] · " : name + " · ") + facts.compactMap { $0 }.joined(separator: " · ")
        }

        func matches(_ text: String) -> Bool { aliases.contains(RecipeGuide.catalogueNameKey(text)) }

        func priority(in map: String?) -> (Int, Int, Int, Int, Int) {
            let starterHere = starter == "Either galaxy" || (map != nil && starter == map)
            let otherMap = map != nil && galaxy != nil && galaxy != map
            return (seasonalBlocked ? 1 : 0, gap == nil ? 1 : 0, gap ?? 0, starterHere ? 1 : 0, otherMap ? 1 : 0)
        }
    }

    public let candidates: [Candidate]
    public let roster, galaxy, sources: String
    public let unmatched: [String]
    public let map: String?

    public func choice(_ name: String) -> Candidate? {
        let matches = candidates.filter { $0.matches(name) || $0.id == name }
        return matches.count == 1 ? matches.first : nil
    }

    public func suggestion(favorite: String? = nil, perk: String? = nil, copy: AdviceLanguage = .tool) -> String {
        advice(favorite: favorite, perk: perk, copy: copy).text
    }

    /// The Neighbors behind a suggestion come along, so a report can explain just those in full.
    private func advice(favorite: String?, perk: String?, copy: AdviceLanguage) -> (text: String, picks: [Candidate]) {
        if candidates.isEmpty { return (copy.core("Check Starcove for unsettled contacts and their Bond."), []) }
        if let favorite {
            guard let pick = choice(favorite) else { return (copy.core("Check the name against the move-in list."), []) }
            return (pick.name + " · " + (pick.seen ? pick.next(copy: copy) : copy.core("Your favorite. Check their route and keep a slot if you like.")), [pick])
        }
        var options = candidates.filter { !$0.seen }
        if let perk {
            let term = RecipeGuide.catalogueNameKey(perk)
            options = options.filter { candidate in
                candidate.perkSearch.contains { RecipeGuide.catalogueNameKey($0).contains(term) }
            }
            if options.isEmpty { return (copy.core("No matching perk among the other Neighbors. Try a shorter name or skill."), []) }
        }
        if let map {
            let nearby = options.filter { $0.galaxy == nil || $0.galaxy == map }
            if !nearby.isEmpty { options = nearby }
        }
        guard let best = options.min(by: { $0.priority(in: map) < $1.priority(in: map) }) else {
            return (copy.core("Check the current residents in Starcove."), [])
        }
        let tied = options.filter { $0.priority(in: map) == best.priority(in: map) }
        let names = copy.names(tied.map(\.name))
        if perk != nil { return (copy.core("%@ · Matches your interest. Check the perk level separately from Bond 3.", names), tied) }
        if best.gap != nil && !best.seasonalBlocked {
            return (copy.core("%@ · Fewest Bond levels left among reported routes with no outstanding seasonal check.", names), tied)
        }
        let letters = options.filter(\.letter)
        if !letters.isEmpty {
            return (copy.core("%@ · Check PuffPost for a letter starting a Memo. These routes can begin without a voyage.", copy.names(letters.map(\.name))), letters)
        }
        return (copy.core("Check Starcove for unsettled contacts first. Compare their Bond and the meeting routes."), [])
    }

    public func report(favorite: String? = nil, perk: String? = nil, goalID: UUID? = nil, copy: AdviceLanguage = .tool) -> String {
        var lines = [Self.warning(copy: copy), roster, galaxy]
        if !unmatched.isEmpty { lines += unmatched }
        if candidates.isEmpty {
            lines.append(copy.core("Move-in list unavailable. Check Starcove for unsettled contacts and their Bond."))
        } else if let goalID {
            if let candidate = candidates.first(where: { $0.goal?.id == goalID }) {
                lines.append(candidate.name + "\n" + candidate.details(copy: copy))
            } else {
                lines.append(copy.core("Check this saved choice against the current list."))
            }
        } else {
            let (text, picks) = advice(favorite: favorite, perk: perk, copy: copy)
            let explained = picks.prefix(3)
            lines.append(text)
            lines += explained.map { (copy.isTool ? "\($0.name) [\($0.id)]\n" : $0.name + "\n") + $0.details(copy: copy) }
            let others = candidates.filter { other in
                !explained.contains { $0.id == other.id } && (other.seen || map == nil || other.galaxy == nil || other.galaxy == map)
            }
            if !others.isEmpty {
                lines.append(copy.isTool ? "Others in short. Use favorite with a name for the full route, perks and house work."
                    : copy.core("Other Neighbors at a glance. Ask Sprout about one by name for their whole route, perks and house work."))
                lines += (others.filter(\.seen) + others.filter { !$0.seen }).map { $0.brief(copy: copy) }
            }
        }
        lines += [Self.route(copy: copy), Self.shared(copy: copy),
                  copy.core("Players report meeting other galaxies’ Neighbors later. Check starters and slots in game."),
                  copy.core("Favor is separate from Bond. Purchases are decoration examples. Co-build costs are for later house work."),
                  sources, Self.guide]
        return lines.joined(separator: "\n")
    }
}
