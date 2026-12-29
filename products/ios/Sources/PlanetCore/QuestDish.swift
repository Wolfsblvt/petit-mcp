import Foundation

extension RecipeGuide {
    /// Compare a quest clue with the public recipe and Memo indexes. The clue, bag and journal stay on the device.
    public func questDish(_ clue: String, memoQuery: String?, ingredientClue: String?, ingredientGrade: String? = nil, reward: Int?,
                          chefLevel: Int? = nil, in plan: PlayGoals, reserving: [String: Int], language: String = "eng", copy: AdviceLanguage = .tool) async throws -> String {
        try await questDish(clue, memoQuery: memoQuery, ingredients: [ingredientClue].compactMap { $0 },
                            language: language, ingredientGrade: ingredientGrade, reward: reward, chefLevel: chefLevel,
                            in: plan, reserving: reserving, copy: copy)
    }

    /// The chat tool can also identify dishes from ingredients alone.
    public func questDish(_ clue: String, memoQuery: String?, ingredients: [String], language: String,
                          ingredientGrade: String?, reward: Int?, chefLevel: Int?, in plan: PlayGoals,
                          reserving: [String: Int], copy: AdviceLanguage = .tool) async throws -> String {
        let now = Date.now
        let (plan, warning) = plan.planningBag(at: now, copy: copy)
        var lines: [String] = []
        if let warning { lines.append(warning) }
        let readings = CookingReadings(plan.cookingReports, at: now)
        if let warning = readings.timeWarning(copy: copy) { lines.append(warning) }
        let chefEvidence = plan.chefLevelEvidence(stated: chefLevel, at: now)
        if let chefEvidence { lines.append(chefEvidence.line(copy: copy)) }
        if let warning = plan.recipeTimeWarning(at: now, copy: copy) { lines.append(warning) }
        let cookware = readings.cookware
        var memoText: [String] = []
        if let memoQuery {
            if let guide = try? await MemoGuide.load(using: reader, language: language) {
                let matches = Array(guide.search(memoQuery).prefix(10))
                memoText = matches.flatMap(\.recipeClues).map { " " + Self.questKey($0) + " " }
                if matches.isEmpty { lines.append(copy.core("No Memo or feature matched the supplied quest clue.")) }
                lines += matches.map { "\($0.category) · \($0.title)\n\($0.details)" }
                lines.append(copy.core("Memo reference: %@", MemoGuide.source.absoluteString))
            } else {
                try Task.checkCancellation()
                lines.append(copy.core("Memo reference unavailable. Recipe matches below use the catalogue."))
            }
        }
        let index: [(row: IndexName, english: IndexName?)]
        if language == "eng" {
            let rows = try await reader.read([IndexName].self, path: "search-index", route: "search-index", params: [])
            index = rows.map { ($0, nil) }
        } else {
            index = try await reader.nameIndex(language: language)
        }
        let names = GameNames(language: GameLanguage(rawValue: language) ?? .eng, rows: index)
        func title(_ candidate: QuestCandidate) -> String {
            copy == .player ? names.playerName(candidate.id, fallback: candidate.name) : candidate.name
        }
        let key = Self.questKey(clue)
        guard !key.isEmpty else { throw Failure.invalidQuery }
        let choices = index.compactMap { row, english -> QuestCandidate? in
            guard (row.kind ?? english?.kind) == "recipe", let slug = row.slug ?? english?.slug,
                  let name = row.name ?? english?.name else { return nil }
            let aliases = [name, row.alt, english?.name, english?.alt].compactMap { $0 }.map(Self.questKey).filter { !$0.isEmpty }
            let exact = aliases.contains(key)
            let memo = aliases.contains { alias in memoText.contains { $0.contains(" " + alias + " ") } }
            let score = aliases.map { max(Self.questSimilarity(key, $0), Self.questWordCoverage(key, $0)) }.max() ?? 0
            let short = key.count <= 3 && key.allSatisfy(\.isASCII)
            let part = short ? aliases.contains { GameNames.containsWords($0, query: key) || GameNames.containsWords($0, query: key + "s") }
                : GameNames.finds(key, in: [row.name, row.alt], aliases: [english?.name, english?.alt])
            guard exact || memo || part || (!short && score >= 0.55) else { return nil }
            return QuestCandidate(id: row.id, slug: slug, name: name, exact: exact, memo: memo, score: score)
        }.sorted { $0.rank() < $1.rank() }
        let listedDishes = try? await dishGuide(language: language)
        try Task.checkCancellation()
        var visited = Set<String>()
        let unique = choices.filter { row in
            // Exact names can also surface a craft whose card explains the mismatch.
            (row.exact || row.memo || listedDishes?.recipeBookDish(id: row.id) != nil || listedDishes == nil) &&
                visited.insert(row.id).inserted
        }
        let exactNames = unique.filter(\.exact)
        let memoNames = unique.filter(\.memo)
        if exactNames.count > 1 {
            let labels = copy.names(exactNames.map { copy == .player ? title($0) : "\(title($0)) [\($0.id)]" })
            lines.append(copy.core("Which recipe do you mean? %@", labels))
        }
        if !exactNames.isEmpty, !memoNames.isEmpty, Set(exactNames.map(\.id)).isDisjoint(with: memoNames.map(\.id)) {
            let supplied = copy.names(exactNames.map(title))
            let mentioned = copy.names(memoNames.map(title))
            lines.insert(copy.core("Dish clues disagree. The supplied title matches %@. A matching Memo names %@. Check the current objective and recipe card before cooking.", supplied, mentioned), at: 0)
        }
        if !reserving.isEmpty {
            let held = copy.names(reserving.sorted { $0.key < $1.key }.map { "\($0.value) × \(plan.stackLabel($0.key))" })
            lines.append(copy.core("Set aside in each comparison: %@", held))
            lines += plan.reserveChecks(reserving, at: now, copy: copy)
        }
        var candidates = unique
        var byIngredients = false
        var takesAll = Set<String>()
        if exactNames.isEmpty && memoNames.isEmpty {
            do {
                let pantry = try await QuestPantry.read(using: reader, language: language)
                if let result = pantry.answer(clue: clue, ingredients: ingredients, plan: plan, guide: listedDishes, copy: copy) {
                    byIngredients = true
                    lines += result.lines
                    takesAll = Set(result.dishes.map(\.listing.id))
                    let titled = Set(unique.map(\.id))
                    // Similar titles stay: the words of a dish's name can be ingredients too.
                    candidates += result.dishes.prefix(3).map(\.listing).filter { !titled.contains($0.id) }.map { row in
                        QuestCandidate(id: row.id, slug: row.slug, name: row.name?[language] ?? row.name?["eng"] ?? row.slug,
                                       exact: false, memo: false, score: 0)
                    }
                    candidates = candidates.filter { takesAll.contains($0.id) } + candidates.filter { !takesAll.contains($0.id) }
                }
            } catch {
                try Task.checkCancellation()
                if !ingredients.isEmpty { lines.append(copy.core("The public ingredient tables are unavailable. I can only check possible titles and their cards.")) }
            }
        }
        let ingredient = Self.questKey(ingredients.count == 1 ? ingredients[0] : "")
        let grade = Self.questKey(ingredientGrade ?? "")
        let hasSlotClue = !ingredient.isEmpty || !grade.isEmpty
        var matches: [(candidate: QuestCandidate, card: Recipe?, slots: [Recipe.Dish.Slot])] = []
        for candidate in candidates.prefix(takesAll.isEmpty ? 8 : 4) {
            let detail = try? await recipe(candidate.slug, language: language)
            try Task.checkCancellation()
            let card = detail?.id == candidate.id ? detail : nil
            let slots = hasSlotClue ? (card?.dish?.slots ?? []).filter { slot in
                (grade.isEmpty || Self.questKey(slot.gradeName ?? "") == grade)
                    && (ingredient.isEmpty || Self.questKey(slot.title).contains(ingredient)
                        || slot.examples.contains { Self.questKey($0).contains(ingredient) })
            } : []
            matches.append((candidate, card, slots))
        }
        if hasSlotClue && takesAll.isEmpty {
            matches.sort { $0.candidate.rank(slotMatch: !$0.slots.isEmpty) < $1.candidate.rank(slotMatch: !$1.slots.isEmpty) }
        }
        for (row, card, matchingSlots) in matches {
            let match = takesAll.contains(row.id) ? copy.core("takes the named ingredients") : (row.exact ? copy.core("exact catalogue name") : copy.core("possible name match"))
            let evidence = [match, row.memo ? copy.core("named in a matching Memo") : nil]
                .compactMap { $0 }.joined(separator: ", ")
            let label = copy == .player ? title(row) : "\(title(row)) [\(row.id)]"
            lines.append("\n\(label) · \(evidence)")
            guard let detail = card else {
                lines.append(copy.core("Exact cooking card unavailable."))
                continue
            }
            guard detail.dish != nil else {
                lines.append(copy.core("The catalogue lists this title as a craft. Confirm the quest asks for a cooked dish."))
                continue
            }
            let saved = SavedRecipe(detail)
            let recorded = plan.recipeBookEntries.first { $0.recipeID == row.id }
            let legacy = plan.recipeCollectionEntry(named: row.name, recipeID: row.id, uniqueName: false)
            let knowledge = PlayGoals.recipeKnowledge(recorded, legacy: legacy, at: now).label(copy: copy)
            lines.append(copy.core("Recipe book: %@", knowledge))
            if let check = chefEvidence?.check(required: detail.chefLevel, copy: copy) { lines.append(copy.core("Recipe source · %@", check)) }
            lines += saved.instructions(copy: copy, names: names).dropFirst()
            if let teacher = detail.neighborTeacher { lines.append(copy.core("Recipe teacher: %@", teacher)) }
            else if let source = detail.sourceText ?? detail.sourceType { lines.append(copy.core("Listed recipe source: %@", source)) }
            let teachers = listedDishes?.recipeBookDish(id: row.id)?.secretTeachers ?? []
            if !teachers.isEmpty {
                lines.append(copy.core("Secret recipe teacher: %@ · Miracle Parade cooking table", copy.names(teachers)))
                if let teacher = detail.neighborTeacher, !teachers.contains(teacher) {
                    lines.append(copy.core("The card and cooking table name different teachers. Check the in-game event."))
                }
            }
            if let check = CookingReadings.cookwareCheck(for: saved.station, in: cookware, copy: copy) {
                lines.append(check + copy.core(" The pantry and reward figures below are estimates for after that check."))
            }
            if hasSlotClue {
                lines.append(matchingSlots.isEmpty ? copy.core("The listed slots leave this ingredient clue unconfirmed.") :
                    copy.core("Ingredient clue matches: %@", copy.names(matchingSlots.map(\.title))))
            }
            let packing = RecipePacking.cooking([(saved, 1)], in: plan, reserving: reserving, names: names, copy: copy)
            lines.append(packing.report)
            if let reward {
                let unit = GameMoney.name("Dough", language: language)
                if let value = detail.rawValue(for: packing) {
                    lines.append(copy.core("Reported order reward: %@ %@. Listed raw sell value for allocated ingredients: %@ %@. Difference before other costs: %@ %@.", reward, unit, value.formatted(.number.locale(copy.usesLocalizedProse ? PlayerLanguage.locale : .current)), unit, (Double(reward) - value).formatted(.number.locale(copy.usesLocalizedProse ? PlayerLanguage.locale : .current)), unit))
                } else {
                    lines.append(copy.core("Reported order reward: %@ %@. Raw sell value stays unknown until the allocation and all its prices are known.", reward, unit))
                }
            }
            if (row.exact || row.memo), packing.canLookUpStops {
                if let stops = try? await gathering(for: packing, copy: copy, names: names) { lines.append(stops.report) }
                else { try Task.checkCancellation() }
            }
        }
        if !byIngredients && unique.isEmpty { lines.append(copy.core("No recipe matched that clue in the public index.")) }
        else if takesAll.isEmpty && unique.count > 8 { lines.append(copy.core("%@ candidates matched. A more exact title or Memo can narrow the list.", unique.count)) }
        lines.append(copy.core("Confirm the exact objective and card in game. Candidate matches never change learned marks or ingredient counts."))
        return lines.joined(separator: "\n")
    }

