import Foundation

/// One field transcribed by the player or from an image. Coordinates share the same row and column grid.
public struct CropFieldReport: Codable, Equatable, Sendable {
    public enum Target: String, CaseIterable, Codable, Sendable {
        case dreamcrown, radiantCrown = "radiant_crown"
        public var label: String { self == .dreamcrown ? "Dreamcrown" : "Radiant Crown" }

        public func title(_ language: AdviceLanguage) -> String {
            self == .dreamcrown ? language.core("Dreamcrown") : language.core("Radiant Crown")
        }
    }

    /// The player-confirmed facts for a named bed, without a copy of the reference picture or the advice.
    public struct Saved: Codable, Equatable, Identifiable, Sendable {
        public let id: UUID
        public let name: String
        public let crop: String
        public let target: Target
        public let field: CropFieldReport

        public init(id: UUID = UUID(), name: String, crop: String, target: Target, field: CropFieldReport) {
            self.id = id
            self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            self.crop = crop.trimmingCharacters(in: .whitespacesAndNewlines)
            self.target = target
            self.field = field
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case id = "report_id", name, crop, target = "target_grade", field
        }

        public static var fields: Set<String> { Set(CodingKeys.allCases.map(\.rawValue)) }
        public var provenance: String { "\(field.provenance) · \(crop) · \(target.label)" }

        /// Native display uses the app's prose language without changing the saved report.
        public var playerProvenance: String {
            AdviceLanguage.player.core("%@ · %@ · %@", field.reportProvenance(.player), crop, target.title(.player))
        }

        func validate(at now: Date) throws {
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !crop.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  field.source != nil, field.tiles.contains(where: { $0.state != .unknown }) else {
                throw InvalidReport.savedField
            }
            try field.validateTime(at: now)
            _ = try field.validatedTiles()
        }
    }

    public struct Position: Hashable, Comparable, Sendable {
        public let row, column: Int
        public init(row: Int, column: Int) {
            self.row = row
            self.column = column
        }
        public static func < (left: Self, right: Self) -> Bool {
            (left.row, left.column) < (right.row, right.column)
        }
        public var label: String { "row \(row), column \(column)" }

        public func title(_ language: AdviceLanguage) -> String {
            language.core("row %@, column %@", row, column)
        }

        fileprivate func bed() -> [Self] {
            [self, .init(row: row, column: column + 1), .init(row: row + 1, column: column),
             .init(row: row + 1, column: column + 1)]
        }
    }

    public struct Tile: Codable, Equatable, Sendable {
        public enum State: String, CaseIterable, Codable, Sendable { case empty, growing, ripe, untilled, unknown }
        public let row, column: Int
        public let state: State
        public let crop: String?
        public let grade: FarmingGuide.Grade?
        public var position: Position { .init(row: row, column: column) }

        public init(position: Position, state: State, crop: String? = nil, grade: FarmingGuide.Grade? = nil) {
            row = position.row
            column = position.column
            self.state = state
            self.crop = crop
            self.grade = grade
        }
    }

    public struct Stock: Codable, Equatable, Sendable {
        public let plump, strange: Int?

        public init(plump: Int? = nil, strange: Int? = nil) {
            self.plump = plump
            self.strange = strange
        }

        subscript(grade: Parent.Grade) -> Int? { grade == .plump ? plump : strange }
    }

    public enum Source: String, CaseIterable, Codable, Sendable {
        case playerReport = "player_report", screenshot
        public var label: String { self == .screenshot ? "Screenshot" : "Player report" }
    }
    public let observedAt: String?
    public let farmingSkill, seedsOnHand: Int?
    public let wateredThisStage, pestsPresent: Bool?
    public let tiles: [Tile]
    public let source: Source?
    public let dugUpPlants, harvestedProduce: Stock?
    public var provenance: String { "\((source ?? .playerReport).label) · \(observedAt ?? "observation time unknown")" }

