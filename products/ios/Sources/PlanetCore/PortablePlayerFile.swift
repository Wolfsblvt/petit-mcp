import Foundation
import CryptoKit

/// A preview of the records this device can carry through the shared player format.
/// Files with other player data remain useful as backups in their original runtime.
public struct PortablePlayerPreview: Sendable {
    public let plan: PlayPlanRestore
    public let added: [String]
    public let skipped: [String]
}

public struct PortablePlayerExport: Sendable {
    public let data: Data
    public let included: [String]
    public let omitted: [String]
}

public enum PortablePlayerError: LocalizedError {
    case invalidFile, invalidExportDate, missingPlanet

    public var errorDescription: String? {
        switch self {
        case .invalidFile: "Choose a valid Petit player export (versions 1–34)."
        case .invalidExportDate: "The player file has an invalid export date. Keep the original file and check its format."
        case .missingPlanet: "Open the play plan for the exact planet you want to transfer."
        }
    }
}

extension PlayGoalJournal {
    public func previewPortablePlayer(from url: URL, in scope: PlayGoalScope,
                                      catalogue: RecipeGuide? = nil, memories: MemoryBook = .device) async throws -> PortablePlayerPreview {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try await previewPortablePlayer(Data(contentsOf: url), in: scope, catalogue: catalogue, memories: memories)
    }

