import Foundation

/// Read earlier checks from the public code table. Players redeem with HoYoverse.
public struct RedeemCodes: Decodable, Sendable {
    public static let source = URL(string: "https://api.miracleparade.com/v1/datasets/redeem-codes?langs=eng")!
    public static let guide = URL(string: "https://miracleparade.com/redeemable-codes")!
    public static let official = URL(string: "https://planet.hoyoverse.com/en-us/redeem")!
    public static let coverage = "Check your code on the official page or in game. " +
        "Earlier confirmations leave current availability and your account’s eligibility open. Rewards arrive in in-game mail."

    public static func coverage(copy: AdviceLanguage) -> String { copy.core(coverage) }

    public static func coverage(in passage: PlayerPassage) -> String { passage.core(coverage) }

    public enum Status: Int, CaseIterable, Sendable {
        case previouslyVerified, unconfirmed, fullyClaimed, expired

        public var title: String {
            switch self {
            case .previouslyVerified: "Previously verified"
            case .unconfirmed: "Unconfirmed"
            case .fullyClaimed: "Fully claimed"
            case .expired: "Expired"
            }
        }

        public var canTry: Bool { self == .previouslyVerified || self == .unconfirmed }

        public func title(copy: AdviceLanguage) -> String { copy.core(title) }

        public func title(in passage: PlayerPassage) -> String { passage.core(title) }
    }

    public struct Entry: Identifiable, Sendable {
        public let code: String
        public let reward: String?
        public let status: Status
        public let checkedOn, verifiedOn: String?
        public let expiry: Date?
        let expiryListed: Bool
        public var id: String { code }

        public var deadlineLabel: String {
            if let expiry { return "Listed deadline " + expiry.formatted(date: .abbreviated, time: .shortened) }
            return expiryListed ? "Listed deadline unclear" : "No published deadline"
        }

        public func deadlineLabel(copy: AdviceLanguage) -> String {
            guard copy.usesLocalizedProse else { return deadlineLabel }
            if let expiry { return copy.core("Listed deadline %@", copy.stamp(expiry)) }
            return expiryListed ? copy.core("Listed deadline unclear") : copy.core("No published deadline")
        }

        public var redeemURL: URL? {
            guard status.canTry else { return nil }
            return RedeemCodes.official.appending(queryItems: [URLQueryItem(name: "code", value: code)])
        }
    }

    private struct Section: Decodable, Sendable {
        let id: String
        let rows: [Row]
    }

    private struct Row: Decodable, Sendable {
        let code: String
        let reward, status: [String: String]?
        let state, checked, verified, until: String?

        func entry(at now: Date) -> Entry {
            let checkedOn = reportedDay(checked)
            let verifiedOn = reportedDay(verified).flatMap { day in
                let agreesWithCheck = checkedOn.map { day <= $0 } ?? true
                return agreesWithCheck ? day : nil
            }
            let expiry = until.flatMap(PlanetReading.instant)
            let status = status?["eng"]
            let flags = Set([status, state].compactMap { $0 })
            let assessment: Status
            if expiry.map({ now >= $0 }) == true || !flags.isDisjoint(with: ["expired", "Expired"]) {
                assessment = .expired
            } else if !flags.isDisjoint(with: ["exhausted", "fully_claimed", "Fully claimed"]) {
                assessment = .fullyClaimed
            } else if status == "Verified working", verifiedOn != nil {
                assessment = .previouslyVerified
            } else {
                assessment = .unconfirmed
            }
            return Entry(code: code, reward: reward?["eng"], status: assessment, checkedOn: checkedOn,
                         verifiedOn: verifiedOn, expiry: expiry, expiryListed: until.map { !$0.isEmpty } ?? false)
        }

        private func reportedDay(_ value: String?) -> String? {
            guard let value, NeighborGuide.BirthdayCalendar.gameDate(value) != nil else { return nil }
            return value
        }
    }

    private let rows: [Row]
    public private(set) var cachedAt: Date?
    private enum CodingKeys: String, CodingKey { case sections }

    public init(from decoder: Decoder) throws {
        let groups = try decoder.container(keyedBy: CodingKeys.self).decode([Section].self, forKey: .sections)
            .filter { $0.id == "codes" }
        guard groups.count == 1, let group = groups.first,
              group.rows.allSatisfy({ Self.isCode($0.code) }),
              Set(group.rows.map(\.code)).count == group.rows.count else { throw CatalogueReader.Failure.unavailable }
        rows = group.rows
    }

    public static func load(using reader: CatalogueReader = .shared) async throws -> Self {
        let (table, cachedAt) = try await reader.guide(Self.self, from: source)
        var result = table
        result.cachedAt = cachedAt
        return result
    }

    public static func isCode(_ code: String) -> Bool {
        code.range(of: #"^[A-Z0-9]+\z"#, options: .regularExpression) != nil
    }

    /// A new player has no other money before the first sale, so these come with every question about earning.
    public func doughLine(currency: String, at now: Date = .now, language: AdviceLanguage = .tool) -> String? {
        let paying = entries(at: now).compactMap { entry -> (code: String, dough: Int)? in
            guard let reward = entry.reward,
                  let paid = reward.range(of: #"\bDough\s*[×x]\s*[\d,]+"#, options: .regularExpression),
                  let dough = Int(reward[paid].filter(\.isNumber)) else { return nil }
            return (entry.code, dough)
        }
        guard !paying.isEmpty else { return nil }
        let total = paying.reduce(0) { $0 + $1.dough }
        let list = language.names(paying.map { "\($0.code) \($0.dough)" })
        return language.core("Codes to try · up to %@ %@ in all · %@ · Community reports. Any of them may have run out or already be used. Redeem in game or at %@",
                             String(total), currency, list, Self.official.absoluteString)
    }

    /// Exact searches show a source result even after the code closes.
    public func entries(code: String? = nil, includeClosed: Bool = false, at now: Date = .now) -> [Entry] {
        rows.filter { code == nil || $0.code == code }
            .map { $0.entry(at: now) }
            .filter { includeClosed || code != nil || $0.status.canTry }
            .sorted { ($0.status.rawValue, $0.expiry ?? .distantFuture, $0.code) <
                ($1.status.rawValue, $1.expiry ?? .distantFuture, $1.code) }
    }
}
