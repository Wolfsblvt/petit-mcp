import Foundation

/// A visit between two players. The bag, plans and memories stay here. Nothing about the friend is known or saved.
struct FriendVisit {
    let hosting: Bool
    let question: CatchGuide.Question
    /// The player's own places and memories, for a guest.
    let show: [String]
    let showPlayer: Bool
    /// A page shows the steps by itself and has nowhere to answer a question.
    var onPage = false
    /// A public table the check needs could not be read.
    var incomplete = false

    /// Miracle Parade's amounts for one Friendship Surprise Box, which has no catalogue entry of its own.
    static let box: [(id: String, name: String, amount: Int)] = [("forage.50000", "Wildgrass", 5), ("forage.30050", "Broken Seashell", 2)]
    static let listed = 5

    /// Player reports in the guide on permanent choices. Yoohoo also adds players on the same server.
    static let sameServer = "Same server · Both players need the same one, such as America or Europe. Player reports say it decides who you can play with, and it can’t be changed later · https://miracleparade.com/guides/things-you-cannot-undo"

    static func steps(hosting: Bool, copy: AdviceLanguage) -> [String] {
        let shared = "Limits are community reports. Check them in game · https://miracleparade.com/guides/trading-and-gifting"
        guard hosting else {
            return [Self.sameServer, "Star Code · Enter theirs in Multiplayer Settings. These visits don’t count toward the visiting limit.",
                    "Gift Table · Put a Friendship Surprise Box on it at their Planet Station, or give it in person. A daily limit exists. Its number is unknown.",
                    "Specific gifts · A flower is a supported direct gift when you are together. Use another held item only if the game offers that item in the give interaction. Neighbor gift wrap is for in-game Neighbors, not a way to pack a chosen item into a Friendship Surprise Box. The box is random; you cannot choose its contents or pack your furniture or clothes into it.",
                    "No Gift Table? · Ask the host to check Memo. Their Planet Station needs to be built through For a Brand-New Planet Station; the Gift Table appears after the station is rebuilt. Until then, you can still give a flower in person.",
                    "Welcome Gift Stand · This is on your planet for your own guests. It is separate from the Gift Table where a visitor leaves a Friendship Surprise Box for the host.",
                    "Flowers · Water your host’s flowers; this may help new colors grow.",
                    "Flowers · Any flower you own can be a gift from your Backpack.",
                    "Their Trading Rack · 3 purchases a day. Several of one item count as one, so buy them together.",
                    "Their Glenn’s Goods · Their picks differ from yours. 5 limited items a day on friends’ planets.",
                    "Their Greenmarket · Sell crops there if they have one. A daily limit exists. Its number is unknown.",
                    "Tools · Agree what you may gather and where before using tools.", shared].map { copy.core($0) }
        }
        return [Self.sameServer, "First · Finish building. Opening Planetmaker ends a multiplayer session.",
                "Star Code · Share yours, or open your planet for a set time in Multiplayer Settings. These visits don’t count toward the visiting limit.",
                "Trading Rack · Set your own price. Each visitor gets 3 purchases a day. A slot takes one kind of item a day.",
                "Welcome Gift Stand · Leave a gift and check who may claim it in Station Management. One claim a day per planet.",
                "Gift Table · Your Planet Station’s table is where visitors leave Friendship Surprise Boxes for you. The box contents are random; the Welcome Gift Stand is where you leave chosen items for guests.",
                "Your Glenn’s Goods · They can buy 5 limited items a day. It takes nothing from your stock.",
                "Flowers · A guest can water yours; this may help new colors grow.",
                "Tools · Agree what they may gather and where before giving permission.", shared].map { copy.core($0) }
    }