    /// Merge representable records into a copy. Nothing reaches the journal until restore is confirmed.
    public func previewPortablePlayer(_ data: Data, in scope: PlayGoalScope,
                                      catalogue: RecipeGuide? = nil, memories: MemoryBook = .device) async throws -> PortablePlayerPreview {
        guard let role = scope.role, PortablePlayerPacket.role(role) else { throw PortablePlayerError.missingPlanet }
        let current = try read(scope)
        let packet = try PortablePlayerPacket(data, existingGoals: current.goals, scope: "\(role.server)/\(role.uid)")
        var merged = current
        var book = current.recipeBookEntries
        var donations = current.museumDonations
        var ingredients = current.ingredientBag
        var notes = current.collectionNotes
        var visits = current.visits
        var gifts = current.giftReports
        var cooking = current.cookingReports
        var chats = current.neighborChats
        var snowfall = current.snowfallReports
        var bonds = current.bondReports
        var cropFields = current.cropFields
        var goals = current.goals
        var added: [String] = []
        var skipped = packet.unmapped
        let reports = packet.rows("told_planets").compactMap { $0 as? [String: Any] }.filter {
            $0["uid"] as? String == role.uid && $0["server"] as? String == role.server && $0["galaxy"] != nil
        }
        if !reports.isEmpty {
            if reports.count == 1, let name = reports[0]["galaxy"] as? String, let stamp = reports[0]["told_at"] as? String,
               let date = PlanetReading.instant(stamp), MoveInGalaxy(name: name, observedAt: date).valid {
                if let existing = current.moveInGalaxy {
                    if existing.name != name { skipped.append("Galaxy · Keep your saved \(existing.name). The file says \(name).") }
                } else {
                    merged.moveInGalaxy = MoveInGalaxy(name: name, observedAt: date)
                    added.append("Galaxy · " + name)
                }
            } else {
                skipped.append("Galaxy · Check the name and date in the source file.")
            }
        }
        let pagePreview = packet.pages.isEmpty ? nil : try await memories.previewPortablePages(packet.pages, in: scope)
        let conflicts = Set(pagePreview?.conflicts.map(\.id) ?? [])
        for page in pagePreview?.additions ?? [] {
            added.append("Journal page · \(page.title) · \(page.pictures.count) originals")
        }
        for page in pagePreview?.moved ?? [] {
            skipped.append("Journal page · \(page.title): you moved it to another book here. That copy stays as it is.")
        }
        for goal in packet.goals {
            if goals.contains(goal) { continue }
            if !conflicts.isDisjoint(with: goal.linkedPageIDs) {
                skipped.append("Goal · \(goal.title): a linked page already has a different or private copy here.")
                continue
            }
            if let old = goals.first(where: { $0.portableID == goal.portableID || $0.id == goal.id }) {
                if old != goal {
                    skipped.append("Goal · \(goal.title): a different version is already saved. The imported goal stays in the source file.")
                }
            } else {
                goals.append(goal)
                added.append("Goal · \(goal.title)" + (goal.decoratingLook == nil ? "" : " · decorating look")
                             + (goal.portableFinishedAt.map { " · finished \($0)" } ?? ""))
            }
        }
        var counts = current.omnidexCounts
        for row in packet.rows("omnidex_counts") {
            let item = try PortablePlayerPacket.decode(PortableOmnidexCount.self, row)
            guard item.uid == role.uid, item.server == role.server else {
                skipped.append("Omnidex · \(item.track): belongs to another planet.")
                continue
            }
            guard let date = PlanetReading.instant(item.observedAt) else { throw PortablePlayerError.invalidFile }
            let count = OmnidexCount(track: item.track, collected: item.collected, total: item.total, observedAt: date)
            guard count.valid else { throw PortablePlayerError.invalidFile }
            if let prior = counts.first(where: { $0.track == item.track }) {
                if prior != count { skipped.append("Omnidex · \(item.track): kept the existing report.") }
                continue
            }
            counts.append(count)
            added.append(count.line)
        }
        merged.savedOmnidexCounts = counts.isEmpty ? nil : counts
        let selectedCounts = packet.rows("ingredient_counts").compactMap { try? PortablePlayerPacket.decode(PortableIngredient.self, $0) }
            .filter { $0.uid == role.uid && $0.server == role.server }
        let countIDs = Set(selectedCounts.map { PortablePlayerPacket.nameKey($0.itemID) })
        func addGift(_ gift: ReportedGift) {
            if let prior = gifts.first(where: { $0.key == gift.key }) {
                if prior != gift { skipped.append("Gift · \(gift.name) · \(gift.timing.description): a different report is already saved.") }
            } else {
                gifts.append(gift)
                added.append("Gift · " + gift.report)
            }
        }
        for (index, row) in packet.rows("neighbor_visits").enumerated() {
            guard let entry = try? PortablePlayerPacket.decode(PortableVisit.self, row),
                  PortablePlayerPacket.keys(row, required: ["uid", "server", "name", "visited_at"], optional: ["gift", "note"]),
                  entry.uid == role.uid, entry.server == role.server, PortablePlayerPacket.name(entry.name),
                  let date = PlanetReading.instant(entry.visitedAt) else {
                skipped.append("Visit row \(index + 1): invalid data or another planet.")
                continue
            }
            if let label = entry.gift {
                let report = ReportedGift(name: entry.name, gift: label, timing: .instant(date), note: entry.note ?? "")
                if report.valid { addGift(report) }
                else { skipped.append("Visit row \(index + 1): invalid gift or note.") }
                continue
            }
            guard let note = ReportedVisit.normalizedNote(entry.note ?? "") else {
                skipped.append("Visit row \(index + 1): the visit note is longer than \(ReportedVisit.noteLimit) characters.")
                continue
            }
            let visit = ReportedVisit(name: entry.name, reportedAt: date, note: note)
            if visits.contains(visit) { continue }
            if let prior = visits.first(where: { ReportedVisit.nameKey($0.name) == ReportedVisit.nameKey(entry.name) && $0.reportedAt == date }) {
                let difference = prior.name == visit.name ? "note" : "name"
                skipped.append("Visit · \(entry.name): a different \(difference) is saved for that instant.")
                continue
            }
            visits.append(visit)
            added.append("Visit · \(entry.name) · \(date.formatted())")
        }
        for (index, row) in packet.rows("neighbor_gift_days").enumerated() {
            guard let entry = try? PortablePlayerPacket.decode(PortableDayGift.self, row),
                  PortablePlayerPacket.keys(row, required: ["uid", "server", "name", "gifted_on", "time_zone", "gift", "source", "note"]),
                  entry.uid == role.uid, entry.server == role.server else {
                skipped.append("Gift day row \(index + 1): invalid data or another planet.")
                continue
            }
            let report = ReportedGift(name: entry.name, gift: entry.gift, timing: .day(date: entry.day, timeZone: entry.timeZone),
                                      source: entry.source, note: entry.note)
            if report.valid { addGift(report) }
            else { skipped.append("Gift day row \(index + 1): invalid gift, date, time zone or note.") }
        }
        for (index, row) in packet.rows("cooking_reports").enumerated() {
            guard var object = row as? [String: Any],
                  object.removeValue(forKey: "uid") as? String == role.uid,
                  object.removeValue(forKey: "server") as? String == role.server,
                  let report = try? CookingReport.decodeReport(object), report.valid else {
                skipped.append("Cooking report row \(index + 1): invalid data or another planet.")
                continue
            }
            if let prior = cooking.first(where: { $0.reportID == report.reportID }) {
                if prior != report { skipped.append("Cooking · \(report.reportID): a different report is already saved.") }
            } else {
                cooking.append(report)
                added.append("Cooking · \(report.reportID) · \(report.observedAt)")
            }
        }
        for (index, row) in packet.rows("neighbor_reports").enumerated() {
            guard PortablePlayerPacket.keys(row, required: ["uid", "server", "report_id", "report"], optional: []),
                  let entry = try? PortablePlayerPacket.decode(PortableNeighborReport.self, row),
                  entry.uid == role.uid, entry.server == role.server,
                  let payload = (row as? [String: Any])?["report"] else {
                skipped.append("Neighbor report row \(index + 1): invalid data or another planet.")
                continue
            }
            switch entry.type {
            case "chat":
                guard PortablePlayerPacket.keys(payload, required: ["type", "name", "source"],
                                                optional: ["chatted_at", "chatted_on", "time_zone"]),
                      let draft = try? PortablePlayerPacket.decode(PortableNeighborChat.self, payload),
                      let report = draft.report(id: entry.id), report.valid else {
                    skipped.append("Neighbor chat row \(index + 1): invalid source or time.")
                    continue
                }
                if let old = chats.first(where: { $0.id == entry.id }) {
                    if old != report { skipped.append("Neighbor chat · \(report.name): a different report is already saved.") }
                } else {
                    chats.append(report)
                    added.append("Neighbor chat · \(report.summary)")
                }
            case "request":
                guard PortablePlayerPacket.keys(payload, required: ["type", "neighbor", "objective", "kind", "status", "source"],
                                                optional: ["title", "observed_at"]),
                      let report = try? PortablePlayerPacket.decode(NeighborRequest.self, payload), report.valid else {
                    skipped.append("Neighbor request row \(index + 1): invalid objective, status or source.")
                    continue
                }
                if let old = goals.first(where: { $0.id == entry.id }) {
                    if old.neighborRequest != report {
                        skipped.append("Neighbor request · \(report.goalTitle): a different goal or report is already saved.")
                    }
                } else {
                    goals.append(PlayGoal(request: report, id: entry.id))
                    added.append("Neighbor request · \(report.goalTitle)")
                }
            case "bond":
                guard var evidence = payload as? [String: Any],
                      PortablePlayerPacket.keys(evidence, required: ["type", "neighbor", "source", "observed_at", "bond_level"],
                                                optional: []) else {
                    skipped.append("Bond report row \(index + 1): invalid fields.")
                    continue
                }
                evidence["report_id"] = entry.id.uuidString
                guard let report = try? PortablePlayerPacket.decode(NeighborBondReport.self, evidence), report.valid else {
                    skipped.append("Bond report row \(index + 1): invalid level, source or observation time.")
                    continue
                }
                if let old = bonds.first(where: { $0.id == entry.id }) {
                    if old != report { skipped.append("Bond · \(report.neighbor): a different report is already saved.") }
                } else {
                    bonds.append(report)
                    added.append("Bond \(report.bondLevel) · \(report.neighbor) · \(report.observedAt)")
                }
            case "snowfall":
                let required: Set<String> = ["type", "neighbor", "source"]
                guard var evidence = payload as? [String: Any],
                      PortablePlayerPacket.keys(evidence, required: required,
                                                optional: SnowfallReport.fields.subtracting(required.union(["report_id"]))) else {
                    skipped.append("Snowfall report row \(index + 1): invalid fields.")
                    continue
                }
                evidence["report_id"] = entry.id.uuidString
                guard let report = try? PortablePlayerPacket.decode(SnowfallReport.self, evidence), report.valid else {
                    skipped.append("Snowfall report row \(index + 1): invalid source, progress or observation time.")
                    continue
                }
                if let old = snowfall.first(where: { $0.id == entry.id }) {
                    if old != report { skipped.append("Snowfall · \(report.neighbor): a different report is already saved.") }
                } else {
                    snowfall.append(report)
                    added.append("Snowfall · \(report.neighbor) · \(report.provenance)")
                }
            default:
                skipped.append("Neighbor report row \(index + 1): unknown report type.")
            }
        }
        // Local catalogue-backed packing names can distinguish a named gift without sending the player's bag to a provider.
        var knownNames: [String: Set<String>] = [:]
        var catalogueResolvedIDs = Set<String>()
        for stack in current.ingredientBag {
            if let name = stack.name, name != stack.itemID { knownNames[stack.itemID, default: []].insert(PortablePlayerPacket.nameKey(name)) }
        }
        for item in current.goals.flatMap(\.packingItems) where !item.name.isEmpty && item.name != item.id {
            knownNames[item.id, default: []].insert(PortablePlayerPacket.nameKey(item.name))
        }
        let unresolvedLaterGift = gifts.contains { report in
            let label = PortablePlayerPacket.nameKey(report.gift)
            guard !countIDs.contains(label), !RecipeGuide.isGatheringItemID(label) else { return false }
            return selectedCounts.contains { count in
                count.quantity > 0 &&
                PlanetReading.instant(count.observedAt).map { report.timing.mayFollow($0) } == true
            }
        }
        if unresolvedLaterGift, let catalogue {
            // Read the public forage list without sending any player's counts or gift labels.
            if let publicNames = try? await catalogue.cookingIngredients() {
                for item in publicNames {
                    catalogueResolvedIDs.insert(item.id)
                    knownNames[item.id, default: []].formUnion(item.possibleGiftNames.map(PortablePlayerPacket.nameKey))
                }
            }
            try Task.checkCancellation()
        }

        for (index, row) in packet.rows("recipe_book_entries").enumerated() {
            guard let entry = try? PortablePlayerPacket.decode(RecipeBookEntry.self, row),
                  PortablePlayerPacket.keys(row, required: ["uid", "server", "recipe_id", "name", "mark", "observed_at"]),
                  entry.valid(for: role), PortablePlayerPacket.name(entry.name) else {
                skipped.append("Recipe book row \(index + 1): invalid or belongs to another planet.")
                continue
            }
            if let old = book.first(where: { $0.recipeID == entry.recipeID }) {
                if old == entry { continue }
                // Restore can carry historical future-dated rows. It must not turn them into new observations.
                if old.instant == entry.instant && old.mark == entry.mark && old.name == entry.name { continue }
                skipped.append("Recipe book · \(entry.name): a different observation is already saved. Both files keep their evidence.")
                continue
            }
            book.append(entry)
            added.append("Recipe book · \(entry.name) · \(entry.mark.rawValue)")
        }
        for (index, row) in packet.rows("museum_donations").enumerated() {
            guard let entry = try? PortablePlayerPacket.decode(MuseumDonation.self, row),
                  PortablePlayerPacket.keys(row, required: ["uid", "server", "creature_id", "name", "mark", "source", "observed_at"]),
                  entry.valid(for: role), PortablePlayerPacket.name(entry.name) else {
                skipped.append("Museum donation row \(index + 1): invalid or belongs to another planet.")
                continue
            }
            if let old = donations.first(where: { $0.id == entry.id }) {
                if old == entry || (old.instant == entry.instant && old.mark == entry.mark && old.name == entry.name && old.source == entry.source) { continue }
                skipped.append("Museum donation · \(entry.name): a different observation is already saved. Both files keep their evidence.")
                continue
            }
            donations.append(entry)
            added.append("Museum donation · " + entry.report)
        }
        let marketCrops = Self.portableMarketCrops(in: current)
        var dough = current.doughCounts
        let doughRows = packet.rows("ingredient_counts").filter {
            ($0 as? [String: Any])?["item_id"] as? String == PlayGoals.doughID
        } + packet.rows("dough_history")
        for row in doughRows {
            let entry = try PortablePlayerPacket.decode(PortableIngredient.self, row)
            guard entry.uid == role.uid, entry.server == role.server else {
                skipped.append("Dough · belongs to another planet.")
                continue
            }
            guard entry.itemID == PlayGoals.doughID, entry.quantity >= 0,
                  let date = PlanetReading.instant(entry.observedAt),
                  entry.source == nil || entry.source == "player_report" || entry.source == "screenshot" else {
                throw PortablePlayerError.invalidFile
            }
            if let old = dough.first(where: { $0.observedAt == date }) {
                if old.quantity != entry.quantity || (old.origin == nil) != (entry.source != "screenshot") {
                    skipped.append("Dough · kept the saved count from \(entry.observedAt).")
                }
                continue
            }
            dough.append(BagCrop(itemID: PlayGoals.doughID, name: "Dough", quantity: entry.quantity,
                                observedAt: date, origin: entry.source == "screenshot" ? .screenshot : nil))
            added.append("Dough · \(entry.quantity) from \(entry.observedAt)")
        }
        for (index, row) in packet.rows("ingredient_counts").enumerated() {
            guard let entry = try? PortablePlayerPacket.decode(PortableIngredient.self, row),
                  PortablePlayerPacket.keys(row, required: ["uid", "server", "item_id", "quantity", "observed_at"], optional: ["source"]),
                  entry.uid == role.uid, entry.server == role.server,
                  PortablePlayerPacket.itemID(entry.itemID), !entry.itemID.hasPrefix("personal."),
                  entry.quantity >= 0, let date = PlanetReading.instant(entry.observedAt),
                  entry.source == nil || entry.source == "player_report" || entry.source == "screenshot" else {
                skipped.append("Ingredient row \(index + 1): invalid, unsupported ID/source or another planet.")
                continue
            }
            let origin: BagCrop.Origin? = entry.source == "screenshot" ? .screenshot : nil
            if entry.itemID == PlayGoals.doughID { continue }
            if entry.quantity > 0 {
                let id = PortablePlayerPacket.nameKey(entry.itemID)
                let names = knownNames[entry.itemID] ?? []
                if let gift = gifts.first(where: { report in
                    guard report.timing.mayFollow(date) else { return false }
                    let label = PortablePlayerPacket.nameKey(report.gift)
                    return label == id || names.contains(label) ||
                        (!catalogueResolvedIDs.contains(entry.itemID) && !countIDs.contains(label) && !RecipeGuide.isGatheringItemID(label))
                }) {
                    let local = ingredients.contains { stack in
                        stack.itemID == entry.itemID && gift.timing.mayFollow(stack.observedAt)
                    } ? " Recount the existing count on this device too. It stays as recorded." : ""
                    skipped.append("Bag · \(entry.itemID): recount before using the count from \(entry.observedAt). A gift of \(gift.gift) reported for \(gift.timing.description) may have used this stack." + local)
                    continue
                }
            }
            let marketCrop = marketCrops[entry.itemID]
            let marketCountToKeep = marketCrop.flatMap { $0.observedAt >= date ? $0 : nil }
            let ingredient = ingredients.first { $0.itemID == entry.itemID }
            if let old = ingredient ?? marketCountToKeep {
                // Both native screenshot origins use the same source value in the portable file.
                let sameSource = (old.origin == nil) == (origin == nil)
                if old.quantity == entry.quantity && old.observedAt == date && sameSource { continue }
                let label = marketCrop?.name.map { "\($0) [\(entry.itemID)]" } ?? entry.itemID
                let savedIn = ingredient == nil ? "market bag" : "ingredient bag"
                let savedDate = PlanetReading.exportTimestamp(old.observedAt)
                let incomingSource = origin == nil ? "player count" : "screenshot"
                skipped.append("Bag · \(label). Kept \(old.quantity) from \(savedDate) (\(old.sourceLabel)) in the \(savedIn). The file has \(entry.quantity) from \(entry.observedAt) (\(incomingSource)).")
                continue
            }
            var stack = BagCrop(itemID: entry.itemID, name: nil, quantity: entry.quantity, observedAt: date)
            stack.origin = origin
            ingredients.append(stack)
            added.append("Ingredient · \(entry.itemID) × \(entry.quantity)")
        }
        for (index, row) in packet.rows("collection_entries").enumerated() {
            guard let entry = try? PortablePlayerPacket.decode(PortableCollection.self, row),
                  PortablePlayerPacket.keys(row, required: ["uid", "server", "entry_id", "name", "state", "observed_at"], optional: ["category", "note"]),
                  entry.uid == role.uid, entry.server == role.server, PortablePlayerPacket.itemID(entry.entryID),
                  let category = entry.category, PortablePlayerPacket.name(entry.name),
                  PortablePlayerPacket.note(entry.note ?? ""), let date = PlanetReading.instant(entry.observedAt) else {
                skipped.append("Collection row \(index + 1): invalid, uncategorized or another planet.")
                continue
            }
            let note = CollectionNote(category: category, name: entry.name, state: entry.state,
                                      note: entry.note ?? "", reportedAt: date, portableEntryID: entry.entryID)
            if let old = notes.first(where: { $0.id == note.id || $0.portableEntryID == entry.entryID }) {
                if old == note { continue }
                skipped.append("Collection · \(entry.name): a different note or identity is already saved.")
                continue
            }
            notes.append(note)
            added.append("Collection · \(entry.name) · \(entry.state.rawValue)")
            if category == .dishes, entry.entryID.hasPrefix("recipe.") == false {
                skipped.append("Collection · \(entry.name): the note is included, but exact recipe planning needs a unique catalogue match.")
            }
        }
        for (index, row) in packet.rows("crop_field_reports").enumerated() {
            guard var object = row as? [String: Any],
                  object.removeValue(forKey: "uid") as? String == role.uid,
                  object.removeValue(forKey: "server") as? String == role.server,
                  PortablePlayerPacket.keys(object, required: CropFieldReport.Saved.fields),
                  let report = try? PortablePlayerPacket.decode(CropFieldReport.Saved.self, object),
                  PortablePlayerPacket.cropField(report) else {
                skipped.append("Crown bed row \(index + 1): invalid data or another planet.")
                continue
            }
            if let old = cropFields.first(where: { $0.id == report.id }) {
                if old != report { skipped.append("Crown bed · \(report.name): a different report is already saved.") }
            } else {
                cropFields.append(report)
                added.append("Crown bed · \(report.name) · \(report.provenance)")
            }
        }
        merged.setPortableRecords(book: book, collection: notes, ingredients: ingredients, visits: visits,
                                  donations: donations, gifts: gifts, cooking: cooking, chats: chats, snowfall: snowfall, bonds: bonds,
                                  cropFields: cropFields, goals: goals)
        if !dough.isEmpty { merged.replaceDoughCounts(dough) }
        let plan = PlayPlanRestore(scope: scope, current: current, incoming: merged, exportedAt: packet.exportedAt,
                                   journalPages: pagePreview, memories: memories)
        return PortablePlayerPreview(plan: plan, added: added, skipped: skipped)
    }