    private func reportProvenance(_ language: AdviceLanguage) -> String {
        let origin = source == .screenshot ? language.core("Screenshot") : language.core("Player report")
        let time = observedAt ?? language.core("observation time unknown")
        return language.core("%@ · %@", origin, time)
    }

    /// Omitted facts carry no evidence about the field or available supplies.
    public init(tiles: [Tile], source: Source, observedAt: String? = nil, farmingSkill: Int? = nil,
                seedsOnHand: Int? = nil, wateredThisStage: Bool? = nil, pestsPresent: Bool? = nil,
                dugUpPlants: Stock? = nil, harvestedProduce: Stock? = nil) {
        self.tiles = tiles
        self.source = source
        self.observedAt = observedAt
        self.farmingSkill = farmingSkill
        self.seedsOnHand = seedsOnHand
        self.wateredThisStage = wateredThisStage
        self.pestsPresent = pestsPresent
        self.dugUpPlants = dugUpPlants
        self.harvestedProduce = harvestedProduce
    }

    enum CodingKeys: String, CodingKey {
        case tiles, source
        case observedAt = "observed_at", farmingSkill = "farming_skill", seedsOnHand = "seeds_on_hand"
        case wateredThisStage = "watered_this_stage", pestsPresent = "pests_present"
        case dugUpPlants = "dug_up_plants", harvestedProduce = "harvested_produce"
    }

    public struct Parent: Sendable {
        public enum Grade: String, CaseIterable, Sendable { case plump, strange }
        public let grade: Grade
        public let tile: Position
    }

    public struct Candidate: Sendable {
        public enum Action: String, Sendable { case sow, keepGrowing, harvestThenCheck }
        public let tile: Position
        public let action: Action
        public let parents: [Parent]
    }

    public struct Replanting: Sendable {
        public struct Move: Sendable {
            public let parent: Parent
            /// Absent for a whole plant the player already reports as dug up.
            public let fromTile: Position?
        }
        public let moves: [Move]
        public let sowAfterReplanting: [Position]
    }

    public struct Plan: Sendable {
        public let parents: [Parent]
        public let candidates: [Candidate]
        public let checkTiles: [Position]
        public let replanting: Replanting?
        public let harvests: [Position]
        public let crowns: [Position]
        public let seedBudget: Int?
        public var hasReportedSeedsForSowing: Bool { (seedBudget ?? 0) > 0 }
        public func canPlant(with skillStatus: FarmingGuide.SkillStatus) -> Bool {
            skillStatus == .met && hasReportedSeedsForSowing
        }
        public let gradesToFind: [Parent.Grade]
    }

    public enum InvalidReport: LocalizedError {
        case tiles, duplicateTile, tileContents, counts, time, future(String), savedField, changed
        public var errorDescription: String? {
            switch self {
            case .tiles: "Give actual field tiles with usable row and column coordinates."
            case .duplicateTile: "Report each field tile once. Check any conflicting observations first."
            case .tileContents: "Give the crop and grade only for a tile that could hold a plant."
            case .counts: "Use positive Farming Skill levels and nonnegative reported counts."
            case .time: "Use a past field observation time with a UTC offset or leave it unknown."
            case .future(let stamp): "Check the capture time. This field report is dated after the plan (\(stamp)). Use a current observation before moving a plant, sowing or harvesting."
            case .savedField: "Choose a planet and name the bed and crop. Include the source and at least one confirmed tile."
            case .changed: "This field report changed. Reopen it before replacing or forgetting it."
            }
        }
    }

    /// Preserve a known observation time without treating a later save as a new reading.
    public func validateTime(at now: Date = .now) throws {
        if let observedAt {
            guard let stamp = PlanetReading.instant(observedAt), stamp <= now.addingTimeInterval(120) else {
                throw InvalidReport.time
            }
        }
    }

