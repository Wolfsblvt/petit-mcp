import Foundation

/// One confirmed observation of a Snowfall Neighbor and the corresponding event progress.
public struct SnowfallReport: Codable, Equatable, Identifiable, Sendable {
    public enum Source: String, CaseIterable, Codable, Sendable {
        case playerReport = "player_report", screenshot

        public var title: String {
            switch self {
            case .playerReport: "Player report"
            case .screenshot: "Screenshot"
            }
        }

        public func title(copy: AdviceLanguage) -> String { copy.core(title) }
    }

    public let id: UUID
    public let neighbor: String
    public let source: Source
    public let observedAt: String?
    public let completedStage, remainingForNextStage, availableArchiboos: Int?
    public let hasTravelPass: Bool?
    public let starseaEncounters, bondLevel: Int?

    public init(id: UUID = UUID(), neighbor: String, source: Source, observedAt: String? = nil,
                completedStage: Int? = nil, remainingForNextStage: Int? = nil, availableArchiboos: Int? = nil,
                hasTravelPass: Bool? = nil, starseaEncounters: Int? = nil, bondLevel: Int? = nil) {
        self.id = id
        self.neighbor = neighbor
        self.source = source
        self.observedAt = observedAt
        self.completedStage = completedStage
        self.remainingForNextStage = remainingForNextStage
        self.availableArchiboos = availableArchiboos
        self.hasTravelPass = hasTravelPass
        self.starseaEncounters = starseaEncounters
        self.bondLevel = bondLevel
    }

    public var instant: Date? { observedAt.flatMap(PlanetReading.instant) }
    public var hasKeepsakeFacts: Bool {
        completedStage != nil || remainingForNextStage != nil || availableArchiboos != nil || hasTravelPass != nil
    }
    public var hasInvitationFacts: Bool { starseaEncounters != nil || bondLevel != nil }
    public var provenance: String { provenance(copy: .tool) }

    public func provenance(copy: AdviceLanguage) -> String {
        let when = copy == .player ? instant.map { copy.stamp($0) } : observedAt
        return "\(source.title(copy: copy)) · \(when ?? copy.core("Observation time unknown"))"
    }

    public var evidence: [String] { evidence(copy: .tool) }

    public func evidence(copy: AdviceLanguage) -> [String] {
        [completedStage.map { copy.core("Last completed stage %@", $0) },
         remainingForNextStage.map { copy.core("%@ Archiboos left on the next stage", $0) },
         availableArchiboos.map { copy.core("%@ Archiboos on hand", $0) },
         hasTravelPass.map { $0 ? copy.core("Travel Pass reported") : copy.core("No Travel Pass reported") },
         starseaEncounters.map { copy.core("Starsea encounters %@", $0) },
         bondLevel.map { copy.core("Bond Level %@", $0) }].compactMap { $0 }
    }

    public var valid: Bool {
        Snowfall.neighbors.contains(neighbor) && (hasKeepsakeFacts || hasInvitationFacts) &&
            (observedAt == nil || instant != nil) && (remainingForNextStage == nil || completedStage != nil) &&
            [completedStage, remainingForNextStage, availableArchiboos, starseaEncounters, bondLevel]
                .compactMap { $0 }.allSatisfy { $0 >= 0 }
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id = "report_id", neighbor, source, observedAt = "observed_at"
        case completedStage = "completed_stage", remainingForNextStage = "remaining_for_next_stage"
        case availableArchiboos = "available_archiboos", hasTravelPass = "has_travel_pass"
        case starseaEncounters = "starsea_encounters", bondLevel = "bond_level"
    }

    public static var fields: Set<String> { Set(CodingKeys.allCases.map(\.rawValue)) }
}

public enum SnowfallReportError: LocalizedError {
    case invalidReport, changedReport

    public var errorDescription: String? {
        switch self {
        case .invalidReport: "Choose a planet and a Snowfall Neighbor. Include confirmed progress with any known observation time."
        case .changedReport: "This Snowfall report changed. Open the saved report again before replacing or forgetting it."
        }
    }
}