    /// Only the first shared stop. The catching tool has the alternatives.
    func stop(in creatures: [CatalogueValue], plan: PlayGoals?, copy: PlayerPassage? = nil) -> [String] {
        let answer = CatchGuide.answer(question, table: creatures, plan: plan, skipOnesIHave: false,
                                       limit: Self.listed, offset: 0, notice: nil,
                                       displayNames: copy == nil ? nil : GameNames())
        let lines = (answer.spotReport ?? "").components(separatedBy: "\n")
        guard let index = lines.firstIndex(where: { $0.hasPrefix("Best · ") }) else { return [] }
        let unknown = !hosting && question.region == nil
        if let copy {
            let heading = copy.core("Best") + " · "
            let displayed = (answer.displaySpotReport ?? answer.spotReport ?? "").components(separatedBy: "\n")
            guard let first = displayed.firstIndex(where: { $0.hasPrefix(heading) }) else { return [] }
            let caution = unknown ? copy.core("Ask which galaxy your friend is in before choosing where to catch creatures.")
                : question.home.note(copy: .player)
            var result = [copy.core("Try catching creatures together") + " · " + String(displayed[first].dropFirst(heading.count))]
            if displayed.indices.contains(first + 1) { result.append(displayed[first + 1]) }
            return result + [caution, copy.core("These are game-clock hours. Check what your friend still needs.")]
        }
        let galaxy = unknown ? "Your friend’s galaxy is unknown. Ask which one before choosing this stop." : question.home.note
        var stop = ["Catch together · " + String(lines[index].dropFirst("Best · ".count))]
        if lines.indices.contains(index + 1) { stop.append(lines[index + 1]) }
        stop.append(galaxy)
        if let notice = question.seasonNotice { stop.append(notice) }
        stop.append("Game clock hours, not odds. Your friend’s own needs are unknown.")
        return stop
    }
}