    /// Find a ripe same-crop Plump and Strange pair in each shared 2×2 square.
    public func plan(crop: String, includeUnreportedTiles: Bool = true, at now: Date = .now) throws -> Plan {
        try validateTime(at: now)
        if let observedAt, let stamp = PlanetReading.instant(observedAt), stamp > now {
            throw InvalidReport.future(observedAt)
        }
        let field = try validatedTiles()
        let targets = field.filter {
            $0.value.crop?.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(crop) == .orderedSame
        }
        let ripe = targets.values.filter { $0.state == .ripe }.sorted { $0.position < $1.position }
        let plump = ripe.filter { $0.grade == .plump }.map(\.position)
        let strange = ripe.filter { $0.grade == .strange }.map(\.position)
        let parents = plump.map { Parent(grade: .plump, tile: $0) } + strange.map { Parent(grade: .strange, tile: $0) }
        let corners = Set(field.keys.flatMap { tile in
            [tile, .init(row: tile.row - 1, column: tile.column), .init(row: tile.row, column: tile.column - 1),
             .init(row: tile.row - 1, column: tile.column - 1)]
        })
        let beds = corners.sorted().map { $0.bed() }.filter { bed in
            // An editable grid already enumerates its unknown tiles. Directions outside it are for partial reports.
            includeUnreportedTiles || bed.allSatisfy { field[$0] != nil }
        }
        let observedBeds = beds.filter { positions in
            positions.allSatisfy {
                guard let tile = field[$0] else { return false }
                return tile.state != .untilled && tile.state != .unknown
            }
        }
        var candidates: [Position: Candidate] = [:]
        var check = Set<Position>()
        let plumpSet = Set(plump), strangeSet = Set(strange)
        for bed in beds {
            guard let first = bed.first(where: plumpSet.contains), let second = bed.first(where: strangeSet.contains),
                  !bed.contains(where: { field[$0]?.state == .untilled }) else { continue }
            let missing = bed.filter { field[$0] == nil || field[$0]?.state == .unknown }
            if !missing.isEmpty {
                check.formUnion(missing)
                continue
            }
            let pair = [Parent(grade: .plump, tile: first), Parent(grade: .strange, tile: second)]
            for position in bed where candidates[position] == nil {
                let action: Candidate.Action
                if field[position]?.state == .empty { action = .sow }
                else if targets[position]?.state == .growing { action = .keepGrowing }
                else if let tile = targets[position], tile.state == .ripe, Self.ordinary(tile.grade) { action = .harvestThenCheck }
                else { continue }
                candidates[position] = .init(tile: position, action: action, parents: pair)
            }
        }
        let ordered = candidates.values.sorted { $0.tile < $1.tile }
        let replanting = ordered.isEmpty && check.isEmpty ? replant(in: observedBeds, field: field, parents: parents) : nil
        let sowCount = replanting?.sowAfterReplanting.count ?? ordered.filter { $0.action == .sow }.count
        let missing = Parent.Grade.allCases.filter { grade in
            !parents.contains { $0.grade == grade } && (dugUpPlants?[grade] ?? 0) == 0
        }
        return .init(parents: parents, candidates: ordered, checkTiles: check.sorted(), replanting: replanting,
                     harvests: ripe.filter { Self.ordinary($0.grade) }.map(\.position),
                     crowns: ripe.filter { $0.grade == .dreamcrown || $0.grade == .radiantCrown }.map(\.position),
                     seedBudget: seedsOnHand.map { min($0, sowCount) }, gradesToFind: missing)
    }

    private static func ordinary(_ grade: FarmingGuide.Grade?) -> Bool { grade == .regular || grade == .stunted }

