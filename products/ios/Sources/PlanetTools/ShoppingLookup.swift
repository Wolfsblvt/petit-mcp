import Foundation
import MCP
import PlanetCore

enum ShoppingLookup {
    private static let spendingWords = #"\b(?:spend|spent|spending|buy|buys|buying|worth|shop|shops|price|prices|cost|costs|redeem|exchange|trade|ausgeben|ausgibt|kaufe|kaufen|kauft|wert|preis|preise|kostet|kosten|einlösen|eintauschen)\b|\bwhat (?:to )?do with\b|\buses? (?:for|of)\b"#
    private static let guideCurrencies = [
        ("Omni-Voucher", #"omni[- ]?vouchers?|vouchers?|giftarium|omni[- ]?gutscheine?"#),
        ("Footprint", #"footprints?|fußspur(?:en)?|fussspur(?:en)?"#),
        ("Bazaar Jelly", #"bazaar jell(?:y|ies)"#),
        ("Neighbor Outfit Token", #"(?:neighbor )?outfit tokens?"#)
    ]

    /// Identify one public currency locally. An earning or multi-currency question keeps ordinary guide behavior.
    static func spendingCurrency(in query: String) -> String? {
        let currencies = guideCurrencies.filter { _, words in
            query.range(of: #"\b(?:"# + words + #")\b"#, options: [.regularExpression, .caseInsensitive]) != nil
        }
        guard currencies.count == 1,
              query.range(of: spendingWords, options: [.regularExpression, .caseInsensitive]) != nil
              || query.localizedCaseInsensitiveContains("giftarium") else { return nil }
        return currencies.first?.0
    }

    /// Use exactly the public offer lookup, without a wallet, budget or raw question.
    static func spendingReport(_ currency: String, reader: CatalogueReader, language: String,
                               showTranslation: Bool) async throws -> (text: String, display: String?) {
        let name = GameMoney.name(currency, language: language)
        let heading = String(localized: "What you can buy with \(name)", bundle: .module)
        do {
            let answer = try await reader.shopAnswer(shop: nil, item: nil, kind: nil, currency: currency,
                budget: nil, affordable: false, plan: nil, limit: 20, offset: 0, language: language)
            let next = String(localized: "To check what fits an amount, use browse_shops with this currency and a budget.", bundle: .module)
            let display: String?
            if showTranslation {
                let shown = answer.text(copy: .player, names: await reader.displayNames())
                display = [heading, shown, AdviceLanguage.player.tools("Tell Sprout your budget and currency to see what you can afford.")]
                    .joined(separator: "\n")
            } else { display = nil }
            return ([heading, answer.text, next].joined(separator: "\n"), display)
        } catch {
            try Task.checkCancellation()
            let text = heading + "\n" + String(localized: "Public shop prices are unavailable. Check prices in game.", bundle: .module)
            return (text, showTranslation ? text : nil)
        }
    }

    private static let text: Value = ["type": "string", "minLength": 1, "maxLength": 160]
    static let tool = Tool(name: "browse_shops", title: "What does this shop sell and what can I afford?",
        description: "Browse public shelves, find an item price or compare individual offers with a budget. Use shop, shelf, item and currency names with language. Use kind for clothes, furniture, seeds, hairstyles or a furniture type such as Lighting or Seating. A shop like Loomix shows shelves and their cheapest listings. Shop Glenn’s Goods also says what each higher shop level adds, for whether a stall upgrade is worth it. Pass a shelf ID as shop to open it. For 500 Footprints use budget 500 and currency Footprints. Currency Omni-Voucher opens the Giftarium. To use the open planet’s dated count instead, set affordable true and name the currency. Keep temporary and introductory offers separate. Check stock in game.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "language": CatalogueLanguage.schema, "shop": text, "item": text, "kind": text, "currency": text,
            "budget": ["type": "integer", "minimum": 0], "affordable": ["type": "boolean"],
            "limit": ["type": "integer", "minimum": 1, "maximum": 50], "offset": ["type": "integer", "minimum": 0]
        ]], annotations: .init(readOnlyHint: true, openWorldHint: true))

    static let weeks = Tool(name: "get_greenmarket_weeks", title: "When is a good week to sell this crop?",
        description: "Find the current and next featured Greenmarket weeks for a crop, such as tomatoes, and when today’s prices change, even without saved bids. Pass the crop name with language and the game server if known. A featured week is a chance to compare prices. Use get_home_crop_bids for actual offers.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["crop"], "properties": [
            "language": CatalogueLanguage.schema, "crop": text, "game_server": BeforeResetLookup.clockFields["game_server"]!
        ]], annotations: .init(readOnlyHint: true, openWorldHint: true))

    private static func label(_ args: [String: Value], _ key: String) throws -> String? {
        guard let field = args[key] else { return nil }
        guard case .string(let value) = field, (1...160).contains(value.count),
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MCPError.invalidParams("Give a name for \(key) or leave it out.")
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func report(_ args: [String: Value], reader: CatalogueReader, journal: PlayGoalJournal,
                       scope: PlayGoalScope, display: Bool = false) async throws -> (text: String, card: AnswerCard, displayText: String?, displayCard: AnswerCard?) {
        guard args.keys.allSatisfy(["language", "shop", "item", "kind", "currency", "budget", "affordable", "limit", "offset"].contains),
              case .bool(let affordable) = args["affordable"] ?? .bool(false),
              case .int(let limit) = args["limit"] ?? .int(10), (1...50).contains(limit),
              case .int(let offset) = args["offset"] ?? .int(0), offset >= 0 else {
            throw MCPError.invalidParams("Use a shop, item, kind or currency, a limit from 1 to 50 and a nonnegative offset.")
        }
        var budget: Int?
        if let field = args["budget"] {
            guard case .int(let amount) = field, amount >= 0 else {
                throw MCPError.invalidParams("Give a nonnegative whole amount.")
            }
            budget = amount
        }
        var plan: PlayGoals?
        if affordable && budget == nil && scope.role != nil { plan = try await journal.read(scope) }
        let answer = try await reader.shopAnswer(shop: label(args, "shop"), item: label(args, "item"), kind: label(args, "kind"),
                                           currency: label(args, "currency"), budget: budget, affordable: affordable,
                                           plan: plan, limit: limit, offset: offset,
                                           language: CatalogueLanguage.read(args["language"]))
        let names = display ? await reader.displayNames() : nil
        return (answer.text, answer.card(offset: offset), display ? answer.text(copy: .player, names: names) : nil,
                display ? answer.card(offset: offset, names: names, copy: .player) : nil)
    }

    static func weekReport(_ args: [String: Value], reader: CatalogueReader, role: PlanetReading.Role?, showPlayer: Bool) async throws
        -> (text: String, display: String?) {
        guard args.keys.allSatisfy(["crop", "game_server", "language"].contains), let crop = try label(args, "crop") else {
            throw MCPError.invalidParams("Give a crop name and optionally the game server.")
        }
        return try await reader.greenmarketWeekReport(for: [crop], server: gameServer(args, role: role),
                                                       language: CatalogueLanguage.read(args["language"]), showPlayer: showPlayer)
    }

    static func gameServer(_ args: [String: Value], role: PlanetReading.Role?) throws -> BeforeResetGuide.Server? {
        let server = try BeforeResetLookup.clockPlan(args.filter { $0.key == "game_server" }, at: .now).server
        return server ?? gameServer(role)
    }

    static func gameServer(_ role: PlanetReading.Role?) -> BeforeResetGuide.Server? {
        guard let region = role?.server else { return nil }
        return BeforeResetGuide.Server(region: region)
    }

    /// Keep a usable sale comparison when the public calendar is down.
    static func saleWeeks(_ crops: [String], reader: CatalogueReader, role: PlanetReading.Role?) async throws -> String {
        guard !crops.isEmpty else { return "" }
        do {
            return "\n\n" + (try await reader.greenmarketWeeks(for: crops, server: gameServer(role)))
        } catch {
            try Task.checkCancellation()
            return "\n\nCouldn’t check featured Greenmarket weeks. Try the calendar again later."
        }
    }
}
