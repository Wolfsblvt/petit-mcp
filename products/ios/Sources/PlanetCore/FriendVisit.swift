import Foundation

/// A visit between two players. The bag, plans and memories stay here. Nothing about the friend is known or saved.
struct FriendVisit {
    let hosting: Bool
    let question: CatchGuide.Question
    /// The player's own places and memories, for a guest.
    let show: [String]

    /// Miracle Parade's amounts for one Friendship Surprise Box, which has no catalogue entry of its own.
    static let box: [(id: String, name: String, amount: Int)] = [("forage.50000", "Wildgrass", 5), ("forage.30050", "Broken Seashell", 2)]
    static let listed = 5

    /// Player reports in the guide on permanent choices. Yoohoo also adds players on the same server.
    static let sameServer = "Same server · Both players need the same one, such as America or Europe. Player reports say it decides who you can play with, and it can’t be changed later · https://miracleparade.com/guides/things-you-cannot-undo"

    var steps: [String] {
        let shared = "Limits are community reports. Check them in game · https://miracleparade.com/guides/trading-and-gifting"
        guard hosting else {
            return [Self.sameServer, "Star Code · Enter theirs in Multiplayer Settings. These visits don’t count toward the visiting limit.",
                    "Gift Table · Put a Friendship Surprise Box on it at their Planet Station, or give it in person. A daily limit exists. Its number is unknown.",
                    "Their Trading Rack · 3 purchases a day. Several of one item count as one, so buy them together.",
                    "Their Glenn’s Goods · Their picks differ from yours. 5 limited items a day on friends’ planets.",
                    "Their Greenmarket · Sell crops there if they have one. A daily limit exists. Its number is unknown.",
                    "Tools · Ask before gathering.", shared]
        }
        return [Self.sameServer, "First · Finish building. Opening Planetmaker ends a multiplayer session.",
                "Star Code · Share yours, or open your planet for a set time in Multiplayer Settings. These visits don’t count toward the visiting limit.",
                "Trading Rack · Set your own price. Each visitor gets 3 purchases a day. A slot takes one kind of item a day.",
                "Welcome Gift Stand · Leave a gift and check who may claim it in Station Management. One claim a day per planet.",
                "Your Glenn’s Goods · They can buy 5 limited items a day. It takes nothing from your stock.",
                "Tools · Give permission if they want to gather.", shared]
    }

    /// Only the first shared stop. The catching tool has the alternatives.
    func stop(in creatures: [CatalogueValue], plan: PlayGoals?) -> [String] {
        let answer = CatchGuide.answer(question, table: creatures, plan: plan, skipOnesIHave: false,
                                       limit: Self.listed, offset: 0, notice: nil)
        let lines = (answer.spotReport ?? "").components(separatedBy: "\n")
        guard let index = lines.firstIndex(where: { $0.hasPrefix("Best · ") }) else { return [] }
        let unknown = !hosting && question.region == nil
        let galaxy = unknown ? "Your friend’s galaxy is unknown. Ask which one before choosing this stop." : question.home.note
        var stop = ["Catch together · " + String(lines[index].dropFirst("Best · ".count))]
        if lines.indices.contains(index + 1) { stop.append(lines[index + 1]) }
        stop.append(galaxy)
        if let notice = question.seasonNotice { stop.append(notice) }
        stop.append("Game clock hours, not odds. Your friend’s own needs are unknown.")
        return stop
    }
}

/// The passage search misses the page that answers this, so a question about two servers also gets the fact.
public enum ServerQuestion {
    private static let servers = #"\bcross[- ]?(server|region)|\bservers?\b|\bservidor|\bserveur|\bсервер|サーバー|서버|伺服器|服务器"#
    private static let together = #"cross|friend|visit|together|multiplayer|co-?op|different|other|transfer|change|switch|freund|besuch|zusammen|wechsel|amig|visita|ami\b|друз|フレンド|친구|好友"#

    public static func answer(_ query: String) -> String? {
        let said = query.lowercased()
        guard [servers, together].allSatisfy({ said.range(of: $0, options: .regularExpression) != nil }) else { return nil }
        return FriendVisit.sameServer
    }
}

extension BagReview {
    /// Keep the first specimen of a creature the player still needs.
    func collectionHolds(_ evidence: [String: [CatchGuide.Mark]]) -> [String: String] {
        evidence.compactMapValues { marks -> String? in
            let kinds = Set(marks.map(\.kind))
            guard !kinds.contains("donated") else { return nil }
            var needs: [String] = []
            if kinds.contains("wanted") && !kinds.contains("discovered") { needs.append("Omnidex") }
            if kinds.contains("not_donated") { needs.append("Omni-Gallery") }
            return needs.isEmpty ? nil : needs.joined(separator: " + ")
        }
    }