    private func validatedTiles() throws -> [Position: Tile] {
        // A 2×2 bed may extend one tile to either side of a reported coordinate.
        guard !tiles.isEmpty, tiles.allSatisfy({ Int.min < $0.row && $0.row < Int.max && Int.min < $0.column && $0.column < Int.max }) else {
            throw InvalidReport.tiles
        }
        let counts = [seedsOnHand, harvestedProduce?.plump, harvestedProduce?.strange, dugUpPlants?.plump, dugUpPlants?.strange]
        guard counts.compactMap({ $0 }).allSatisfy({ $0 >= 0 }), farmingSkill.map({ $0 > 0 }) ?? true else {
            throw InvalidReport.counts
        }
        var field: [Position: Tile] = [:]
        for tile in tiles {
            if (tile.state == .empty || tile.state == .untilled) && (tile.crop != nil || tile.grade != nil) {
                throw InvalidReport.tileContents
            }
            guard field.updateValue(tile, forKey: tile.position) == nil else { throw InvalidReport.duplicateTile }
        }
        return field
    }

    private struct Placement {
        let tile: Position
        let move: Replanting.Move?
    }

    private func placements(_ grade: Parent.Grade, bed: [Position], empty: [Position], parents: [Parent]) -> [Placement] {
        let plants = parents.filter { $0.grade == grade }.map(\.tile)
        let standing = plants.filter(bed.contains).map { Placement(tile: $0, move: nil) }
        let fromTile = plants.first { !bed.contains($0) }
        let held = (dugUpPlants?[grade] ?? 0) > 0
        guard held || fromTile != nil else { return standing }
        return standing + empty.map {
            .init(tile: $0, move: .init(parent: .init(grade: grade, tile: $0), fromTile: held ? nil : fromTile))
        }
    }

    /// Prefer using a standing pair in place. Otherwise choose a bed with the fewest whole-plant moves.
    private func replant(in beds: [[Position]], field: [Position: Tile], parents: [Parent]) -> Replanting? {
        var best: Replanting?
        var bestRank: (Int, Int, Int)?
        var bedsByPosition: [Position: [[Position]]] = [:]
        for bed in beds {
            for position in bed { bedsByPosition[position, default: []].append(bed) }
        }
        for bed in beds {
            let empty = bed.filter { field[$0]?.state == .empty }
            guard !empty.isEmpty else { continue }
            let plumpPlacements = placements(.plump, bed: bed, empty: empty, parents: parents)
            let strangePlacements = placements(.strange, bed: bed, empty: empty, parents: parents)
            for plump in plumpPlacements {
                for strange in strangePlacements where strange.tile != plump.tile {
                    let moves = [plump.move, strange.move].compactMap { $0 }
                    guard !moves.isEmpty else { continue }
                    let shared = bedsByPosition[plump.tile, default: []].filter { $0.contains(strange.tile) }
                    let sow = Set(shared.joined()).filter {
                        $0 != plump.tile && $0 != strange.tile && field[$0]?.state == .empty
                    }.sorted()
                    guard !sow.isEmpty else { continue }
                    let rank = (moves.count, moves.filter { $0.fromTile != nil }.count, -sow.count)
                    if bestRank.map({ rank < $0 }) ?? true {
                        bestRank = rank
                        best = .init(moves: moves, sowAfterReplanting: sow)
                    }
                }
            }
        }
        return best
    }