    /// The versioned shapes are accepted by the Python restore command. This partial export
    /// leaves the original native plan, pictures and readings in their existing stores.
    public func exportPortablePlayer(in scope: PlayGoalScope, at date: Date = .now,
                                    dishGuide: DishGuide? = nil, memories: MemoryBook = .device) async throws -> PortablePlayerExport {
        guard let role = scope.role, PortablePlayerPacket.role(role) else { throw PortablePlayerError.missingPlanet }
        let plan = try read(scope)
        let copy = AdviceLanguage.player
        var included: [String] = []
        var omitted = ["Goals without a decorating look, finish date or linked journal page stay in the app. So do your preferences, price watches, task boards, market and planet readings, and every other journal page with its original pictures. Use the app’s own backups to keep them.",
                       "Journal changes you took back aren’t listed in this file."]
        var book: [[String: Any]] = []
        for row in plan.recipeBookEntries {
            guard row.valid(for: role), PortablePlayerPacket.name(row.name) else {
                omitted.append("Recipe book · \(row.name): left out. Its mark doesn’t fit the file.")
                continue
            }
            let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(row))
            guard let object = encoded as? [String: Any] else { throw PortablePlayerError.invalidFile }
            book.append(object)
        }
        var counts: [String: (stack: BagCrop, marketLabel: String?)] = Dictionary(uniqueKeysWithValues:
            plan.ingredientBag.map { ($0.itemID, ($0, nil)) })
        let marketCrops = Self.portableMarketCrops(in: plan)
        for (id, crop) in marketCrops {
            let ingredient = RecipeIngredient(id: id, name: crop.label)
            let latest = plan.count(for: ingredient, marketID: crop.itemID) ?? crop
            counts[id] = (latest, crop.label)
        }
        var ingredients: [[String: Any]] = []
        for (id, count) in counts.sorted(by: { $0.key < $1.key }) {
            let stack = count.stack
            let label = count.marketLabel ?? stack.label
            guard !stack.isPersonalItem, PortablePlayerPacket.itemID(id), stack.quantity >= 0 else {
                omitted.append("Bag · \(stack.label): left out. The file has no place for your own label or this count.")
                continue
            }
            if id != PlayGoals.doughID && plan.needsRecount(stack, ingredientID: id, ingredientName: count.marketLabel) {
                omitted.append("Bag · \(label): left out until you recount it. A recipe or gift may have used some since you counted. This app keeps your count.")
                continue
            }
            if stack.name != nil || stack.iconSample != nil || stack.origin == .automaticScreenshot {
                omitted.append("Bag · \(stack.label): your label or icon stays in this app.")
            }
            ingredients.append(["uid": role.uid, "server": role.server, "item_id": id,
                                "quantity": stack.quantity, "observed_at": PlanetReading.exportTimestamp(stack.observedAt),
                                "source": stack.origin == nil ? "player_report" : "screenshot"])
        }
        let nativeOnlyCrops = plan.cropBag.count - marketCrops.count
        if nativeOnlyCrops > 0 {
            omitted.append(copy.coreCount("%1$lld crop stacks stay in this app. Their names match no single crop in the item list.", nativeOnlyCrops))
        }
        if !marketCrops.isEmpty { omitted.append("Crop grades stay in this app.") }
        var collection: [[String: Any]] = []
        let claimed = Set(plan.collectionNotes.compactMap(\.portableEntryID))
        let associations = plan.collectionNotes.compactMap { note -> (String, String)? in
            guard note.category == .dishes, note.portableEntryID == nil,
                  let id = dishGuide?.recipeBookMatches([note.name]).first?.id, !claimed.contains(id) else { return nil }
            return (note.id, id)
        }
        let byRecipe = Dictionary(grouping: associations, by: { $0.1 })
        let uniqueAssociations = Dictionary(uniqueKeysWithValues: associations.filter { byRecipe[$0.1]?.count == 1 })
        for note in plan.collectionNotes {
            let entryID = note.portableEntryID ?? uniqueAssociations[note.id] ?? PortablePlayerPacket.collectionID(note)
            if note.matchedID != nil {
                omitted.append("Collection · \(note.name): goes along under its first name. The item you matched it to later stays in this app.")
            }
            guard PortablePlayerPacket.name(note.name), PortablePlayerPacket.note(note.note),
                  PortablePlayerPacket.itemID(entryID) else {
                omitted.append("Collection · \(note.name): left out. Its name or note doesn’t fit the file.")
                continue
            }
            if note.screenshotCapturedAt != nil {
                omitted.append("Collection · \(note.name): goes along with the screenshot’s date. The day you noted it stays in this app.")
            }
            if note.category == .dishes && !entryID.hasPrefix("recipe.") {
                omitted.append("Collection · \(note.name): your note goes along. The desktop companion can’t tell which recipe it is, so it won’t plan with it.")
            }
            collection.append(["uid": role.uid, "server": role.server,
                               "entry_id": entryID,
                               "name": note.name, "state": note.state.rawValue, "category": note.category.rawValue,
                               "note": note.note, "observed_at": PlanetReading.exportTimestamp(note.screenshotCapturedAt ?? note.reportedAt)])
        }
        var visits: [[String: Any]] = []
        var giftDays: [[String: Any]] = []
        let timedGifts = Set(plan.giftReports.map(\.key))
        for visit in plan.visits {
            if visit.day != nil {
                omitted.append("Visit · \(visit.name) · \(visit.dateLabel): stays in this app. The file needs an exact time.")
                continue
            }
            guard PortablePlayerPacket.name(visit.name) else {
                omitted.append("Visit · \(visit.name): left out. The name doesn’t fit the file.")
                continue
            }
            let key = ReportedGift.Key(name: ReportedVisit.nameKey(visit.name), timing: .instant(visit.reportedAt))
            if timedGifts.contains(key) { continue }
            visits.append(["uid": role.uid, "server": role.server, "name": visit.name,
                           "visited_at": PlanetReading.exportTimestamp(visit.reportedAt), "gift": NSNull(), "note": visit.note ?? ""])
        }
        for gift in plan.giftReports {
            var row: [String: Any] = ["uid": role.uid, "server": role.server, "name": gift.name,
                                     "gift": gift.gift, "note": gift.note]
            switch gift.timing {
            case .instant(let date):
                row["visited_at"] = PlanetReading.exportTimestamp(date)
                visits.append(row)
                if gift.source == .screenshot { omitted.append("Gift · \(gift.name): goes along. That it came from a screenshot stays in this app.") }
            case .day(let day, let timeZone):
                row["gifted_on"] = day
                row["time_zone"] = timeZone
                row["source"] = gift.source.rawValue
                giftDays.append(row)
            }
        }
        var donations: [[String: Any]] = []
        for entry in plan.museumDonations {
            guard entry.valid(for: role), PortablePlayerPacket.name(entry.name) else {
                omitted.append("Museum donation · \(entry.name): left out. Its mark doesn’t fit the file.")
                continue
            }
            guard let row = try JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any] else {
                throw PortablePlayerError.invalidFile
            }
            donations.append(row)
        }
        var packet: [String: Any] = ["format": "petit-player-v21", "exported_at": PlanetReading.exportTimestamp(date),
            "observations": [], "markets": [:], "goals": [], "crop_watches": [], "ingredient_counts": ingredients,
            "collection_entries": collection, "play_preferences": [:], "home_price_history": [], "home_stock_history": [],
            "neighbor_visits": visits, "journal_pages": [], "saved_task_boards": [], "recipe_book_entries": book, "museum_donations": donations]
        func neighborRow(_ id: UUID, _ report: [String: Any]) -> [String: Any] {
            ["uid": role.uid, "server": role.server, "report_id": id.uuidString.lowercased(), "report": report]
        }
        let chatRows = plan.neighborChats.map { chat -> [String: Any] in
            var report: [String: Any] = ["type": "chat", "name": chat.name, "source": chat.source.rawValue]
            switch chat.timing {
            case .instant(let instant): report["chatted_at"] = PlanetReading.exportTimestamp(instant)
            case .day(let day, let zone):
                report["chatted_on"] = day
                report["time_zone"] = zone
            }
            return neighborRow(chat.id, report)
        }
        let requestRows = try plan.goals.compactMap { goal -> [String: Any]? in
            guard let request = goal.neighborRequest else { return nil }
            guard var report = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any] else {
                throw PortablePlayerError.invalidFile
            }
            report["type"] = "request"
            return neighborRow(goal.id, report)
        }
        let snowfallRows = try plan.snowfallReports.map { entry -> [String: Any] in
            guard var report = try JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any] else {
                throw PortablePlayerError.invalidFile
            }
            report.removeValue(forKey: "report_id")
            report["type"] = "snowfall"
            return neighborRow(entry.id, report)
        }
        let bondRows = try plan.bondReports.map { entry -> [String: Any] in
            guard var report = try JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any] else {
                throw PortablePlayerError.invalidFile
            }
            report.removeValue(forKey: "report_id")
            report["type"] = "bond"
            return neighborRow(entry.id, report)
        }
        let neighborRows = chatRows + requestRows + snowfallRows + bondRows
        let cropFieldRows = try plan.cropFields.sorted { $0.id.uuidString < $1.id.uuidString }.compactMap { entry -> [String: Any]? in
            guard PortablePlayerPacket.cropField(entry) else {
                omitted.append("Crown bed · \(entry.name): use Export this plan to Files to keep its original report.")
                return nil
            }
            guard var row = try JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any] else {
                throw PortablePlayerError.invalidFile
            }
            row["uid"] = role.uid
            row["server"] = role.server
            row["report_id"] = entry.id.uuidString.lowercased()
            return row
        }
        let pages = try await memories.portablePages(Set(plan.goals.flatMap(\.linkedPageIDs)), in: scope)
        var includedPages = Set<UUID>()
        let goalRows = try plan.goals.compactMap { goal -> [String: Any]? in
            let linked = goal.linkedPageIDs.filter { pages[$0] != nil }
            if linked.count < goal.linkedPageIDs.count {
                omitted.append("Goal · \(goal.title): some of its journal pages are missing here and can’t go along.")
            }
            guard !linked.isEmpty || goal.decoratingLook != nil || (goal.portableID != nil && goal.finishDate != nil)
            else { return nil }
            guard goal.validPortableDetails, PortablePlayerPacket.name(goal.title) else {
                omitted.append("Goal · \(goal.title): stays in this app. Its details don’t fit the file.")
                return nil
            }
            let id = goal.portableID ?? goal.id.uuidString.lowercased()
            var row: [String: Any] = ["id": id,
                                      "title": goal.title, "priority": goal.priority, "done": goal.completed,
                                      "minutes": goal.minutes as Any? ?? NSNull()]
            if goal.isPutAway { row["paused"] = true }
            if let note = goal.note, PortablePlayerPacket.note(note) { row["note"] = note }
            else if goal.note != nil { omitted.append("Goal · \(goal.title): its note stays in this app.") }
            if let bookmark = goal.bookmark, PortablePlayerPacket.note(bookmark.text) {
                row["bookmark"] = bookmark.text
                row["bookmarked_at"] = PlanetReading.exportTimestamp(bookmark.savedAt)
            } else if goal.bookmark != nil {
                omitted.append("Goal · \(goal.title): its bookmark stays in this app.")
            }
            if let look = goal.decoratingLook {
                row["look"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(look))
            }
            row["finished_at"] = goal.portableFinishedAt ?? goal.finishDate.map(PlanetReading.exportTimestamp)
            func reference(_ id: UUID) -> [String: String] {
                ["scope": "\(role.server)/\(role.uid)", "entry_id": id.uuidString.lowercased()]
            }
            if let original = goal.journalPageID, pages[original] != nil {
                row["journal_page"] = reference(original)
            }
            let supporting = goal.supportingJournalPageIDs.filter { pages[$0] != nil }
            if !supporting.isEmpty { row["supporting_journal_pages"] = supporting.map(reference) }
            includedPages.formUnion(linked)
            included.append("Goal · \(goal.title)")
            return row
        }
        if !giftDays.isEmpty || !plan.cookingReports.isEmpty || !neighborRows.isEmpty || !cropFieldRows.isEmpty || !goalRows.isEmpty {
            packet["format"] = giftDays.isEmpty ? "petit-player-v23" : "petit-player-v24"
            packet["journal_taken_back"] = [Any]()
            packet["cooking_reports"] = try plan.cookingReports.map { report -> [String: Any] in
                guard var row = try JSONSerialization.jsonObject(with: JSONEncoder().encode(report)) as? [String: Any]
                else { throw PortablePlayerError.invalidFile }
                row["uid"] = role.uid
                row["server"] = role.server
                return row
            }
            if !plan.cookingReports.isEmpty { included.append(copy.coreCount("%1$lld cooking reports", plan.cookingReports.count)) }
        }
        if !giftDays.isEmpty {
            packet["neighbor_gift_days"] = giftDays
            included.append(copy.coreCount("%1$lld date-only gift reports", giftDays.count))
        }
        if !neighborRows.isEmpty {
            packet["format"] = snowfallRows.isEmpty ? "petit-player-v25" : "petit-player-v26"
            packet["neighbor_gift_days"] = giftDays
            packet["neighbor_reports"] = neighborRows
            if !chatRows.isEmpty { included.append(copy.coreCount("%1$lld Neighbor chat reports", chatRows.count)) }
            if !requestRows.isEmpty { included.append(copy.coreCount("%1$lld Neighbor request reports", requestRows.count)) }
            if !snowfallRows.isEmpty { included.append(copy.coreCount("%1$lld Snowfall reports", snowfallRows.count)) }
        }
        if !cropFieldRows.isEmpty || !goalRows.isEmpty {
            packet["format"] = "petit-player-v27"
            packet["neighbor_gift_days"] = giftDays
            packet["neighbor_reports"] = neighborRows
            packet["crop_field_reports"] = cropFieldRows
            if !cropFieldRows.isEmpty { included.append(copy.coreCount("%1$lld Crown bed reports", cropFieldRows.count)) }
        }
        if !goalRows.isEmpty {
            packet["format"] = "petit-player-v29"
            packet["goals"] = goalRows
            packet["told_planets"] = [Any]()
        }
        if !includedPages.isEmpty {
            packet["format"] = "petit-player-v31"
            packet["journal_pages"] = try includedPages.sorted { $0.uuidString < $1.uuidString }.map { id in
                guard let data = pages[id] else { throw PortablePlayerError.invalidFile }
                return try JSONSerialization.jsonObject(with: data)
            }
            included.append(copy.coreCount("%1$lld linked journal pages with their original pictures", includedPages.count))
        }
        if !plan.omnidexCounts.isEmpty {
            packet["format"] = "petit-player-v32"
            for key in ["journal_taken_back", "cooking_reports", "neighbor_gift_days", "neighbor_reports", "crop_field_reports", "told_planets"] {
                if packet[key] == nil { packet[key] = [Any]() }
            }
            packet["omnidex_counts"] = plan.omnidexCounts.map { count -> [String: Any] in
                ["uid": role.uid, "server": role.server, "track": count.track, "collected": count.collected,
                 "total": count.total, "observed_at": PlanetReading.exportTimestamp(count.observedAt)]
            }
            included.append(copy.coreCount("%1$lld Omnidex reports", plan.omnidexCounts.count))
        }
        if let galaxy = plan.moveInGalaxy {
            if includedPages.isEmpty && plan.omnidexCounts.isEmpty {
                packet["format"] = goalRows.isEmpty ? "petit-player-v28" : "petit-player-v29"
            }
            for key in ["journal_taken_back", "cooking_reports", "neighbor_gift_days", "neighbor_reports", "crop_field_reports"] {
                if packet[key] == nil { packet[key] = [Any]() }
            }
            packet["told_planets"] = [["uid": role.uid, "server": role.server, "galaxy": galaxy.name,
                                        "told_at": PlanetReading.exportTimestamp(galaxy.observedAt)]]
            included.append("Galaxy · " + galaxy.name)
        }
        if !bondRows.isEmpty {
            packet["format"] = "petit-player-v33"
            for key in ["crop_field_reports", "told_planets", "omnidex_counts"] {
                if packet[key] == nil { packet[key] = [Any]() }
            }
            included.append(copy.coreCount("%1$lld Bond reports", bondRows.count))
        }
        if let older = plan.earlierDough, !older.isEmpty {
            packet["format"] = "petit-player-v34"
            for key in ["journal_taken_back", "cooking_reports", "neighbor_gift_days", "neighbor_reports",
                        "crop_field_reports", "told_planets", "omnidex_counts"] {
                if packet[key] == nil { packet[key] = [Any]() }
            }
            packet["dough_history"] = older.map { count in
                ["uid": role.uid, "server": role.server, "item_id": PlayGoals.doughID, "quantity": count.quantity,
                 "observed_at": PlanetReading.exportTimestamp(count.observedAt),
                 "source": count.origin == nil ? "player_report" : "screenshot"]
            }
            included.append(copy.coreCount("%1$lld earlier Dough counts", older.count))
        }
        included += [copy.coreCount("%1$lld recipe marks", book.count),
                     copy.coreCount("%1$lld ingredient counts", ingredients.count),
                     copy.coreCount("%1$lld collection notes", collection.count),
                     copy.coreCount("%1$lld visit reports", visits.count),
                     copy.coreCount("%1$lld museum donation marks", donations.count)]
        return PortablePlayerExport(data: try JSONSerialization.data(withJSONObject: packet, options: [.prettyPrinted, .sortedKeys]),
                                    included: included, omitted: omitted)
    }

    private static func portableMarketCrops(in plan: PlayGoals) -> [String: BagCrop] {
        let byCatalogueID = Dictionary(grouping: plan.cropBag, by: \.catalogueItemID)
        var crops: [String: BagCrop] = [:]
        for (link, matches) in byCatalogueID {
            guard let id = link, matches.count == 1 else { continue }
            crops[id] = matches.first
        }
        return crops
    }
}

