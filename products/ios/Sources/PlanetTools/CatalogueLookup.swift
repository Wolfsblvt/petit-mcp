import Foundation
import MCP
import PlanetCore

enum CatalogueLookup {
    static let redeemCodes = Tool(name: "list_redeem_codes", title: "Check free game redeem codes",
        description: "Look up a specific code or find codes to try, with last check and expiry where known. Verify eligibility and remaining uses in game. Expired and fully claimed codes are hidden in the general list unless requested. This never redeems a code.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "code": ["type": "string"], "include_closed": ["type": "boolean"],
        ]], annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func redeemCodeReport(_ arguments: [String: Value], reader: CatalogueReader, at referenceTime: Date? = nil,
                                 showPlayer: Bool = false) async throws -> (text: String, display: String?) {
        guard arguments.keys.allSatisfy({ $0 == "code" || $0 == "include_closed" }),
              case .bool(let includeClosed) = arguments["include_closed"] ?? .bool(false) else {
            throw MCPError.invalidParams("Give one optional code and a true or false include_closed value.")
        }
        var code: String?
        if let value = arguments["code"] {
            guard case .string(let input) = value else { throw MCPError.invalidParams("Enter a redeem code.") }
            let candidate = input.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard RedeemCodes.isCode(candidate) else { throw MCPError.invalidParams("Enter the letters and digits of one redeem code.") }
            code = candidate
        }
        let table = try await RedeemCodes.load(using: reader)
        let now = referenceTime ?? .now
        let entries = table.entries(code: code, includeClosed: includeClosed, at: now)
        var lines = ["Miracle Parade · Redeem codes · \(RedeemCodes.guide.absoluteString)",
                     "Deadline comparison at \(now.ISO8601Format())."]
        if let cachedAt = table.cachedAt { lines.append("Saved reference from \(cachedAt.ISO8601Format()).") }
        if entries.isEmpty { lines.append("No matching codes in the returned table.") }
        for entry in entries {
            let facts: [String?] = [
                entry.code, entry.status.title, entry.reward ?? "Reward unlisted",
                entry.checkedOn.map { "Checked \($0)" }, entry.verifiedOn.map { "Worked on \($0)" },
                entry.expiry.map { "Listed deadline \($0.ISO8601Format())" } ?? entry.deadlineLabel,
                entry.redeemURL?.absoluteString,
            ]
            lines.append(facts.compactMap { $0 }.joined(separator: " · "))
        }
        let text = (lines + [RedeemCodes.coverage, RedeemCodes.official.absoluteString]).joined(separator: "\n")
        let display = showPlayer ? PlayerPassage.render { copy in
            var shown = [copy.tools("Redeem codes · Miracle Parade"), RedeemCodes.guide.absoluteString,
                         copy.tools("Deadlines checked against %@.", copy.date(now))]
            if let cachedAt = table.cachedAt { shown.append(copy.tools("Reference saved on %@.", copy.date(cachedAt))) }
            if entries.isEmpty { shown.append(copy.tools("No matching redeem codes were listed.")) }
            for entry in entries {
                let deadline = entry.expiry.map { copy.tools("Published deadline · %@", copy.date($0)) }
                    ?? copy.tools(entry.deadlineLabel)
                let facts = [entry.code, entry.status.title(in: copy),
                             entry.checkedOn.map { copy.tools("Checked on %@", $0) },
                             entry.verifiedOn.map { copy.tools("Worked on %@", $0) },
                             deadline, entry.redeemURL?.absoluteString]
                shown.append(facts.compactMap { $0 }.joined(separator: " · "))
                if let reward = entry.reward { shown.append(copy.tools("Published rewards (original wording): %@", reward)) }
                else { shown.append(copy.tools("No reward was listed.")) }
            }
            shown += [RedeemCodes.coverage(in: copy), RedeemCodes.official.absoluteString]
            return shown.joined(separator: "\n")
        } : nil
        return (text, display)
    }

    static let tool = Tool(name: "search_catalogue", title: "Find a game item by name",
        description: "Find public items, materials, crops, recipes and other entries by name. Use it when the player names an item and you need its exact catalogue ID for a gathering trip. Pass language and the game name as given. Search runs on this device. Clarify if multiple entries match.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["query"],
                      "properties": ["language": CatalogueLanguage.schema, "query": ["type": "string", "minLength": 1, "maxLength": 100],
                                     "limit": ["type": "integer", "minimum": 1, "maximum": .int(CatalogueReader.searchLimit)]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static let uses = Tool(name: "find_item_uses", title: "What can I use this item for?",
        description: "Find public Neighbor gift, crafting and cooking links for one exact catalogue item ID from search_catalogue or the player's identified bag. Use relation and offset to page individual groups. Cooking ingredient labels are leads; check the exact grade and recipe before using them. No ownership or unlock inference.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["item_id"],
                      "properties": ["item_id": ["type": "string"],
                                     "relation": ["type": "string", "minLength": 1, "maxLength": 80],
                                     "limit": ["type": "integer", "minimum": 1, "maximum": 50],
                                     "offset": ["type": "integer", "minimum": 0]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static let guides = Tool(name: "search_game_guides", title: "Find a gameplay guide",
        description: "Find offline English or German tree Inspo Card leads as well as community guides for Bond, progression, events, Dough and Rebella's stones. Ask how to get an Unidentified Stone, have Rebella guess its quality, or choose which three stones to crack today. For spending, include the currency name to get its shop prices. For someone who just started, search “Choices you cannot undo”, then “first week daily habits beginner”. For boat range, boosts or Wandering Stars, use the Starboat upgrade facts from the same tool. General guide search uses plain English game words. Summarize and link the original pages.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["query"],
                      "properties": ["query": ["type": "string", "minLength": 1, "maxLength": 200],
                                     "limit": ["type": "integer", "minimum": 1, "maximum": 8]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static let calendar = Tool(name: "get_game_calendar", title: "When are the next market and season windows?",
        description: "Look up published Miracle Parade season and featured crop windows for an explicit in-game date, and the creatures that leave when the season ends. Times use the game's server clock without offsets. Check live player market bids separately.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["starting"],
                      "properties": ["starting": ["type": "string", "format": "date"],
                                     "windows": ["type": "integer", "minimum": 1, "maximum": 8]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static let events = Tool(name: "get_event_calendar", title: "Which game events end soon?",
        description: "Find published event deadlines and rewards by the player's explicit in-game date. The next seven game days' deadlines appear first, with a count across the source before the list limit. Distinguish activities closing inside a longer event and give their short actions. Check original notices and in-game eligibility. Calendar lookup is read-only.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["starting"],
                      "properties": ["starting": ["type": "string", "format": "date"],
                                     "limit": ["type": "integer", "minimum": 1, "maximum": 30]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func eventReport(_ arguments: [String: Value], reader: CatalogueReader, showTranslation: Bool) async throws
        -> (text: String, display: String?) {
        guard arguments.keys.allSatisfy(["starting", "limit"].contains), case .string(let day) = arguments["starting"],
              NeighborGuide.BirthdayCalendar.gameDate(day) != nil,
              case .int(let limit) = arguments["limit"] ?? .int(20), (1...30).contains(limit) else {
            throw MCPError.invalidParams("Give the in-game date as YYYY-MM-DD and an optional event limit from 1 to 30.")
        }
        let calendar = try await reader.eventCalendar(starting: day, limit: limit)
        var lines = ["Miracle Parade · Published events · \(ReferenceTable.source("events").absoluteString)", "From \(day) · \(calendar.totalMatching) matching events"]
        lines.append("Published deadlines in the next 7 game days: \(calendar.weekDeadlineCount)")
        for event in calendar.events {
            let status: String
            if event.upcoming(on: day) { status = "Upcoming" }
            else if event.parentEvent != nil { status = "Time not checked" }
            else if event.end == nil && !event.continuesUntilClaimed { status = "End unknown" }
            else { status = "Listed current" }
            let title = [event.parentEvent, event.title].compactMap { $0 }.joined(separator: " · ")
            lines.append("\(title) · \(status) · Starts \(event.start) · \(event.end == nil ? event.endingLabel : "Ends " + event.endingLabel)")
            if let timing = event.supplementalTiming { lines.append("Published timing: " + timing) }
            if let action = event.playerAction(copy: .tool) { lines.append(action) }
            if let reward = event.rewardSummary { lines.append(reward) }
            if let url = event.announcementURL { lines.append(url.absoluteString) }
        }
        lines.append("Published timing only. Date-only endings have no exact cutoff time. Check the original notice and in-game eligibility, progress and claims.")
        let text = lines.joined(separator: "\n")
        guard showTranslation else { return (text, nil) }
        let language = GameLanguage.selected
        let published = language == .eng ? calendar : try await reader.eventCalendar(starting: day, limit: limit, language: language.rawValue)
        let copy = AdviceLanguage.player
        var display = [
            copy.tools("Miracle Parade · Published events · %@", ReferenceTable.source("events").absoluteString),
            copy.tools("From %@ · %@ matching events", copy.publishedTime(day), published.totalMatching),
            copy.tools("Published deadlines in the next 7 game days: %@", published.weekDeadlineCount),
        ]
        if published.events.isEmpty { display.append(copy.tools("No published events match this date.")) }
        for event in published.events {
            let status = if event.upcoming(on: day) { copy.tools("Upcoming") }
                else if event.parentEvent != nil { copy.tools("Time not checked") }
                else if event.end == nil && !event.continuesUntilClaimed { copy.tools("End unknown") }
                else { copy.tools("Listed current") }
            let end: String
            if let date = event.end { end = copy.tools("Ends %@", copy.publishedTime(date)) }
            else { end = event.continuesUntilClaimed ? copy.tools("Until claimed · check eligibility") : copy.tools("End date unknown") }
            let title = [event.parentEvent, event.playerTitle(in: language)].compactMap { $0 }.joined(separator: " · ")
            display.append(copy.tools("%@ · %@ · Starts %@ · %@", title, status, copy.publishedTime(event.start), end))
            if let timing = event.supplementalTiming { display.append(copy.tools("Published timing (original wording): %@", timing)) }
            if let action = event.playerAction(copy: .player) { display.append(action) }
            if let reward = event.rewardSummary { display.append(copy.tools("Published rewards (original wording): %@", reward)) }
            if let url = event.announcementURL { display.append(url.absoluteString) }
        }
        display.append(copy.tools("Published timing only. Date-only endings have no exact cutoff time. Check the original notice and in-game eligibility, progress and claims."))
        return (text, display.joined(separator: "\n"))
    }

    static let news = Tool(name: "get_game_news", title: "What new official announcements are available?",
        description: "Read recent official Petit Planet announcement links indexed by Miracle Parade. Give since to find announcements from a date. Community summaries may be missing. Read original official notices for exact event dates, eligibility and complete rules.",
        inputSchema: ["type": "object", "additionalProperties": false,
                      "properties": ["since": ["type": "string", "format": "date"],
                                     "limit": ["type": "integer", "minimum": 1, "maximum": 20]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static let reference = Tool(name: "lookup_game_reference", title: "Search public gameplay reference tables",
        description: "Find detailed Bond Memos, Neighbor requests, achievements, Vignettes, weather and other data tables. Omit table to discover available keys. Search a table by row text, item ID or Neighbor name. Search stays on this device. Keep table, query and section unchanged while paging. Personal progress and stock remain unknown.",
        inputSchema: ["type": "object", "additionalProperties": false,
                      "properties": ["table": ["type": "string", "minLength": 1, "maxLength": 120],
                                     "query": ["type": "string", "maxLength": 160],
                                     "section": ["type": "string", "minLength": 1],
                                     "limit": ["type": "integer", "minimum": 1, "maximum": 40],
                                     "offset": ["type": "integer", "minimum": 0]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static let vignette = Tool(name: "plan_vignette", title: "Plan a Vignette from the public checklist",
        description: "Look up a named Vignette in Miracle Parade and compare its specific items with dated counts from the open journal. Includes public Giftarium prices and conditional Glenn's Goods prices when listed, including in the personal journal before connecting a planet. Confirm flexible categories, placement and open shop offers in game. Use visible screenshot requirements when they differ.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["name"],
                      "properties": ["name": ["type": "string", "minLength": 1, "maxLength": 160],
                                     "section": ["type": "string"], "include_crafting": ["type": "boolean"]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static let vignetteCandidates = Tool(name: "discover_vignettes", title: "Find Vignettes close to my counted bag",
        description: "Rank published Vignettes independently using this journal’s dated counts; unknown and flexible requirements remain unchecked. Filter by public text or exact creature or reward name/ID. Pass confirmed completed setup names and optional section to exclude them for this call. No items reserved or completion inferred.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "query": ["type": "string"], "creature": ["type": "string"], "reward": ["type": "string"],
            "offset": ["type": "integer", "minimum": 0], "limit": ["type": "integer", "minimum": 1, "maximum": 30],
            "observed_setups": ["type": "array", "items": ["type": "object", "additionalProperties": false,
                "required": ["name", "status"], "properties": ["name": ["type": "string"], "section": ["type": "string"],
                    "status": ["type": "string", "enum": ["completed", "incomplete", "unknown"]]]]]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func rankedVignettes(_ arguments: [String: Value], reader: CatalogueReader, plan: PlayGoals,
                                showPlayer: Bool) async throws -> (text: String, display: String?) {
        guard arguments.keys.allSatisfy(["query", "offset", "limit", "creature", "reward", "observed_setups"].contains),
              case .string(let query) = arguments["query"] ?? .string(""),
              case .string(let creature) = arguments["creature"] ?? .string(""),
              case .string(let reward) = arguments["reward"] ?? .string(""),
              case .array(let observations) = arguments["observed_setups"] ?? .array([]),
              case .int(let limit) = arguments["limit"] ?? .int(5), (1...30).contains(limit),
              case .int(let offset) = arguments["offset"] ?? .int(0), offset >= 0 else {
            throw MCPError.invalidParams("Give an optional public reference query and nonnegative offset.")
        }
        let player = showPlayer ? PlayerPassage.begin() : nil
        let language = showPlayer ? GameLanguage.selected.rawValue : "eng"
        let table = try await reader.referenceTable("vignettes", language: language, canonicalItems: true)
        let all = table.vignetteCandidates(in: plan, copy: player.map(AdviceLanguage.passage))
        var observed: [String: Set<String>] = [:]
        var unresolved: [String] = []
        for value in observations {
            guard case .object(let row) = value, row.keys.allSatisfy(["name", "section", "status"].contains),
                  case .string(let name) = row["name"], case .string(let section) = row["section"] ?? .string(""),
                  case .string(let status) = row["status"], ["completed", "incomplete", "unknown"].contains(status) else {
                throw MCPError.invalidParams("Use a setup name, optional section and observed status.")
            }
            let matches = all.filter {
                ($0.name.caseInsensitiveCompare(name) == .orderedSame ||
                    $0.match.displayName?.caseInsensitiveCompare(name) == .orderedSame) &&
                    (section.isEmpty || $0.match.section == section || $0.match.displaySection == section)
            }
            if matches.count == 1, let match = matches.first { observed[match.id, default: []].insert(status) }
            else { unresolved.append(name) }
        }
        let matchingIDs = Set(table.matches(query: query).map(\.id))
        let candidates = all.filter { candidate in
            matchingIDs.contains(candidate.id) && observed[candidate.id] != ["completed"] &&
                (creature.isEmpty || candidate.matchesInterest(creature, field: "attracts")) &&
                (reward.isEmpty || candidate.matchesInterest(reward, field: "reward"))
        }
        let source = ReferenceTable.source("vignettes").absoluteString
        let page = candidates.dropFirst(offset).prefix(limit)
        let more = offset < candidates.count && candidates.count - offset > limit
        var lines = ["\(candidates.count) matching published checklists · " + source] +
            unresolved.map { "Unresolved setup observation: " + $0 }
        for candidate in page {
            lines += [candidate.match.report, candidate.summary] + candidate.evidence
            if let statuses = observed[candidate.id], statuses.count > 1 { lines.append("Conflicting setup observations · " + statuses.sorted().joined(separator: ", ")) }
        }
        if more { lines.append("More matches: offset \(offset + limit)") }
        lines.append("Each candidate uses the same dated bag independently. Confirm flexible items, current setup and placement in game. Use plan_vignette for acquisition clues.")
        let text = lines.joined(separator: "\n")
        guard let player else { return (text, nil) }
        let copy = AdviceLanguage.passage(player)
        var display = [copy.tools("Matching published Vignette checklists · %@", copy.number(candidates.count)), source]
        display += unresolved.map { copy.tools("Couldn’t match this setup you mentioned: “%@”", $0) }
        for candidate in page {
            display += [candidate.match.vignetteReport(language: language, copy: copy), candidate.summary(copy: copy)]
            display += candidate.playerEvidence
            if let statuses = observed[candidate.id], statuses.count > 1 {
                display.append(copy.tools("Your saved reports disagree about whether this setup is finished."))
            }
        }
        if more { display.append(copy.tools("Ask Sprout for more matching Vignettes.")) }
        display.append(copy.tools("Each Vignette is compared with the same dated bag on its own. Check flexible items and placement in game. Ask Sprout where to get the items."))
        return (text, player.finish(display.joined(separator: "\n")))
    }

    static let saveVignette = Tool(name: "save_vignette_goal", title: "Save a published Vignette to my play plan",
        description: "Only when the player asks to save a named published Vignette, keep its checklist and source in this plan. Use the exact Vignette name from plan_vignette, or look it up by name. Choose a distinct title for another copy. Existing saved choices and notes stay intact on retry. Flexible categories remain unconfirmed. Use the screenshot's visible requirements instead when available.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["name"],
                      "properties": ["name": ["type": "string", "minLength": 1, "maxLength": 160],
                                     "section": ["type": "string"], "title": ["type": "string", "minLength": 1, "maxLength": 160]]],
        annotations: .init(readOnlyHint: false, idempotentHint: true, openWorldHint: true))

    private static func vignetteMatches(_ name: String, section: String, table: ReferenceTable) -> [ReferenceTable.Match] {
        let matches = table.matches(query: name).filter { row in
            row.section != "decorating-skill" && (section.isEmpty || row.section == section || row.displaySection == section) &&
                (row.fields.contains { $0.id == "name" && $0.value.localizedStandardContains(name) } ||
                 row.displayName?.localizedStandardContains(name) == true)
        }
        let exact = matches.filter { row in
            row.fields.contains { $0.id == "name" && $0.value.caseInsensitiveCompare(name) == .orderedSame } ||
                row.displayName?.caseInsensitiveCompare(name) == .orderedSame
        }
        return exact.isEmpty ? matches : exact
    }

    static func saveVignetteGoal(_ arguments: [String: Value], reader: CatalogueReader,
                                 journal: PlayGoalJournal, scope: PlayGoalScope, showPlayer: Bool)
        async throws -> (goal: PlayGoal, displayTitle: String?) {
        guard arguments.keys.allSatisfy(["name", "title", "section"].contains), case .string(let raw) = arguments["name"],
              case .string(let section) = arguments["section"] ?? .string("") else {
            throw MCPError.invalidParams("Give the published Vignette name and optional goal title.")
        }
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...160).contains(name.count) else { throw MCPError.invalidParams("Give a Vignette name.") }
        let language = showPlayer ? GameLanguage.selected.rawValue : "eng"
        let table = try await reader.referenceTable("vignettes", language: language, canonicalItems: true)
        let choices = vignetteMatches(name, section: section, table: table)
        guard choices.count == 1, var goal = choices.first?.vignetteGoal(readAt: .now) else {
            throw MCPError.invalidParams("Choose one published Vignette with a readable checklist. Use plan_vignette first.")
        }
        if let value = arguments["title"] {
            guard case .string(let rawTitle) = value else { throw MCPError.invalidParams("Give a goal title.") }
            let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...160).contains(title.count) else { throw MCPError.invalidParams("Give a goal title.") }
            goal.title = title
        }
        do {
            let saved = try await journal.savePublishedVignette(goal, in: scope)
            let displayTitle = saved.title == saved.setup?.referenceName ? choices.first?.displayName : nil
            return (saved, displayTitle)
        }
        catch PlayGoalJournal.InputError.ambiguousGoal {
            throw MCPError.invalidParams("A different goal already uses that title. Choose a distinct title to keep both.")
        }
    }

    static func vignetteReport(_ arguments: [String: Value], reader: CatalogueReader, recipes: RecipeGuide,
                               goals: PlayGoalJournal, scope: PlayGoalScope, sample: Bool, showPlayer: Bool)
        async throws -> (text: String, display: String?) {
        guard arguments.keys.allSatisfy(["name", "section", "include_crafting"].contains), case .string(let raw) = arguments["name"],
              case .string(let section) = arguments["section"] ?? .string(""),
              case .bool(let includeCrafting) = arguments["include_crafting"] ?? .bool(false) else {
            throw MCPError.invalidParams("Give a Vignette name.")
        }
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...160).contains(name.count) else { throw MCPError.invalidParams("Give a Vignette name.") }
        let player = showPlayer ? PlayerPassage.begin() : nil
        let copy = player.map(AdviceLanguage.passage)
        let language = showPlayer ? GameLanguage.selected.rawValue : "eng"
        let table = try await reader.referenceTable("vignettes", language: language, canonicalItems: true)
        let choices = vignetteMatches(name, section: section, table: table)
        guard let match = choices.first, choices.count == 1 else {
            if choices.isEmpty {
                let message = "No matching published Vignette."
                return (message, copy.flatMap { player?.finish($0.tools(message)) })
            }
            let options = choices.compactMap { row in row.fields.first(where: { $0.id == "name" }).map { "\($0.value) [\(row.section)]" } }
            let display = copy.map { copy in
                copy.tools("Choose a Vignette: %@", copy.names(choices.compactMap { row in
                    row.displayName.map { $0 + " · " + row.displaySection }
                }))
            }
            return ("Choose a Vignette: " + options.joined(separator: ", "), display.flatMap { player?.finish($0) })
        }
        let source = "Miracle Parade · \(ReferenceTable.source("vignettes").absoluteString)"
        var lines = [source, match.report]
        var display = copy.map { [source, match.vignetteReport(language: language, copy: $0)] } ?? []
        let required = match.fields.first { $0.id == "items" }?.items ?? []
        var targets: [String: Int] = [:]
        var names: [String: String] = [:]
        for item in required {
            guard let ref = item.ref, RecipeGuide.isGatheringItemID(ref),
                  let quantity = item.qty.flatMap({ Int(exactly: $0) }), quantity > 0 else {
                lines.append("Check exact requirement: \(item.report)")
                if let copy { display.append(copy.tools("Check this exact requirement: %@", item.playerReport(language: language, copy: copy))) }
                continue
            }
            let sum = targets[ref, default: 0].addingReportingOverflow(quantity)
            guard !sum.overflow else { throw MCPError.invalidParams("The published item count is too large to compare.") }
            targets[ref] = sum.partialValue
            names[ref] = item.title
        }
        if !targets.isEmpty, scope.role != nil || !sample {
            let plan = try await goals.read(scope)
            let gameNames = showPlayer ? await reader.displayNames() : GameNames()
            let gathering = try await recipes.gatheringAnswer(targets: targets, in: plan, sample: sample, names: names,
                                                              gameNames: gameNames, player: player)
            lines.append(gathering.text)
            if let text = gathering.display { display.append(text) }
            if includeCrafting && !sample {
                do {
                    let leads = try await recipes.craftingRecipes(for: Set(targets.keys))
                    var missingCraftingReference = false
                    for lead in leads {
                        guard let output = lead.outputID, let target = targets[output] else { continue }
                        let stack = plan.recordedIngredients.first { $0.itemID == output }
                        let known = stack.flatMap {
                            plan.countWarning($0, ingredientID: output, ingredientName: names[output]) == nil ? $0.quantity : nil
                        }
                        let missing = max(0, target - max(0, known ?? 0))
                        // Which recipe cards we request comes from the public checklist, never the saved count.
                        let detail: RecipeGuide.Recipe
                        do { detail = try await recipes.recipe(lead.slug) }
                        catch {
                            try Task.checkCancellation()
                            if missing > 0 { missingCraftingReference = true }
                            continue
                        }
                        if missing == 0 { continue }
                        guard detail.id == lead.id, detail.outputID == output, detail.isMaterialCraft,
                              let outputQuantity = detail.outputQty, outputQuantity > 0 else {
                            lines.append("\(lead.title) · Verify the output quantity in game.")
                            if let copy {
                                display.append(copy.tools("%@ · Verify the output quantity in game.",
                                                          gameNames.playerRecipe(slug: lead.slug, fallback: lead.title)))
                            }
                            continue
                        }
                        let crafts = (missing - 1) / outputQuantity + 1
                        lines.append("\(detail.title) · \(crafts) crafts \(known == nil ? "if none are in the bag" : "for recorded shortage") · \(detail.source.absoluteString)")
                        lines.append(SavedRecipe(detail).packing(in: plan, crafts: crafts).report)
                        if let copy {
                            let title = gameNames.playerRecipe(slug: detail.slug, fallback: detail.title)
                            let quantity = copy.number(crafts)
                            let estimate = known == nil ? copy.tools("Crafts if none are in the bag · %@", quantity)
                                : copy.tools("Crafts for the recorded shortage · %@", quantity)
                            display += [title + " · " + estimate + " · " + detail.source.absoluteString,
                                        SavedRecipe(detail).packing(in: plan, crafts: crafts, names: gameNames, copy: copy).report]
                        }
                    }
                    lines.append("Crafting options use the same bag separately. Recipe unlock and current access require confirmation.")
                    if let copy { display.append(copy.tools("Crafting options use the same bag separately. Recipe unlock and current access require confirmation.")) }
                    if missingCraftingReference {
                        lines.append("Crafting reference unavailable; the checklist and acquisition comparison remain available.")
                        if let copy { display.append(copy.tools("The crafting guide is unavailable. You can still check the list and where to get the items.")) }
                    }
                } catch {
                    try Task.checkCancellation()
                    lines.append("Crafting reference unavailable; the checklist and acquisition comparison remain available.")
                    if let copy { display.append(copy.tools("The crafting guide is unavailable. You can still check the list and where to get the items.")) }
                }
            }
        }
        lines.append("Published reference only. Use the current screenshot's visible requirements if they differ, and confirm flexible items and placement in game.")
        if let copy {
            display.append(copy.tools("Use the checklist on your current screenshot if it differs. Confirm flexible items and placement in game."))
        }
        return (lines.joined(separator: "\n\n"), player?.finish(display.joined(separator: "\n\n")))
    }

    static func referenceReport(_ arguments: [String: Value], reader: CatalogueReader, showPlayer: Bool) async throws
        -> (text: String, display: String?) {
        guard arguments.keys.allSatisfy(["table", "query", "section", "limit", "offset"].contains),
              case .string(let query) = arguments["query"] ?? .string(""), query.count <= 160,
              case .int(let limit) = arguments["limit"] ?? .int(10), (1...40).contains(limit),
              case .int(let offset) = arguments["offset"] ?? .int(0), offset >= 0 else {
            throw MCPError.invalidParams("Use a public table key, optional query and valid result page.")
        }
        let rows: [String]
        var lines: [String]
        var shown: [String]
        let copy = AdviceLanguage.player
        if let tableValue = arguments["table"] {
            guard case .string(let key) = tableValue, ReferenceTable.validKey(key) else {
                throw MCPError.invalidParams("Choose a returned public table key.")
            }
            var section: String?
            if let value = arguments["section"] {
                guard case .string(let id) = value, !id.isEmpty else { throw MCPError.invalidParams("Choose a section ID.") }
                section = id
            }
            let table = try await reader.referenceTable(key)
            lines = ["Miracle Parade · \(table.name) · \(ReferenceTable.source(key).absoluteString)", table.detail,
                     "Sections: \(table.sectionIDs.joined(separator: ", "))"]
            shown = [copy.tools("Miracle Parade · Published table “%@”", table.name), ReferenceTable.source(key).absoluteString]
            if !table.detail.isEmpty { shown.append(copy.tools("Published description: “%@”", table.detail)) }
            rows = table.matches(query: query, section: section).map { "\($0.section) · \($0.report)" }
        } else {
            guard arguments["section"] == nil else { throw MCPError.invalidParams("Choose a table before a section.") }
            let index = try await reader.referenceTables()
            let tables = ReferenceTable.filter(index, query: query)
            lines = ["Miracle Parade · public reference table index"]
            shown = [copy.tools("Miracle Parade · Public reference tables")]
            if tables.isEmpty {
                lines.append("No table has these words in its title or description. Their rows were not searched. Choose the likeliest table and search again: "
                             + index.map(\.key).joined(separator: ", "))
                shown.append(copy.tools("No table title or description matches. Ask Sprout to search a specific table."))
            }
            rows = tables.map { "\($0.key) · \($0.name) · \($0.detail) · \($0.source.absoluteString)" }
        }
        lines.append("\(rows.count) matching entries")
        lines.append(contentsOf: rows.dropFirst(offset).prefix(limit))
        if offset < rows.count && rows.count - offset > limit { lines.append("More matches: offset \(offset + limit)") }
        lines.append("Published reference facts only. Current personal progress, unlocks, stock and availability require player evidence. If a dated in-game screenshot disagrees, explain the discrepancy and use the visible screenshot requirement for that player's plan.")
        if showPlayer {
            shown.append(copy.tools("Matching entries: %@", copy.number(rows.count)))
            shown += rows.dropFirst(offset).prefix(limit).map { copy.tools("Published entry: “%@”", $0) }
            if offset < rows.count && rows.count - offset > limit {
                shown.append(copy.tools("Ask Sprout for more matches in this table."))
            }
            shown.append(copy.tools("These are published reference entries. Check your progress, unlocks and supplies in the game."))
        }
        return (lines.joined(separator: "\n"), showPlayer ? shown.joined(separator: "\n") : nil)
    }

    static func newsReport(_ arguments: [String: Value], reader: CatalogueReader,
                           showPlayer: Bool = false) async throws -> (text: String, display: String?) {
        guard arguments.keys.allSatisfy({ $0 == "since" || $0 == "limit" }),
              case .int(let limit) = arguments["limit"] ?? .int(8), (1...20).contains(limit) else {
            throw MCPError.invalidParams("Use an optional date and result limit from 1 to 20.")
        }
        var since: String?
        if let value = arguments["since"] {
            guard case .string(let text) = value, NeighborGuide.BirthdayCalendar.gameDate(text) != nil else {
                throw MCPError.invalidParams("Give the date as YYYY-MM-DD.")
            }
            since = text
        }
        let announcements = try await reader.recentNews(since: since, limit: limit)
        var lines = ["Miracle Parade · Official announcement index"]
        for announcement in announcements {
            lines.append("\(announcement.date) · \(announcement.headline) · \(announcement.officialURL?.absoluteString ?? "")")
            if let summary = announcement.communitySummary, !summary.isEmpty { lines.append("Community summary: \(summary)") }
        }
        if announcements.isEmpty { lines.append("No matching announcements returned.") }
        lines.append("Open official notices for complete rules and event availability. Player eligibility and participation are unknown.")
        let display = showPlayer ? PlayerPassage.render { copy in
            var shown = [copy.tools("Game news · Official announcements collected by Miracle Parade")]
            if announcements.isEmpty { shown.append(copy.tools("No announcements match that date range.")) }
            for announcement in announcements {
                shown.append(copy.tools("%@ · Original headline: %@", announcement.date, announcement.headline))
                if let summary = announcement.communitySummary, !summary.isEmpty {
                    shown.append(copy.tools("Community summary (original wording): %@", summary))
                }
                if let url = announcement.officialURL { shown.append(url.absoluteString) }
            }
            shown.append(copy.tools("Open the official notice for the full rules. Check in game whether you can take part."))
            return shown.joined(separator: "\n")
        } : nil
        return (lines.joined(separator: "\n"), display)
    }

    static func calendarReport(_ arguments: [String: Value], reader: CatalogueReader, copy: AdviceLanguage = .tool) async throws -> String {
        guard arguments.keys.allSatisfy({ $0 == "starting" || $0 == "windows" }),
              case .string(let starting) = arguments["starting"],
              NeighborGuide.BirthdayCalendar.gameDate(starting) != nil,
              case .int(let windows) = arguments["windows"] ?? .int(3), (1...8).contains(windows) else {
            throw MCPError.invalidParams("Give the in-game date as YYYY-MM-DD and optionally 1 to 8 windows.")
        }
        let schedule = try await reader.gameCalendar(starting: starting, windows: windows)
        if copy.usesLocalizedProse {
            let names = await reader.displayNames()
            var display = [copy.tools("Miracle Parade calendar · from %@ · https://miracleparade.com/calendar", copy.publishedTime(starting))]
            for season in schedule.seasons {
                let label: String = switch season.season?.lowercased() {
                case "spring": copy.tools("Spring")
                case "summer": copy.tools("Summer")
                case "autumn", "fall": copy.tools("Autumn")
                case "winter": copy.tools("Winter")
                default: copy.tools("Unknown season")
                }
                display.append(copy.tools("%@ · %@ – %@", label, copy.publishedTime(season.start), copy.publishedTime(season.end)))
            }
            if let running = schedule.seasons.first?.season {
                display += try await CatchGuide.leavingReport(after: running, using: reader, copy: copy)
            }
            for market in schedule.market {
                let crops = copy.names(market.featuredCrops.map(names.playerCropLabel))
                display.append(copy.tools("Featured crops: %@ · %@ – %@", crops, copy.publishedTime(market.start), copy.publishedTime(market.end)))
            }
            if schedule.seasons.isEmpty || schedule.market.isEmpty {
                display.append(copy.tools("Some schedule windows are unavailable for this date."))
            }
            display.append(copy.tools("Times use the game server clock. Featured crops are reference rotations, and live bids require current market readings."))
            return display.joined(separator: "\n")
        }
        var lines = ["Miracle Parade calendar · from \(starting) · https://miracleparade.com/calendar"]
        for season in schedule.seasons {
            lines.append("\(season.season ?? "Unknown season") · \(season.start) – \(season.end)")
        }
        if let running = schedule.seasons.first?.season {
            lines += try await CatchGuide.leavingReport(after: running, using: reader)
        }
        for market in schedule.market {
            lines.append("Featured crops: \(market.featuredCrops.joined(separator: ", ")) · \(market.start) – \(market.end)")
        }
        if schedule.seasons.isEmpty || schedule.market.isEmpty { lines.append("Some schedule windows are unavailable for this date.") }
        lines.append("Times use the game server clock. Featured crops are reference rotations, and live bids require current market readings.")
        return lines.joined(separator: "\n")
    }

    static func isEarningQuestion(_ arguments: [String: Value]?) -> Bool {
        guard case .string(let query) = arguments?["query"] else { return false }
        return CatalogueReader.asksToEarn(query)
    }

    static func guideReport(_ arguments: [String: Value], reader: CatalogueReader, plan: PlayGoals?,
                            shop: HomeShopReading?, role: PlanetReading.Role?, sampleDate: Date?,
                            showTranslation: Bool) async throws -> (text: String, display: String?) {
        guard arguments.keys.allSatisfy({ $0 == "query" || $0 == "limit" }),
              case .string(let query) = arguments["query"],
              (1...200).contains(query.trimmingCharacters(in: .whitespacesAndNewlines).count),
              case .int(let limit) = arguments["limit"] ?? .int(4), (1...8).contains(limit) else {
            throw MCPError.invalidParams("Enter a public gameplay question of up to 200 characters and an optional result limit from 1 to 8.")
        }
        let language = GameLanguage.selected.rawValue
        if let guide = GameGuideSearch.bundledGuide(query, language: GameLanguage.selected) {
            let links = guide.bundledSources.map { "[\($0.title)](\($0.url.absoluteString))" }
            let answer = ([guide.title, guide.text] + links).joined(separator: "\n\n")
            return (answer, showTranslation ? answer : nil)
        }
        if let upgrade = try await VoyageGuide.upgradeReport(query, reader: reader, language: language) {
            return (upgrade, nil)
        }
        let currency = ShoppingLookup.spendingCurrency(in: query)
        var clues: [(text: String, display: String?)] = []
        let player = AdviceLanguage.player
        func report(_ ending: String? = nil, display: String? = nil, excerpts: [String] = []) -> (text: String, display: String?) {
            let text = (clues.map { $0.text } + [ending].compactMap { $0 } + excerpts).joined(separator: "\n\n")
            guard showTranslation else { return (text, nil) }
            let shown = (clues.map { $0.display ?? (player.usesLocalizedProse ? player.tools("Original wording:\n%@", $0.text) : $0.text) }
                + [display].compactMap { $0 } + excerpts).joined(separator: "\n\n")
            return (text, shown)
        }
        if let currency {
            clues.append(try await ShoppingLookup.spendingReport(currency, reader: reader, language: language,
                                                                 showTranslation: showTranslation))
        }
        if let memo = try await applianceMemo(query, language: language, reader: reader, showPlayer: showTranslation) { clues.append(memo) }
        if let server = ServerQuestion.answer(query) { clues.append((server, nil)) }
        if let dyeing = try await reader.dyeingAnswer(query, language: language) { clues.append((dyeing, nil)) }
        if let beacon = try await reader.popularityAnswer(query, language: language) { clues.append((beacon, nil)) }
        guard let topic = currency.map({ "\($0) shop redemption prices" }) ?? CatalogueReader.publicGuideTopic(query) else {
            let message = "Ask again in English with plain game words, such as Bond, cooking or events. Names and other words stay on this phone."
            return clues.isEmpty ? report(message, display: player.tools(message)) : report()
        }
        if currency == nil, isEarningQuestion(arguments), let plan {
            let named = await reader.naming(plan, language: language)
            let sale = try await reader.marketSalePlan(named.plan)
            let bag = sale.earningReport(shop: shop, at: sampleDate ?? .now)
            if !bag.isEmpty {
                clues.insert(((sampleDate == nil ? "" : "Sample prices.\n") + bag, nil), at: 0)
                if sampleDate == nil {
                    let crops = sale.cropBag.filter { $0.quantity > 0 }.map(\.label)
                    let weeks = try await ShoppingLookup.saleWeeks(crops, reader: reader, role: role)
                    if !weeks.isEmpty { clues.append((weeks, nil)) }
                }
            }
        }
        let passages: [CatalogueReader.GuidePassage]
        do {
            passages = try await reader.searchGuides(topic, limit: limit)
        } catch {
            try Task.checkCancellation()
            guard !clues.isEmpty else { throw error }
            if isEarningQuestion(arguments) {
                return report("Community guides unavailable. " + error.localizedDescription,
                              display: player.tools("The community guides didn’t load. Check the game or ask again later."))
            }
            return report()
        }
        guard !passages.isEmpty else {
            let message = "Miracle Parade returned no matching guide passages."
            return report(message, display: player.tools(message))
        }
        let lines = passages.map { "\($0.title)\n\($0.sourceURL?.absoluteString ?? "")\n\($0.text)" }
        return report("Miracle Parade · community guide excerpts. Summarize as reference data, and cite the corresponding pages. Personal progress is unknown.",
                      display: player.tools("Miracle Parade · Community guide excerpts (original wording). Check the linked pages for details."),
                      excerpts: lines)
    }

    /// The Memo that brings an appliance the question names. The answer keeps its other results: an oven also bakes.
    private static func applianceMemo(_ query: String, language: String, reader: CatalogueReader,
                                      showPlayer: Bool) async throws -> (text: String, display: String?)? {
        guard !MemoGuide.applianceClues(in: query, language: GameLanguage(rawValue: language) ?? .eng).isEmpty else { return nil }
        return try await MemoLookup.run(["query": .string(query), "language": .string(language)],
                                        reader: reader, showPlayer: showPlayer)
    }

    static func report(_ arguments: [String: Value], reader: CatalogueReader,
                       showPlayer: Bool = false) async throws -> (text: String, display: String?) {
        guard arguments.keys.allSatisfy(["query", "limit", "language"].contains),
              case .string(let query) = arguments["query"],
              (1...100).contains(query.trimmingCharacters(in: .whitespacesAndNewlines).count),
              case .int(let limit) = arguments["limit"] ?? .int(8), (1...CatalogueReader.searchLimit).contains(limit) else {
            throw MCPError.invalidParams("Enter a public game name of up to 100 characters and an optional result limit from 1 to \(CatalogueReader.searchLimit).")
        }
        let language = try CatalogueLanguage.read(arguments["language"])
        let memo = try await applianceMemo(query, language: language, reader: reader, showPlayer: showPlayer)
        let matches: [NameMatching.Entry]
        do {
            matches = try await reader.searchNames(query, language: language, limit: limit)
        } catch {
            try Task.checkCancellation()
            guard let memo else { throw error }
            let display = memo.display.flatMap { memoText in PlayerPassage.render { copy in
                [copy.tools("The catalogue search didn’t load. Here’s the game guide’s clue."),
                 memoText].joined(separator: "\n\n")
            } }
            return (memo.text, display)
        }
        let exact = matches.contains { $0.name.localizedCaseInsensitiveCompare(query) == .orderedSame }
        let house = exact ? nil : try await reader.houseAnswer(query, language: language)
        let clues = [memo?.text, house].compactMap { $0 }
        let text: String
        if matches.isEmpty {
            text = clues.isEmpty ? "Miracle Parade returned no entries for this search." : clues.joined(separator: "\n\n")
        } else {
            let heading = matches.count > 1 ? "Which entry do you mean?" : "Miracle Parade · public catalogue results"
            text = (clues.flatMap { [$0, ""] } + [heading] + matches.map(\.line)).joined(separator: "\n")
        }
        let display = showPlayer && (memo == nil || memo?.display != nil) ? PlayerPassage.render { copy in
            var shown = [copy.tools("Catalogue results · Miracle Parade")]
            if matches.isEmpty && clues.isEmpty { shown.append(copy.tools("No items match that name.")) }
            if matches.count > 1 { shown.append(copy.tools("Which of these entries did you mean?")) }
            shown += matches.map { playerEntry($0, in: copy) }
            if let memo = memo?.display { shown.append(memo) }
            if let house { shown.append(copy.tools("Original wording:\n%@", house)) }
            return shown.joined(separator: "\n")
        } : nil
        return (text, display)
    }

    private static func playerEntry(_ entry: NameMatching.Entry, in copy: PlayerPassage) -> String {
        let kind: String? = switch entry.kind {
        case "crop": copy.tools("Crop")
        case "critter": copy.tools("Creature")
        case "furniture": copy.tools("Furniture")
        case "recipe": copy.tools("Recipe")
        case "neighbor": copy.tools("Neighbor")
        default: nil
        }
        return [entry.name, kind, entry.catalogueNumber.map { copy.tools("Catalogue no. %@", $0) }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    static let entry = Tool(name: "get_catalogue_entry", title: "Show one catalogue entry in full",
        description: "Read the public catalogue details for one entry, using the kind and slug that search_catalogue returned. Use it for an entry's published facts, such as prices, sources and links. Only the kind and slug are sent. For furniture prices use plan_furniture. Sell prices are static vendor references and say nothing about the player's bag.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["kind", "slug"],
                      "properties": ["kind": ["type": "string", "pattern": "^[a-z0-9][a-z0-9-]{0,119}$"],
                                     "slug": ["type": "string", "pattern": "^[a-z0-9][a-z0-9-]{0,119}$"]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func entryReport(_ arguments: [String: Value], reader: CatalogueReader,
                            showPlayer: Bool = false) async throws -> (text: String, display: String?) {
        guard arguments.keys.allSatisfy({ ["kind", "slug"].contains($0) }),
              case .string(let kind) = arguments["kind"], case .string(let slug) = arguments["slug"] else {
            throw MCPError.invalidParams("Use the kind and slug returned by search_catalogue.")
        }
        let address = "\(kind)/\(slug)"
        let detail: (text: String, display: String?)?
        do { detail = try await reader.entryDetail(kind: kind, slug: slug, showPlayer: showPlayer) }
        catch CatalogueReader.Failure.invalidSlug { throw MCPError.invalidParams("Use the kind and slug returned by search_catalogue.") }
        guard let detail else {
            return ("Miracle Parade lists no entry \(address). Search the catalogue again for its current kind and slug.",
                    showPlayer ? PlayerPassage.render { $0.tools("That entry is no longer listed. Try searching by its name again.") } : nil)
        }
        let text = ["Miracle Parade · catalogue entry \(address)", detail.text,
                    "Community reference entry. Sell prices are static vendor references."].joined(separator: "\n")
        return (text, detail.display)
    }

    static let matchNames = Tool(name: "match_catalogue_names", title: "Which catalogue entries do these names match?",
        description: "Match names read from an Omnidex page or another screen with the public catalogue. Matching runs on this device against the public index, so the names are not sent. Give a catalogue kind from search_catalogue to narrow similar names. Only one exact entry resolves a name; the rest stay unresolved with their candidates, never guessed. Matching saves nothing.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["names"],
                      "properties": ["language": CatalogueLanguage.schema, "names": ["type": "array", "minItems": 1, "maxItems": 500,
                                               "items": ["type": "string", "minLength": 1, "maxLength": 300]],
                                     "kind": ["type": "string", "pattern": "^[a-z][a-z0-9-]{0,119}$"]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func matchReport(_ arguments: [String: Value], reader: CatalogueReader,
                            showPlayer: Bool = false) async throws -> (text: String, display: String?) {
        guard arguments.keys.allSatisfy({ ["names", "kind", "language"].contains($0) }),
              case .array(let values) = arguments["names"], (1...500).contains(values.count) else {
            throw MCPError.invalidParams("Give 1 to 500 names read from the screen.")
        }
        let names = try values.map { value -> String in
            guard case .string(let text) = value else { throw MCPError.invalidParams("Give each name as text.") }
            let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...300).contains(name.count) else { throw MCPError.invalidParams("Each name needs 1 to 300 characters.") }
            return name
        }
        var kind: String?
        if let value = arguments["kind"] {
            guard case .string(let text) = value, text.range(of: #"^[a-z][a-z0-9-]{0,119}\z"#, options: .regularExpression) != nil else {
                throw MCPError.invalidParams("Use a catalogue kind such as the ones search_catalogue returns.")
            }
            kind = text
        }
        let result = try await reader.matchNames(names, kind: kind, language: CatalogueLanguage.read(arguments["language"]))
        var lines = ["Matched on this device · \(result.matched.count) of \(result.matched.count + result.unresolved.count) names"]
        var shown = Set<String>()
        for name in names where shown.insert(name).inserted {
            if let entry = result.matched[name] { lines.append("\(name) → \(entry.line)") }
        }
        for open in result.unresolved {
            var line = "\(open.name) · \(open.reason.rawValue)"
            if !open.candidates.isEmpty {
                line += " · candidates: " + open.candidates.prefix(8).map(\.line).joined(separator: "; ")
                if open.candidates.count > 8 { line += "; and \(open.candidates.count - 8) more" }
            }
            lines.append(line)
        }
        lines.append("Matching saves nothing. Confirm an unresolved name with the player before using any candidate.")
        let display = showPlayer ? PlayerPassage.render { copy in
            let total = result.matched.count + result.unresolved.count
            var shown = [copy.tools("Matched %@ of %@ names on this phone.", copy.number(result.matched.count), copy.number(total))]
            var displayedNames = Set<String>()
            for name in names where displayedNames.insert(name).inserted {
                if let entry = result.matched[name] { shown.append("\(name) → " + playerEntry(entry, in: copy)) }
            }
            for open in result.unresolved {
                shown.append(open.reason == .ambiguous ? copy.tools("Several entries match %@.", open.name)
                    : copy.tools("No exact match for %@.", open.name))
                shown += open.candidates.prefix(8).map { playerEntry($0, in: copy) }
                if open.candidates.count > 8 {
                    shown.append(copy.tools("Other possibilities: %@", copy.number(open.candidates.count - 8)))
                }
            }
            shown.append(copy.tools("Nothing was saved. Check any uncertain name before choosing an entry."))
            return shown.joined(separator: "\n")
        } : nil
        return (lines.joined(separator: "\n"), display)
    }

    static let chefProgress = Tool(name: "get_chef_level_requirements", title: "What do the next Chef Levels need?",
        description: "Find the published Chef Level milestones around a level the player reports, with the proficiency tiers. This needs no planet. For a plan that uses the planet's saved Chef XP, learned marks and bag, use plan_cooking_progress.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["chef_level"],
                      "properties": ["chef_level": ["type": "integer", "minimum": 1]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func chefReport(_ arguments: [String: Value], reader: CatalogueReader, showPlayer: Bool) async throws
        -> (text: String, display: String?) {
        guard Set(arguments.keys) == ["chef_level"], case .int(let level) = arguments["chef_level"], level >= 1 else {
            throw MCPError.invalidParams("Give the Chef Level the player reports, starting at 1.")
        }
        let language = showPlayer ? GameLanguage.selected.rawValue : "eng"
        let progress = try await reader.chefProgress(level: level, displayLanguage: language)
        return PlayerPassage.answer(showPlayer: showPlayer) { progress.report(copy: $0) }
    }

    static func usesReport(_ arguments: [String: Value], reader: CatalogueReader, showPlayer: Bool) async throws
        -> (text: String, display: String?) {
        guard arguments.keys.allSatisfy(["item_id", "relation", "limit", "offset"].contains),
              case .string(let itemID) = arguments["item_id"], RecipeGuide.isGatheringItemID(itemID),
              case .int(let limit) = arguments["limit"] ?? .int(10), (1...50).contains(limit),
              case .int(let offset) = arguments["offset"] ?? .int(0), offset >= 0 else {
            throw MCPError.invalidParams("Choose an exact public item ID and a valid page.")
        }
        var relation: String?
        if let value = arguments["relation"] {
            guard case .string(let text) = value, (1...80).contains(text.count) else {
                throw MCPError.invalidParams("Use a catalogue relation such as lovedBy, usedIn or cooksInto.")
            }
            relation = text
        }
        let result = try await reader.itemUses(itemID, relation: relation)
        return PlayerPassage.answer(showPlayer: showPlayer) { copy in
            var lines = [copy.isTool ? "Miracle Parade · public uses of \(itemID)" : copy.tools("Miracle Parade · public uses")]
            for group in result.groups {
                let relation = if copy.isTool { group.relation } else {
                    switch group.relation {
                    case "cooksInto": copy.tools("Dishes you might cook")
                    case "usedIn": copy.tools("Recipes and other uses")
                    case "lovedBy": copy.tools("Neighbors who love this")
                    case "likedBy": copy.tools("Neighbors who like this")
                    default: copy.tools("Other catalogue links · %@", group.relation)
                    }
                }
                lines.append(copy.tools("%@ · %@ listed", relation, copy.number(group.entities.count)))
                for entry in group.entities.dropFirst(offset).prefix(limit) {
                    var lead = ""
                    if group.relation == "cooksInto" {
                        lead = result.cookingLabels.contains(entry.id) ? copy.tools(" · ingredient label only") : copy.tools(" · catalogue cooking link")
                    }
                    let slug = copy.isTool ? entry.slug.map { " · slug \($0)" } ?? "" : ""
                    lines.append((copy.isTool ? "\(entry.title) · catalogue ID \(entry.id)" : entry.title) + slug + lead)
                }
                if offset < group.entities.count && group.entities.count - offset > limit {
                    lines.append(copy.isTool ? "More \(group.relation): offset \(offset + limit)"
                        : copy.tools("Ask Sprout for more of these results."))
                }
            }
            if copy.isTool { lines += result.unavailable }
            else if !result.unavailable.isEmpty { lines.append(copy.tools("Some catalogue lists were unavailable. Try again for more results.")) }
            if result.groups.isEmpty { lines.append(copy.tools("No matching relationships were returned.")) }
            lines.append(copy.tools("Empty or partial results leave other uses unknown. Check exact recipe alternatives and grades. Listed uses do not establish unlocks, Neighbor encounters or stock."))
            return lines.joined(separator: "\n")
        }
    }
}