    /// Turn the same field result into lines the companion can use without reinterpreting the layout.
    public func report(_ plan: Plan, skillStatus: FarmingGuide.SkillStatus = .unknown,
                       language: AdviceLanguage = .tool) -> [String] {
        let ready = plan.canPlant(with: skillStatus)
        var lines = [reportProvenance(language)]
        switch skillStatus {
        case .met: lines.append(language.core("Use the layout for Crown planting once the target grade is unlocked."))
        case .needsHigherLevel: lines.append(language.core("Protect the parents. Raise your Farming Skill before planting for this grade."))
        case .unknown: lines.append(language.core("Check your Farming Skill and the grade unlock in GreenNote before moving parents or sowing."))
        }
        for grade in Parent.Grade.allCases {
            let positions = plan.parents.filter { $0.grade == grade }.map { $0.tile.title(language) }
            let title = grade == .plump ? language.core("Plump") : language.core("Strange")
            if !positions.isEmpty {
                lines.append(language.core("Protect ripe %@ plants at %@.", title, positions.joined(separator: " / ")))
            }
            if let count = dugUpPlants?[grade] {
                lines.append(language.core("%@ whole plants already dug up · %@", title, count))
            }
            if let count = harvestedProduce?[grade] {
                lines.append(language.core("%@ harvested produce · %@", title, count))
            }
        }
        for candidate in plan.candidates {
            let action: String
            switch candidate.action {
            case .sow: action = ready ? language.core("Sow if you have seeds") : language.core("Possible sowing plot")
            case .keepGrowing: action = language.core("Leave the seedling growing")
            case .harvestThenCheck: action = language.core("Harvest the ordinary crop and check for empty soil before sowing")
            }
            let parents = candidate.parents.map { parent in
                let grade = parent.grade == .plump ? language.core("plump") : language.core("strange")
                return language.core("%@ at %@", grade, parent.tile.title(language))
            }
            let pair = language.usesLocalizedProse ? language.names(parents) : parents.joined(separator: " and ")
            lines.append(language.core("%@ · %@ · %@", action, candidate.tile.title(language), pair))
        }
        if !plan.checkTiles.isEmpty {
            lines.append(language.core("Check unclear tiles · %@", plan.checkTiles.map { $0.title(language) }.joined(separator: " / ")))
            if plan.candidates.isEmpty { lines.append(language.core("Check those squares before moving either parent.")) }
        }
        if let replant = plan.replanting {
            if seedsOnHand == nil { lines.append(language.core("Check how many seeds you have before moving either parent.")) }
            else if seedsOnHand == 0 { lines.append(language.core("Get more seeds for this crop before moving either parent.")) }
            lines += replant.moves.map { move in
                let from = move.fromTile.map { language.core("from %@", $0.title(language)) }
                    ?? language.core("from the dug-up plants")
                let grade = move.parent.grade == .plump ? language.core("plump") : language.core("strange")
                let destination = move.parent.tile.title(language)
                return ready ? language.core("Move the whole %@ plant %@ to %@.", grade, from, destination)
                    : language.core("Possible placement for the whole %@ plant %@ to %@.", grade, from, destination)
            }
            let plots = replant.sowAfterReplanting.map { $0.title(language) }.joined(separator: " / ")
            lines.append(ready ? language.core("Once both parents stand ripe, choose where to sow · %@", plots)
                              : language.core("Possible sowing plots · %@", plots))
        } else if plan.candidates.isEmpty && plan.checkTiles.isEmpty {
            let grades = plan.gradesToFind.map { $0 == .plump ? language.core("Plump") : language.core("Strange") }
            let missing = language.usesLocalizedProse ? language.names(grades) : grades.joined(separator: " and ")
            if !missing.isEmpty {
                lines.append(language.core("Check for whole %@ plants. Grow Plump crops among the same crop and Strange crops among different crops.", missing))
            }
            else { lines.append(language.core("Find a clear 2×2 bed with room for both ripe parents and at least one seedling.")) }
        }
        if let budget = plan.seedBudget { lines.append(language.core("Reported seeds cover %@ of the empty candidate tiles.", budget)) }
        else { lines.append(language.core("Check how many seeds you have before sowing.")) }
        if !plan.harvests.isEmpty {
            lines.append(language.core("Ordinary ripe crops to harvest · %@", plan.harvests.map { $0.title(language) }.joined(separator: " / ")))
        }
        if !plan.crowns.isEmpty {
            lines.append(language.core("Ripe Crown crops to keep until you choose a use · %@", plan.crowns.map { $0.title(language) }.joined(separator: " / ")))
        }
        lines += [
            language.core("The layout uses the same base crop for both ripe parents and the seedling. Digging moves a whole plant. Harvested produce goes in the bag."),
            language.core("A shared square indicates a chance. Confirm the unlock in GreenNote and the current soil before planting or harvesting."),
            "https://tooltip.gg/petit-planet/tutorials/farming/",
            "https://miracleparade.com/guides/how-to-grow-dreamcrown-crops",
        ]
        return lines
    }
}