private struct PortableIngredient: Decodable {
    let uid, server, itemID, observedAt: String
    let quantity: Int
    let source: String?
    enum CodingKeys: String, CodingKey {
        case uid, server, quantity, source
        case itemID = "item_id", observedAt = "observed_at"
    }
}

private struct PortableCollection: Decodable {
    let uid, server, entryID, name, observedAt: String
    let state: CollectionNote.State
    let category: CollectionNote.Category?
    let note: String?
    enum CodingKeys: String, CodingKey {
        case uid, server, name, state, category, note
        case entryID = "entry_id", observedAt = "observed_at"
    }
}

private struct PortableOmnidexCount: Decodable {
    let uid, server, track, observedAt: String
    let collected, total: Int
    enum CodingKeys: String, CodingKey {
        case uid, server, track, collected, total
        case observedAt = "observed_at"
    }
}

private struct PortableVisit: Decodable {
    let uid, server, name, visitedAt: String
    let gift, note: String?
    enum CodingKeys: String, CodingKey {
        case uid, server, name, gift, note
        case visitedAt = "visited_at"
    }
}

private struct PortableDayGift: Decodable {
    let uid, server, name, day, timeZone, gift, note: String
    let source: ReportedGift.Source
    enum CodingKeys: String, CodingKey {
        case uid, server, name, gift, note, source
        case day = "gifted_on", timeZone = "time_zone"
    }
}