    /// Count only uncommitted materials. A stack nobody counted is not a missing one.
    private func giftBox(spare: [String: Int], recount: [String: String]) -> [String] {
        var boxes: [Int?] = []
        var materials: [String] = []
        for part in FriendVisit.box {
            let have = recount[part.id] == nil ? spare[part.id] : nil
            boxes.append(have.map { $0 / part.amount })
            materials.append("\(name(part.id) ?? part.name) \(have.map(String.init) ?? "?") of \(part.amount)")
        }
        let status: String
        if boxes.contains(0) { status = "short" }
        else if boxes.contains(nil) { status = "check counts" }
        else { status = "materials ready for \(boxes.compactMap { $0 }.min() ?? 0)" }
        return ["Friendship Surprise Box · \(status) · " + materials.joined(separator: ", "),
                "Learn its Inspo Card first, then craft it at the DIY Bench. I don’t know if you have learned it."]
    }

    func visitReport(_ visit: FriendVisit, hasPlan: Bool, spare: [String: Int], reasons: [String: [String: Int]],
                     recount: [String: String], checks: [String]) -> String {
        var lines = [visit.hosting ? "A friend visits your planet" : "You visit a friend’s planet"]
        if visit.hosting {
            lines += visit.show.isEmpty ? ["Which corner do you like most? Show that one first."] : visit.show.map { "Show · " + $0 }
        }
        lines += giftBox(spare: spare, recount: recount)

        let dates = Dictionary(grouping: stacks) { $0.catalogueItemID ?? $0.itemID }
            .compactMapValues { rows in rows.max { $0.observedAt < $1.observedAt } }
        func stock(_ id: String) -> String {
            let label = "\(name(id) ?? id) ×\(spare[id] ?? 0)"
            guard let row = dates[id] else { return label }
            return label + (row.origin == .thisCheck ? " (said now, unsaved)" : " (" + row.observedAt.ISO8601Format() + ")")
        }
        func price(_ id: String) -> Double { unitPrice(id) ?? 0 }
        var offers: [String] = []
        var flowers: [String] = []
        for (id, amount) in spare where amount > 0 && !FriendVisit.box.contains(where: { $0.id == id }) {
            guard let item = items[id], ["crop.", "forage.", "critter."].contains(where: id.hasPrefix) else { continue }
            if item.facts(["Type"], language: "eng").contains("Flower") {
                flowers.append(id)
                continue
            }
            // Most harvested crops sit in the forage table. Only crops sell at a friend's Greenmarket.
            let harvest = id.hasPrefix("crop.") || !item.facts(["Crop", "Grown from"], language: "eng").isEmpty
            if visit.hosting || harvest { offers.append(id) }
        }
        offers.sort { (-price($0), $0) < (-price($1), $1) }
        flowers.sort { (-(spare[$0] ?? 0), $0) < (-(spare[$1] ?? 0), $1) }
        if !offers.isEmpty {
            let more = offers.count > FriendVisit.listed ? " and \(offers.count - FriendVisit.listed) more" : ""
            let use = visit.hosting ? "Spare for your Trading Rack · " : "Spare crops for their Greenmarket · "
            lines.append(use + offers.prefix(FriendVisit.listed).map(stock).joined(separator: ", ") + more)
        }
        if !flowers.isEmpty {
            lines.append("Flowers to give · " + flowers.prefix(FriendVisit.listed).map(stock).joined(separator: ", ") + " · no limit known")
        }
        if stacks.isEmpty { lines.append("I know no counts. Name a few spare stacks or flowers and I’ll check them.") }
        let held = reasons.keys.sorted().prefix(FriendVisit.listed).map { id -> String in
            let amount = (reasons[id] ?? [:]).values.reduce(0, +)
            return "\(name(id) ?? id) ×\(amount)"
        }
        if !held.isEmpty { lines.append("Keep for your plans · " + held.joined(separator: ", ")) }
        let again = recount.keys.sorted().filter { items[$0] != nil }.compactMap { name($0) }
        if !again.isEmpty { lines.append("Recount before offering · " + again.prefix(FriendVisit.listed).joined(separator: ", ")) }
        lines += checks.prefix(3)

        lines += visit.stop(in: items.values.filter { $0["kind"]?.string == "critter" }, plan: hasPlan ? plan : nil)
        return (lines + visit.steps).joined(separator: "\n")
    }
}
