import Foundation

/// A gift the player says they gave, independent of chat visits and open gift goals.
public struct ReportedGift: Codable, Equatable, Sendable {
    public typealias Source = NeighborReportSource
    public typealias Timing = NeighborReportTime

    public let name, gift, note: String
    public let timing: Timing
    public let source: Source

    public init(name: String, gift: String, timing: Timing, source: Source = .playerReport, note: String = "") {
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.gift = gift.trimmingCharacters(in: .whitespacesAndNewlines)
        self.timing = timing
        self.source = source
        self.note = note
    }

    var valid: Bool {
        func label(_ value: String) -> Bool {
            !value.isEmpty && value.count <= 300 && value == value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return label(name) && label(gift) && note.count <= 1_500 && timing.earliest?.timeIntervalSinceReferenceDate.isFinite == true
    }

    public var report: String { report(copy: .tool) }

    public func report(copy: AdviceLanguage) -> String {
        let provenance = source == .screenshot ? copy.core("gift history screenshot") : copy.core("player report")
        return "\(name) · \(gift) · \(timing.label(copy: copy)) · \(provenance)" + (note.isEmpty ? "" : " · \(note)")
    }

    struct Key: Hashable { let name: String; let timing: Timing }
    var key: Key { Key(name: ReportedVisit.nameKey(name), timing: timing) }

    public func matches(items labels: [String]) -> Bool {
        let key = ReportedVisit.nameKey(gift)
        return labels.contains { ReportedVisit.nameKey($0) == key }
    }
}

extension PlayGoals {
    /// Keep all possibilities when a day-only report and another report overlap.
    public func possibleLastGifts(for name: String, through now: Date = .now) -> [ReportedGift] {
        let reports = giftReports.filter { $0.key.name == ReportedVisit.nameKey(name) && $0.timing.hasBegun(by: now) }
        guard let latestStart = reports.compactMap({ $0.timing.earliest }).max() else { return [] }
        return reports.filter { $0.timing.mayBeAtOrAfter(latestStart) }
    }

    public func giftTiming(for name: String, since cutoff: Date, through now: Date = .now) -> GiftRoundTiming {
        let reports = giftReports.filter { $0.key.name == ReportedVisit.nameKey(name) && $0.timing.hasBegun(by: now) }
        if reports.contains(where: { $0.timing.earliest.map { $0 >= cutoff } == true }) { return .recorded }
        return reports.contains { $0.timing.mayBeAtOrAfter(cutoff) } ? .checkGift : .unreported
    }

    /// Ask about gifts dated after this plan. They don't finish a stop or question a count yet.
    public func laterGiftWarning(at now: Date = .now, copy: AdviceLanguage = .tool) -> String? {
        let later = giftReports.filter { !$0.timing.hasBegun(by: now) }
        guard !later.isEmpty else { return nil }
        return copy.core("Check the recorded gift time. These are dated after this plan: %@", later.map { $0.report(copy: copy) }.joined(separator: "; "))
    }
}

public enum GiftRoundTiming: Equatable, Sendable { case recorded, checkGift, unreported }