private struct PortableNeighborReport: Decodable {
    private struct Header: Decodable { let type: String }
    let uid, server: String
    let id: UUID
    private let report: Header
    var type: String { report.type }

    enum CodingKeys: String, CodingKey {
        case uid, server, report, id = "report_id"
    }
}

private struct PortableNeighborChat: Decodable {
    let name: String
    let source: NeighborReportSource
    let chattedAt, chattedOn, timeZone: String?

    enum CodingKeys: String, CodingKey {
        case name, source, chattedAt = "chatted_at", chattedOn = "chatted_on", timeZone = "time_zone"
    }

    func report(id: UUID) -> NeighborChatReport? {
        if let chattedAt, let instant = PlanetReading.instant(chattedAt), chattedOn == nil, timeZone == nil {
            return NeighborChatReport(id: id, name: name, timing: .instant(instant), source: source)
        }
        if chattedAt == nil, let chattedOn, let timeZone {
            return NeighborChatReport(id: id, name: name, timing: .day(date: chattedOn, timeZone: timeZone), source: source)
        }
        return nil
    }
}

/// The saved choice travels with its goal, even when the phone has no catalogue for those pieces.
struct PortableDecoratingLook: Codable, Equatable, Sendable {
    struct Budget: Codable, Equatable, Sendable {
        let amount: Int
        let currency: String
    }