/// How visits work, for a page that needs no model, planet or connection.
public enum FriendVisitGuide {
    /// The page links its source once, so each step drops its own address.
    public static func steps(hosting: Bool) -> [String] {
        FriendVisit.steps(hosting: hosting, copy: .player).map {
            $0.replacingOccurrences(of: #"( ·)? https://\S+$"#, with: "", options: .regularExpression)
        }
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
    private func giftBox(spare: [String: Int], recount: [String: String], copy: PlayerPassage? = nil, onPage: Bool = false) -> [String] {
        var boxes: [Int?] = []
        var materials: [String] = []
        for part in FriendVisit.box {
            let have = recount[part.id] == nil ? spare[part.id] : nil
            boxes.append(have.map { $0 / part.amount })
            let item = name(part.id) ?? part.name
            materials.append(copy.map { text in
                have.map { text.core("%@ · %@ of %@", item, text.number($0), text.number(part.amount)) }
                    ?? text.core("%@ · check how many you have for the %@ needed", item, text.number(part.amount))
            } ?? "\(item) \(have.map(String.init) ?? "?") of \(part.amount)")
        }
        if let copy {
            let status: String
            if boxes.contains(0) { status = copy.core("You’re short on materials.") }
            else if boxes.contains(nil) { status = copy.core("Check the missing counts first.") }
            else { status = copy.core("You have materials for %@.", copy.number(boxes.compactMap { $0 }.min() ?? 0)) }
            let needed = onPage ? materials : [materials.joined(separator: " · ")]
            return [copy.core("Friendship Surprise Box") + " · " + status] + needed + [
                    copy.core("Learn its Inspo Card first, then craft it at the DIY Bench. Check whether you’ve already learned it.")]
        }
        let status: String
        if boxes.contains(0) { status = "short" }
        else if boxes.contains(nil) { status = "check counts" }
        else { status = "materials ready for \(boxes.compactMap { $0 }.min() ?? 0)" }
        return ["Friendship Surprise Box · \(status) · " + materials.joined(separator: ", "),
                "Learn its Inspo Card first, then craft it at the DIY Bench. I don’t know if you have learned it."]
    }

    func visitReport(_ visit: FriendVisit, hasPlan: Bool, spare: [String: Int], reasons: [String: [String: Int]],
                     recount: [String: String], checks: [String], unclear: [String] = [], copy: PlayerPassage? = nil) -> String {
        let heading = visit.hosting ? "A friend visits your planet" : "You visit a friend’s planet"
        var lines = visit.onPage ? [] : [copy?.core(heading) ?? heading]
        if visit.hosting {
            if let copy {
                if visit.show.isEmpty { lines.append(copy.core("Which corner do you like most? Show that one first.")) }
                else { lines += [copy.core("Ideas from your journal (original wording)")] + visit.show }
            } else {
                lines += visit.show.isEmpty ? ["Which corner do you like most? Show that one first."] : visit.show.map { "Show · " + $0 }
            }
        }
        lines += giftBox(spare: spare, recount: recount, copy: copy, onPage: visit.onPage)

        let dates = Dictionary(grouping: stacks) { $0.catalogueItemID ?? $0.itemID }
            .compactMapValues { rows in rows.max { $0.observedAt < $1.observedAt } }
        func stock(_ id: String) -> String {
            let label = "\(name(id) ?? id) ×\(spare[id] ?? 0)"
            guard let row = dates[id] else { return label }
            if let copy {
                return label + (row.origin == .thisCheck ? copy.core(" (just reported, unsaved)") : " (" + copy.date(row.observedAt) + ")")
            }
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
            let count = offers.count - FriendVisit.listed
            let more = count > 0 ? (copy?.core(" and %@ more", String(count)) ?? " and \(count) more") : ""
            let use = visit.hosting ? "Spare for your Trading Rack · " : "Spare crops for their Greenmarket · "
            lines.append((copy?.core(use) ?? use) + offers.prefix(FriendVisit.listed).map(stock).joined(separator: ", ") + more)
        }
        if !flowers.isEmpty {
            let names = flowers.prefix(FriendVisit.listed).map(stock).joined(separator: ", ")
            lines.append(copy?.core("Flowers to give · %@ · check whether a gift limit applies", names)
                         ?? ("Flowers to give · " + names + " · no limit known"))
        }
        // A chat gets the checks below. The page says only what makes "spare" uncertain.
        if visit.onPage, let copy {
            if !unclear.isEmpty, !offers.isEmpty || !flowers.isEmpty {
                let plans = AdviceLanguage.passage(copy).names(Array(unclear.prefix(3)))
                lines.append(copy.core("Not everything is known yet for %@. Check there before you give something away or sell it.", plans))
            }
            if visit.incomplete { lines.append(copy.core("Some public tables couldn’t be read. This list may be incomplete.")) }
        }
        if stacks.isEmpty && !visit.onPage {
            let empty = "I know no counts. Name a few spare stacks or flowers and I’ll check them."
            lines.append(copy?.core(empty) ?? empty)
        }
        let held = reasons.keys.sorted().prefix(FriendVisit.listed).map { id -> String in
            let amount = (reasons[id] ?? [:]).values.reduce(0, +)
            return "\(name(id) ?? id) ×\(amount)"
        }
        if !held.isEmpty { lines.append((copy?.core("Keep for your plans · ") ?? "Keep for your plans · ") + held.joined(separator: ", ")) }
        let again = recount.keys.sorted().filter { items[$0] != nil }.compactMap { name($0) }
        if !again.isEmpty {
            lines.append((copy?.core("Recount before offering · ") ?? "Recount before offering · ") + again.prefix(FriendVisit.listed).joined(separator: ", "))
        }
        // The checks quote the assistant's own words. The page has its own lines above.
        if !visit.onPage {
            if !checks.isEmpty, let copy { lines.append(copy.core("Bag checks (original wording)")) }
            lines += checks.prefix(3)
        }

        lines += visit.stop(in: items.values.filter { $0["kind"]?.string == "critter" }, plan: hasPlan ? plan : nil, copy: copy)
        if visit.onPage { return lines.joined(separator: "\n") }
        return (lines + FriendVisit.steps(hosting: visit.hosting, copy: copy.map { AdviceLanguage.passage($0) } ?? .tool)).joined(separator: "\n")
    }
}
