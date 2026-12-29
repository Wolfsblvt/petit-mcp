import Foundation
import WebKit

/// One account-level observation. HoYoLAB supplies no planet identity in these fields.
public struct WebCheckInReading: Codable, Equatable, Sendable {
    public let checkedIn: Bool
    public let daysClaimed: Int
    public let observedAt: Date
    // Older device readings predate Files import and came directly from HoYoLAB.
    private let imported: Bool?
    public var fromFile: Bool { imported == true }

    init(checkedIn: Bool, daysClaimed: Int, observedAt: Date, imported: Bool? = nil) {
        self.checkedIn = checkedIn
        self.daysClaimed = daysClaimed
        self.observedAt = observedAt
        self.imported = imported
    }

    public var report: String { report(copy: .tool) }

    public func report(copy: AdviceLanguage) -> String {
        let state = checkedIn ? copy.core("Checked in") : copy.core("Not checked in")
        let source = fromFile ? copy.core("Imported HoYoLAB web event") : copy.core("HoYoLAB web event")
        return "\(source) · \(copy.stamp(observedAt))\n" + copy.core("%@ at that reading · %@ rewards claimed.", state, daysClaimed) + " " +
            copy.core("The website account has no planet ID here. Read again for current status. In-game tasks are separate.")
    }

    /// Word the observed account state for the screen without changing the saved or tool report.
    public var playerReport: String {
        let copy = AdviceLanguage.player
        let source = copy.core(fromFile ? "Imported HoYoLAB web event" : "HoYoLAB web event")
        let state = copy.core(checkedIn ? "Checked in at that reading." : "Not checked in at that reading.")
        return [source + " · " + copy.stamp(observedAt), state,
                copy.core("Rewards claimed: %@.", copy.number(daysClaimed)),
                copy.core("This reading is for the website account. Check again for current status. In-game tasks are separate.")]
            .joined(separator: "\n")
    }

    public enum Failure: Error { case signIn, unavailable }

    /// Ask for only the status GET in the signed-in Card's isolated WebKit world.
    @MainActor public static func read(from browser: WKWebView,
                                       allowed: (@MainActor @Sendable () async -> Bool)? = nil) async throws -> Self {
        struct Reply: Decodable { let checkedIn: Bool; let daysClaimed: Int }
        func onCard() -> Bool {
            guard !browser.isLoading, let url = browser.url else { return false }
            return url.scheme == "https" && url.host == "act.hoyolab.com" && url.path == "/app/hyg-game-record/index.html"
                && url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
        }
        guard onCard() else { throw Failure.unavailable }
        let script = """
            if (permissionHandler && !await window.webkit.messageHandlers[permissionHandler].postMessage(null)) return "interrupted";
            if (location.origin !== "https://act.hoyolab.com" || location.pathname !== "/app/hyg-game-record/index.html")
                return "unavailable";
            const controller = new AbortController();
            const timeout = setTimeout(() => controller.abort(), 12000);
            try {
                const response = await fetch("https://sg-act-public-api.hoyolab.com/event/luna/hyg/os/info?act_id=e202611201450041&lang=en-us", {
                    method: "GET", headers: {"x-rpc-signgame": "hyg"}, credentials: "include",
                    cache: "no-store", redirect: "error", referrerPolicy: "origin", signal: controller.signal
                });
                if (response.status === 401) return "sign_in";
                if (!response.ok) return "unavailable";
                const {retcode, data} = await response.json();
                if (retcode === -100) return "sign_in";
                if (retcode !== 0 || typeof data?.is_sign !== "boolean" ||
                    !Number.isSafeInteger(data.total_sign_day) || data.total_sign_day < 0) return "unavailable";
                return JSON.stringify({checkedIn: data.is_sign, daysClaimed: data.total_sign_day});
            } finally {
                clearTimeout(timeout);
            }
            """
        let raw = try await ReadingScript.run(script, in: browser, arguments: [:], allowed: allowed, timeout: .seconds(15))
        try Task.checkCancellation()
        if let allowed, !(await allowed()) { throw CancellationError() }
        guard onCard(), let value = raw else { throw Failure.unavailable }
        if value == "interrupted" { throw CancellationError() }
        if value == "sign_in" { throw Failure.signIn }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: Data(value.utf8)) else { throw Failure.unavailable }
        return Self(checkedIn: reply.checkedIn, daysClaimed: reply.daysClaimed, observedAt: .now)
    }
}