    let feel: String?
    let place: String?
    let set: String?
    let pieces: [String]
    let have: [String]?
    let budget: Budget?
    let reference_read_at: String?

    var valid: Bool {
        (1...60).contains(pieces.count) && pieces.allSatisfy(PortablePlayerPacket.itemID)
            && (have?.count ?? 0) <= 60 && have?.allSatisfy(PortablePlayerPacket.itemID) != false
            && feel.map(PortablePlayerPacket.note) != false && set.map(PortablePlayerPacket.name) != false
            && place.map { ["room", "garden"].contains($0) } != false
            && budget.map { (1...1_000_000_000).contains($0.amount)
                && ["Dough", "Footprint", "Bazaar Jelly"].contains($0.currency) } != false
            && reference_read_at.map { PlanetReading.instant($0) != nil } != false
    }
}

extension PlayGoal {
    var linkedPageIDs: [UUID] {
        [journalPageID].compactMap { $0 } + supportingJournalPageIDs
    }

    var validPortableDetails: Bool {
        portableID.map(PortablePlayerPacket.goalID) != false && decoratingLook?.valid != false
            && portableFinishedAt.map { completed && PlanetReading.instant($0) != nil } != false
    }
}

private struct PortableGoalFields: Decodable {
    let title: String
    let priority: Int
    let minutes: Int?
    let paused: Bool?
    let note: String?
    let bookmark: String?
    let bookmarked_at: String?
    let look: PortableDecoratingLook?
    let finished_at: String?
    let journal_page: PortablePageLink?
    let supporting_journal_pages: [PortablePageLink]?
}

