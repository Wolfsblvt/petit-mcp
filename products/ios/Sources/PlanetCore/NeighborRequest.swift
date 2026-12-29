import Foundation

/// A player's observation of one request or Bond Memo, stored on its visit goal.
public struct NeighborRequest: Codable, Equatable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Sendable {
        case request, bondMemo = "bond_memo"

        public var label: String { self == .bondMemo ? "Bond Memo" : "Neighbor request" }
    }

    public enum Status: String, CaseIterable, Codable, Sendable {
        case open, completed

        public var label: String { self == .open ? "Reported open" : "Reported complete" }
    }

    public let neighbor, objective: String
    public let title: String?
    public let kind: Kind
    public let status: Status
    public let source: NeighborReportSource
    public let observedAt: String?

    public init(neighbor: String, title: String? = nil, objective: String, kind: Kind, status: Status,
                source: NeighborReportSource = .playerReport, observedAt: String? = nil) {
        self.neighbor = neighbor.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = label?.isEmpty == false ? label : nil
        self.objective = objective.trimmingCharacters(in: .whitespacesAndNewlines)
        self.kind = kind
        self.status = status
        self.source = source
        self.observedAt = observedAt
    }

    public var instant: Date? { observedAt.flatMap(PlanetReading.instant) }
    public var displayTitle: String {
        if let title { return title }
        let first = objective.split(whereSeparator: \.isNewline).first.map(String.init) ?? objective
        return first.count <= 80 ? first : String(first.prefix(79)) + "…"
    }
    public var goalTitle: String { "\(neighbor) · \(displayTitle)" }
    public var provenance: String { (source == .screenshot ? "Screenshot" : "Player report") + " · " + (observedAt ?? "Observation time unknown") }
    public var summary: String { "\(kind.label) · \(goalTitle) · \(status.label) · \(provenance)\n\(objective)" }

    public func provenance(copy: AdviceLanguage) -> String {
        guard copy.usesLocalizedProse else { return provenance }
        let origin = source == .screenshot ? copy.core("Screenshot") : copy.core("Player report")
        return origin + " · " + (instant.map(copy.stamp) ?? observedAt ?? copy.core("Observation time unknown"))
    }

    public func summary(copy: AdviceLanguage) -> String {
        guard copy.usesLocalizedProse else { return summary }
        let request = kind == .bondMemo ? copy.core("Bond Memo") : copy.core("Neighbor request")
        let standing = status == .open ? copy.core("Reported open") : copy.core("Reported complete")
        return "\(request) · \(goalTitle) · \(standing) · \(provenance(copy: copy))\n\(objective)"
    }

    public var valid: Bool {
        func text(_ value: String, upTo limit: Int) -> Bool {
            (1...limit).contains(value.count) && value == value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text(neighbor, upTo: 300) && (title.map { text($0, upTo: 300) } ?? true) && text(objective, upTo: 1_500) &&
            (observedAt == nil || instant != nil)
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case neighbor, title, objective, kind, status, source, observedAt = "observed_at"
    }

    public static var fields: Set<String> { Set(CodingKeys.allCases.map(\.rawValue)) }
    public static let catalogue = ReferenceTable.source("neighbor-requests")
    public static let bondGuide = URL(string: "https://miracleparade.com/guides/neighbor-gift-guide")!
}

public enum NeighborRequestError: LocalizedError {
    case invalidReport, changedReport

    public var errorDescription: String? {
        switch self {
        case .invalidReport: "Choose a planet and enter the Neighbor and the objective you saw in game."
        case .changedReport: "That request changed. Open the saved report again before correcting it."
        }
    }
}