/// The device keeps only the last reading the player chose to save. Sign-out removes it.
public actor WebCheckInJournal {
    public static let device = WebCheckInJournal(file: URL.applicationSupportDirectory
        .appendingPathComponent("PlanetJournal", isDirectory: true).appendingPathComponent("web-check-in.json"))
    private let file: URL
    public init(file: URL) { self.file = file }

    /// Read only the account status from a full collector export. A planet import never calls this.
    public func previewImport(_ url: URL) throws -> WebCheckInReading {
        struct Status: Decodable {
            let observed_at: String
            let checked_in: Bool
            let days_claimed: Int
        }
        struct Packet: Decodable {
            let format: String
            let web_check_in: Status
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let packet = try JSONDecoder().decode(Packet.self, from: Data(contentsOf: url))
        let status = packet.web_check_in
        guard ["petit-readings-v3", "petit-readings-v4"].contains(packet.format),
              let date = PlanetReading.instant(status.observed_at), date <= Date.now,
              status.days_claimed >= 0 else { throw URLError(.cannotParseResponse) }
        return WebCheckInReading(checkedIn: status.checked_in, daysClaimed: status.days_claimed,
                                 observedAt: date, imported: true)
    }

    public func read() throws -> WebCheckInReading? {
        do {
            let saved = try JSONDecoder().decode(WebCheckInReading.self, from: Data(contentsOf: file))
            guard saved.daysClaimed >= 0 else { throw URLError(.cannotParseResponse) }
            return saved
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    public func save(_ reading: WebCheckInReading, allowed: @Sendable () -> Bool = { true }) throws {
        guard allowed() else { throw CancellationError() }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(reading).write(to: file, options: .atomic)
    }

    public func clear() throws {
        do { try FileManager.default.removeItem(at: file) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { return }
    }
}

/// A public sequence of rewards, indexed by claims rather than days on the calendar.
public struct WebCheckIn: Sendable {
    private struct Reward: Decodable, Sendable {
        let name: String
        let amount: Int
        private enum CodingKeys: String, CodingKey { case name, amount = "cnt" }
    }

    private struct Reply: Decodable {
        struct Calendar: Decodable {
            let month: Int
            let biz: String
            let awards: [Reward]
        }
        let retcode: Int
        let data: Calendar?
    }

    public static let page = URL(string: "https://act.hoyolab.com/planet/mx-community/signin/index.html#/pages/index?act_id=e202611201450041&biz=planet")!
    private static let endpoint = URL(string: "https://sg-act-public-api.hoyolab.com/event/luna/hyg/os/home?act_id=e202611201450041&lang=en-us")!
    public let month: Int
    private let rewards: [Reward]
    public let observedAt: Date
    public var monthName: String { monthName(language: .tool) }

    public func monthName(language: AdviceLanguage) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        if language.usesLocalizedProse { formatter.locale = PlayerLanguage.locale }
        return formatter.monthSymbols[month - 1]
    }

    /// The count is for local comparison. This request is the same for every player.
    public static func load(session: URLSession = .shared) async throws -> Self {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpShouldHandleCookies = false
        request.setValue("hyg", forHTTPHeaderField: "x-rpc-signgame")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try decode(data, at: Date())
    }

    static func decode(_ data: Data, at date: Date) throws -> Self {
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        guard reply.retcode == 0, let calendar = reply.data, calendar.biz == "hyg",
              (1...12).contains(calendar.month), !calendar.awards.isEmpty,
              calendar.awards.allSatisfy({ $0.amount > 0 && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { throw URLError(.cannotParseResponse) }
        return Self(month: calendar.month, rewards: calendar.awards, observedAt: date)
    }

    public var rewardLines: [String] { rewardLines(language: .tool) }
    public var rewardNames: [String] { Set(rewards.map(\.name)).sorted() }

    public func rewardLines(language: AdviceLanguage) -> [String] {
        rewards.indices.map { line(at: $0, language: language) }
    }

    private func line(at index: Int, language: AdviceLanguage) -> String {
        let reward = rewards[index]
        return language.core("Claim %@ · %@ × %@", index + 1, reward.amount, reward.name)
    }

    /// A count alone cannot show whether another reward can be claimed today.
    public func next(after daysClaimed: Int?, reward: String? = nil, language: AdviceLanguage = .tool) -> String {
        let count = daysClaimed ?? 0
        guard (0...rewards.count).contains(count) else {
            return language.core("Check the month and enter a count from 0 to %@.", rewards.count)
        }
        if let reward {
            let matches = rewards.indices.filter { rewards[$0].name.caseInsensitiveCompare(reward) == .orderedSame }
            guard !matches.isEmpty else { return language.core("No match for %@ in this sequence.", reward) }
            guard let index = matches.first(where: { $0 >= count }) else {
                return language.core("No more %@ in this sequence.", reward)
            }
            let claim = line(at: index, language: language)
            if daysClaimed == nil { return language.core("First appearance · %@", claim) }
            if index > count { return language.core("%@ more check-ins · %@", index + 1 - count, claim) }
        }
        guard daysClaimed != nil else { return language.core("Enter the number already claimed this month.") }
        if count == rewards.count { return language.core("That covers all %@ rewards in this sequence.", count) }
        return language.core("Next in sequence · %@", line(at: count, language: language))
    }

    /// Near a month boundary the event's reset zone can change which sequence a count belongs to.
    public func matches(_ reading: WebCheckInReading) -> Bool {
        guard reading.observedAt <= observedAt else { return false }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        return utc.component(.month, from: observedAt) == month && [-12, 14].allSatisfy { hours in
            let shifted = reading.observedAt.addingTimeInterval(Double(hours) * 3600)
            return utc.isDate(shifted, equalTo: observedAt, toGranularity: .month)
        }
    }

    public func report(daysClaimed: Int?, reward: String? = nil, saved: WebCheckInReading? = nil, copy: AdviceLanguage = .tool) -> String {
        var lines = [copy.core("HoYoLAB · %@ web check-in · read %@", monthName(language: copy), copy.stamp(observedAt)),
                     copy.core("Public reward sequence. Today’s claim status and in-game daily tasks are unknown.")]
        if let count = daysClaimed { lines.append(copy.core("Using your count of %@ for this month.", count)) }
        if daysClaimed == nil, let saved {
            lines.append(saved.report(copy: copy))
            if matches(saved) {
                lines.append(copy.core("Estimate from the saved count · %@", next(after: saved.daysClaimed, reward: reward, language: copy)))
            } else {
                lines.append(copy.core("The saved count could belong to another month. Check the event or supply this month’s count."))
                if let reward { lines.append(next(after: nil, reward: reward, language: copy)) }
            }
        } else if daysClaimed != nil || reward != nil {
            lines.append(next(after: daysClaimed, reward: reward, language: copy))
        }
        lines += rewardLines(language: copy)
        return lines.joined(separator: "\n")
    }

    public static let sample = Self(month: 3, rewards: [
        Reward(name: "Sample pear", amount: 2), Reward(name: "Sample tea", amount: 1),
        Reward(name: "Sample stone", amount: 5), Reward(name: "Sample pear", amount: 3)
    ], observedAt: Date(timeIntervalSince1970: 1772366400))
}