private struct PortablePageLink: Decodable, Hashable {
    let scope: String
    let entry_id: UUID
}

private struct PortablePlayerPacket {
    let object: [String: Any]
    let exportedAt: Date
    let goals: [PlayGoal]
    let pages: [PortableJournalPage]
    let unmapped: [String]

    init(_ data: Data, existingGoals: [PlayGoal], scope: String) throws {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let format = object["format"] as? String,
              let version = (1...34).first(where: { format == "petit-player-v\($0)" }),
              version >= 34 || object["dough_history"] == nil,
              version >= 25 || object["neighbor_reports"] == nil,
              version >= 27 || object["crop_field_reports"] == nil,
              version >= 28 || object["told_planets"] == nil,
              version >= 32 || object["omnidex_counts"] == nil,
              version >= 30 || !Self.hasOrderedPictures(object["journal_pages"]) else {
            throw PortablePlayerError.invalidFile
        }
        guard let timestamp = object["exported_at"] as? String,
              let date = PlanetReading.instant(timestamp) else {
            throw PortablePlayerError.invalidExportDate
        }
        let arrays = [(1, "goals"), (1, "observations"), (2, "crop_watches"), (3, "ingredient_counts"),
                      (4, "home_price_history"), (5, "collection_entries"), (8, "home_stock_history"),
                      (9, "neighbor_visits"), (16, "journal_pages"), (18, "saved_task_boards"), (20, "recipe_book_entries"),
                      (21, "museum_donations"), (22, "journal_taken_back"), (23, "cooking_reports"),
                      (24, "neighbor_gift_days"), (25, "neighbor_reports"), (27, "crop_field_reports"),
                      (28, "told_planets"), (32, "omnidex_counts"), (34, "dough_history")]
        guard arrays.filter({ $0.0 <= version }).allSatisfy({ object[$0.1] is [Any] }),
              object["markets"] is [String: Any], version < 6 || object["play_preferences"] is [String: Any],
              version != 7 || object["web_check_in"] is [String: Any] else { throw PortablePlayerError.invalidFile }
        let reportTypes = (object["neighbor_reports"] as? [Any] ?? []).compactMap {
            (($0 as? [String: Any])?["report"] as? [String: Any])?["type"] as? String
        }
        if (version < 26 && reportTypes.contains("snowfall")) || (version < 33 && reportTypes.contains("bond")) {
            throw PortablePlayerError.invalidFile
        }
        let mapped = ["omnidex_counts", "recipe_book_entries", "ingredient_counts", "dough_history", "collection_entries", "neighbor_visits",
                      "museum_donations", "cooking_reports", "neighbor_gift_days", "neighbor_reports", "crop_field_reports"]
        var unmapped: [String] = []
        let copy = AdviceLanguage.player
        var goals: [PlayGoal] = []
        var goalIDs: Set<String> = []
        var linkedIDs: Set<UUID> = []
        for (index, row) in (object["goals"] as? [Any] ?? []).enumerated() {
            guard let fields = row as? [String: Any] else { throw PortablePlayerError.invalidFile }
            let linked = fields["journal_page"] != nil || fields["supporting_journal_pages"] != nil
            guard !linked || version >= 31 else { throw PortablePlayerError.invalidFile }
            guard linked || fields["look"] != nil || fields["finished_at"] != nil else {
                let title = fields["title"] as? String ?? "row \(index + 1)"
                unmapped.append("Other goals · \(title): stays in the source file.")
                continue
            }
            guard version >= 29, let id = fields["id"] as? String, goalIDs.insert(id).inserted else {
                throw PortablePlayerError.invalidFile
            }
            let localID = existingGoals.first { $0.portableID == id }?.id ?? UUID(uuidString: id) ?? UUID()
            let goal = try Self.readGoal(fields, id: id, localID: localID, scope: scope)
            if linked && goal.linkedPageIDs.isEmpty {
                unmapped.append("Goal · \(goal.title): its pages belong to another book.")
                continue
            }
            linkedIDs.formUnion(goal.linkedPageIDs)
            goals.append(goal)
            let unsupported = Set(fields.keys).subtracting(["id", "title", "priority", "minutes", "done", "paused",
                                                          "note", "bookmark", "bookmarked_at", "look", "finished_at",
                                                          "journal_page", "supporting_journal_pages"])
            if !unsupported.isEmpty {
                unmapped.append("Goal · \(goal.title): \(unsupported.sorted().joined(separator: ", ")) stay in the source file.")
            }
        }
        var pages: [PortableJournalPage] = []
        if !linkedIDs.isEmpty {
            for row in object["journal_pages"] as? [[String: Any]] ?? [] {
                guard row["scope"] as? String == scope, let id = row["id"] as? String,
                      let uuid = UUID(uuidString: id), linkedIDs.contains(uuid) else { continue }
                let page = try Self.decode(PortableJournalPage.self, row)
                guard page.recall else { throw PortablePlayerError.invalidFile }
                pages.append(page)
            }
            guard Set(pages.map(\.id)) == linkedIDs, pages.count == linkedIDs.count else {
                throw PortablePlayerError.invalidFile
            }
        }
        self.pages = pages
        for (key, value) in object.sorted(by: { $0.key < $1.key }) where key != "format" && key != "exported_at" {
            if key == "goals" { continue }
            if mapped.contains(key), arrays.contains(where: { $0.1 == key && $0.0 <= version }) {
                if !(value is [Any]) { unmapped.append("\(key): expected an array; field cannot be imported.") }
                continue
            }
            if key == "journal_taken_back", version >= 22, let rows = value as? [Any] {
                for (index, row) in rows.enumerated() {
                    if let identity = row as? [String: Any], let scope = identity["scope"] as? String,
                       let id = identity["id"] as? String, UUID(uuidString: id) != nil,
                       Self.validJournalScope(scope) {
                        unmapped.append("Journal take-back · \(scope) · \(id): this decision stays in the original file.")
                    } else {
                        unmapped.append("Journal take-back row \(index + 1): unsupported identity stays in the original file.")
                    }
                }
                if !rows.isEmpty {
                    unmapped.append("Keep the original journal archive. This transfer does not apply take-back decisions on this device.")
                }
                continue
            }
            if key == "journal_pages", let rows = value as? [Any] {
                let remaining = rows.count - pages.count
                if remaining > 0 {
                    unmapped.append(copy.coreCount("Journal archive · %1$lld pages stay in the source file with original pictures and metadata.",
                                                   remaining))
                }
                continue
            }
            if key == "told_planets", let rows = value as? [Any] {
                let named = rows.filter { ($0 as? [String: Any])?["galaxy"] == nil || ($0 as? [String: Any])?["name"] is String }
                if !named.isEmpty {
                    unmapped.append(copy.coreCount("Planet names · %1$lld planets named in a conversation stay in the source file.",
                                                   named.count))
                }
                continue
            }
            if let rows = value as? [Any] {
                if !rows.isEmpty { unmapped.append(copy.coreCount("%2$@: %1$lld rows stay in the source file.", rows.count, key)) }
            } else if let fields = value as? [String: Any] {
                if !fields.isEmpty { unmapped.append(copy.coreCount("%2$@: %1$lld fields stay in the source file.", fields.count, key)) }
            } else {
                unmapped.append("\(key): field stays in the source file.")
            }
        }
        self.object = object.filter { key, _ in !mapped.contains(key) || arrays.contains(where: { $0.1 == key && $0.0 <= version }) }
        exportedAt = date
        self.goals = goals
        self.unmapped = unmapped
    }

