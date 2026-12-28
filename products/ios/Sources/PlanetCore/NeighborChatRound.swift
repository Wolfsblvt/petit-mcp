import Foundation

/// A player-confirmed conversation with one Neighbor. Visit marks and gifts are separate records.
public struct NeighborChatReport: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let timing: NeighborReportTime
    public let source: NeighborReportSource

    public init(id: UUID = UUID(), name: String, timing: NeighborReportTime, source: NeighborReportSource = .playerReport) {
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.timing = timing
        self.source = source
    }

    var valid: Bool {
        !name.isEmpty && name.count <= 300 && name == name.trimmingCharacters(in: .whitespacesAndNewlines) &&
            timing.earliest?.timeIntervalSinceReferenceDate.isFinite == true
    }

    public var sourceLabel: String { source == .screenshot ? "Screenshot" : "Player report" }
    public var summary: String { summary(copy: .tool) }

    public func summary(copy: AdviceLanguage) -> String {
        "\(name) · \(timing.label(copy: copy)) · \(sourceLabel(copy: copy))"
    }

    public func sourceLabel(copy: AdviceLanguage) -> String {
        source == .screenshot ? copy.core("Screenshot") : copy.core("Player report")
    }
}

public enum NeighborChatError: LocalizedError {
    case invalidReport, changedReport

    public var errorDescription: String? {
        switch self {
        case .invalidReport: "Choose a planet and a Neighbor. Enter a conversation time or a date with its time zone."
        case .changedReport: "That chat report changed. Open the saved report again to correct it."
        }
    }
}

/// Review daily chat reports against the actual game reset and a dated or player-confirmed list of Neighbors.
public struct NeighborChatRound: Sendable {
    public enum Status: Int, Sendable {
        case unreported, checkTime, recorded, resetUnknown

        public var label: String { label(copy: .tool) }

        public func label(copy: AdviceLanguage) -> String {
            switch self {
            case .unreported: copy.core("No chat reported since reset")
            case .checkTime: copy.core("Check whether the chat was after reset")
            case .recorded: copy.core("Chat reported since reset")
            case .resetUnknown: copy.core("Reset time unknown")
            }
        }
    }

    public struct Stop: Identifiable, Sendable {
        public let name: String
        public let status: Status
        public let latest: NeighborChatReport?
        public var id: String { ReportedVisit.nameKey(name) }
    }

    public static let guide = URL(string: "https://miracleparade.com/guides/neighbor-gift-guide")!
    public let reset: Date?
    public let card: PlanetReading?
    public let stops: [Stop]

    public init(card: PlanetReading?, names: [String]? = nil, chats: [NeighborChatReport], clock: BeforeResetGuide) {
        self.card = names == nil && card?.roster != nil ? card : nil
        reset = clock.gameDayStart
        let grouped = Dictionary(grouping: chats.filter { $0.timing.earliest.map { $0 <= clock.now } == true }) {
            ReportedVisit.nameKey($0.name)
        }
        var seen = Set<String>()
        stops = (names ?? card?.roster?.names ?? []).compactMap { name -> Stop? in
            let key = ReportedVisit.nameKey(name)
            guard seen.insert(key).inserted else { return nil }
            let reports = grouped[key] ?? []
            let latest = reports.max { ($0.timing.earliest ?? .distantPast) < ($1.timing.earliest ?? .distantPast) }
            guard let reset = clock.gameDayStart else { return Stop(name: name, status: .resetUnknown, latest: latest) }
            let current = reports.filter { $0.timing.mayBeAtOrAfter(reset) }
            let confirmed = current.filter { $0.timing.earliest.map { $0 >= reset } == true }
            if let newest = confirmed.max(by: { ($0.timing.earliest ?? .distantPast) < ($1.timing.earliest ?? .distantPast) }) {
                return Stop(name: name, status: .recorded, latest: newest)
            }
            return Stop(name: name, status: current.isEmpty ? .unreported : .checkTime, latest: latest)
        }.sorted { lhs, rhs in
            if lhs.status != rhs.status { return lhs.status.rawValue < rhs.status.rawValue }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }
}