    private static func questKey(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }

    /// Share of a dish name's words found in the clue in any order. "fruit milk with wheat" covers Fruity Wheat Milk.
    private static func questWordCoverage(_ clue: String, _ name: String) -> Double {
        let clues = clue.split(separator: " "), words = name.split(separator: " ")
        let found = words.filter { word in
            word.count >= 3 && clues.contains { part in
                part == word || (min(part.count, word.count) >= 4 && (word.hasPrefix(part) || part.hasPrefix(word)))
            }
        }.count
        return found >= 2 ? Double(found) / Double(words.count) : 0
    }

    /// A one-letter misspelling can be a lead. It never counts as an exact match.
    private static func questSimilarity(_ left: String, _ right: String) -> Double {
        let a = Array(left), b = Array(right)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        let length = max(a.count, b.count)
        let lowerBound = abs(a.count - b.count)
        guard Double(lowerBound) / Double(length) <= 0.45 else { return 0 }
        var previous = Array(0...b.count)
        for (index, letter) in a.enumerated() {
            var current = [index + 1]
            for (position, other) in b.enumerated() {
                current.append(min(current[position] + 1, previous[position + 1] + 1,
                                   previous[position] + (letter == other ? 0 : 1)))
            }
            previous = current
        }
        return 1 - Double(previous[b.count]) / Double(length)
    }
}

private struct QuestCandidate {
    let id, slug, name: String
    let exact, memo: Bool
    let score: Double

    func rank(slotMatch: Bool = false) -> (Int, Int, Int, Double, String) {
        (exact ? 0 : 1, memo ? 0 : 1, slotMatch ? 0 : 1, -score, id)
    }
}