    func rows(_ key: String) -> [Any] { object[key] as? [Any] ?? [] }

    static func goalID(_ id: String) -> Bool {
        id.range(of: #"^[a-z0-9][a-z0-9-]{0,63}$"#, options: .regularExpression) != nil
    }

    static func readGoal(_ row: [String: Any], id: String, localID: UUID, scope: String) throws -> PlayGoal {
        // SQLite exports done as 0 or 1. Accept JSON booleans from other writers too.
        guard let value = row["done"] as? NSNumber, value == 0 || value == 1 else {
            throw PortablePlayerError.invalidFile
        }
        let done = value.boolValue
        guard let fields = try? decode(PortableGoalFields.self, row), name(fields.title),
              (1...5).contains(fields.priority), row["minutes"] != nil,
              fields.minutes.map({ (1...1440).contains($0) }) != false,
              fields.paused != true || !done,
              (row["finished_at"] == nil) == (fields.finished_at == nil),
              (row["look"] == nil) == (fields.look == nil) else {
            throw PortablePlayerError.invalidFile
        }
        if let look = row["look"] {
            guard keys(look, required: ["pieces"], optional: ["feel", "place", "set", "have", "budget", "reference_read_at"]),
                  let values = look as? [String: Any], values["have"] is [Any] || values["have"] == nil,
                  values["budget"].map({ keys($0, required: ["amount", "currency"]) }) != false else {
                throw PortablePlayerError.invalidFile
            }
        }
        var goal = PlayGoal(id: localID, title: fields.title,
                            priority: fields.priority, minutes: fields.minutes, completed: done)
        goal.portableID = id
        goal.portableFinishedAt = fields.finished_at
        goal.decoratingLook = fields.look
        goal.isPutAway = fields.paused == true
        let supporting = fields.supporting_journal_pages ?? []
        let links = [fields.journal_page].compactMap { $0 } + supporting
        guard Set(links).count == links.count, links.allSatisfy({ validJournalScope($0.scope) }),
              (row["journal_page"] == nil) == (fields.journal_page == nil),
              (row["supporting_journal_pages"] == nil) == (fields.supporting_journal_pages == nil) else {
            throw PortablePlayerError.invalidFile
        }
        if let page = fields.journal_page, page.scope == scope { goal.journalPageID = page.entry_id }
        for page in supporting where page.scope == scope { goal.addSupportingJournalPage(page.entry_id) }
        if let text = fields.note {
            guard note(text) else { throw PortablePlayerError.invalidFile }
            goal.setNote(text)
        }
        if fields.bookmark != nil || fields.bookmarked_at != nil {
            guard let text = fields.bookmark, !text.isEmpty, note(text),
                  let stamp = fields.bookmarked_at, let date = PlanetReading.instant(stamp) else {
                throw PortablePlayerError.invalidFile
            }
            goal.setBookmark(text, at: date)
        }
        guard goal.validPortableDetails else { throw PortablePlayerError.invalidFile }
        return goal
    }

    static func cropField(_ report: CropFieldReport.Saved) -> Bool {
        // The player format shares the desktop crop-name and offset-bearing timestamp boundaries.
        let stamp = report.field.observedAt
        let supportedTime = stamp.map {
            $0.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,9})?(Z|[+-][0-9]{2}:[0-9]{2})$"#,
                     options: .regularExpression) != nil
        }
        let crops = [report.crop] + report.field.tiles.compactMap(\.crop)
        return (try? report.validate(at: .now)) != nil && supportedTime != false && crops.allSatisfy {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.unicodeScalars.count <= 100
        }
    }

    static func decode<T: Decodable>(_ type: T.Type, _ row: Any) throws -> T {
        guard row is [String: Any] else { throw PortablePlayerError.invalidFile }
        return try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: row))
    }

    static func keys(_ row: Any, required: Set<String>, optional: Set<String> = []) -> Bool {
        guard let object = row as? [String: Any] else { return false }
        let keys = Set(object.keys)
        return required.isSubset(of: keys) && keys.isSubset(of: required.union(optional))
    }

    static func name(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.count <= 300 && value == value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func nameKey(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: .caseInsensitive, locale: nil)
    }

    static func note(_ value: String) -> Bool {
        value.unicodeScalars.count <= 1500 && value == value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func itemID(_ id: String) -> Bool {
        id.count <= 160 && id.range(of: #"^[a-zA-Z0-9_-]+\.[a-zA-Z0-9_.-]+$"#, options: .regularExpression) != nil
    }

    static func role(_ role: PlanetReading.Role) -> Bool {
        role.uid.range(of: #"^[0-9]{1,24}$"#, options: .regularExpression) != nil &&
        role.server.range(of: #"^[a-zA-Z0-9_-]{1,80}$"#, options: .regularExpression) != nil
    }

    /// Later originals of a journal page joined the portable format in version 30.
    private static func hasOrderedPictures(_ pages: Any?) -> Bool {
        (pages as? [[String: Any]] ?? []).contains { !(($0["extra_pictures"] as? [Any]) ?? []).isEmpty }
    }

    private static func validJournalScope(_ scope: String) -> Bool {
        if scope == "personal" { return true }
        let parts = scope.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        return role(.init(uid: String(parts[1]), server: String(parts[0])))
    }

    static func collectionID(_ note: CollectionNote) -> String {
        "local.native." + SHA256.hash(data: Data(note.id.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
