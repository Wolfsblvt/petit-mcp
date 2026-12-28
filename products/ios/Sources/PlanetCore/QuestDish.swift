import Foundation

extension RecipeGuide {
    /// Compare a quest clue with the public recipe and Memo indexes. The clue, bag and journal stay on the device.
    public func questDish(_ clue: String, memoQuery: String?, ingredientClue: String?, ingredientGrade: String? = nil, reward: Int?,
                          chefLevel: Int? = nil, in plan: PlayGoals, reserving: [String: Int]) async throws -> String {
        try await questDish(clue, memoQuery: memoQuery, ingredients: [ingredientClue].compactMap { $0 },
                            language: "eng", ingredientGrade: ingredientGrade, reward: reward, chefLevel: chefLevel,
                            in: plan, reserving: reserving)
    }

    /// The chat tool can also identify dishes from ingredients alone.
    public func questDish(_ clue: String, memoQuery: String?, ingredients: [String], language: String,
                          ingredientGrade: String?, reward: Int?, chefLevel: Int?, in plan: PlayGoals,
                          reserving: [String: Int]) async throws -> String {
        let now = Date.now
        let (plan, warning) = plan.planningBag(at: now)
        var lines: [String] = []
        if let warning { lines.append(warning) }
        let readings = CookingReadings(plan.cookingReports, at: now)
        if let warning = readings.timeWarning { lines.append(warning) }
        let chefEvidence = plan.chefLevelEvidence(stated: chefLevel, at: now)
        if let chefEvidence { lines.append(chefEvidence.line) }
        if let warning = plan.recipeTimeWarning(at: now) { lines.append(warning) }
        let cookware = readings.cookware
        var memoText: [String] = []
        if let memoQuery {
            if let guide = try? await MemoGuide.load(using: reader) {
                let matches = Array(guide.search(memoQuery).prefix(10))
                memoText = matches.flatMap(\.recipeClues).map { " " + Self.questKey($0) + " " }
                if matches.isEmpty { lines.append("No Memo or feature matched the supplied quest clue.") }
                lines += matches.map { "\($0.category) · \($0.title)\n\($0.details)" }
                lines.append("Memo reference: " + MemoGuide.source.absoluteString)
            } else {
                try Task.checkCancellation()
                lines.append("Memo reference unavailable. Recipe matches below use the catalogue.")
            }
        }
        let index = try await reader.read([QuestRecipe].self, path: "search-index", route: "search-index",
                                          params: language == "eng" ? [] : [.init(name: "lang", value: language)], language: language)
        let key = Self.questKey(clue)
        guard !key.isEmpty else { throw Failure.invalidQuery }
        let choices = index.compactMap { row -> QuestCandidate? in
            guard row.kind == "recipe", let slug = row.slug, let name = row.name else { return nil }
            let aliases = [name, row.alt].compactMap { $0 }.map(Self.questKey).filter { !$0.isEmpty }
            let exact = aliases.contains(key)
            let memo = aliases.contains { alias in memoText.contains { $0.contains(" " + alias + " ") } }
            let score = aliases.map { max(Self.questSimilarity(key, $0), Self.questWordCoverage(key, $0)) }.max() ?? 0
            let short = key.count <= 3 && key.allSatisfy(\.isASCII)
            let part = aliases.contains { alias in
                short ? alias.split(separator: " ").contains { $0 == key || $0 == key + "s" } : alias.contains(key)
            }
            guard exact || memo || part || (!short && score >= 0.55) else { return nil }
            return QuestCandidate(id: row.id, slug: slug, name: name, exact: exact, memo: memo, score: score)
        }.sorted { $0.rank() < $1.rank() }
        let listedDishes = try? await dishGuide()
        try Task.checkCancellation()
        var visited = Set<String>()
        let unique = choices.filter { row in
            // Exact names can also surface a craft whose card explains the mismatch.
            (row.exact || row.memo || listedDishes?.recipeBookDish(id: row.id) != nil || listedDishes == nil) &&
                visited.insert(row.id).inserted
        }
        let exactNames = unique.filter(\.exact)
        let memoNames = unique.filter(\.memo)
        if !exactNames.isEmpty, !memoNames.isEmpty, Set(exactNames.map(\.id)).isDisjoint(with: memoNames.map(\.id)) {
            let supplied = exactNames.map(\.name).joined(separator: ", ")
            let mentioned = memoNames.map(\.name).joined(separator: ", ")
            lines.insert("Dish clues disagree. The supplied title matches \(supplied). A matching Memo names \(mentioned). Check the current objective and recipe card before cooking.", at: 0)
        }
        if !reserving.isEmpty {
            lines.append("Set aside in each comparison: " + reserving.sorted { $0.key < $1.key }
                .map { "\($0.value) × \(plan.stackLabel($0.key))" }.joined(separator: ", "))
            lines += plan.reserveChecks(reserving, at: now)
        }
        var candidates = unique
        var byIngredients = false
        var takesAll = Set<String>()
        if exactNames.isEmpty && memoNames.isEmpty {
            do {
                let pantry = try await QuestPantry.read(using: reader, language: language)
                if let result = pantry.answer(clue: clue, ingredients: ingredients, plan: plan, guide: listedDishes) {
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
                if !ingredients.isEmpty { lines.append("The public ingredient tables are unavailable. I can only check possible titles and their cards.") }
            }
        }
        let ingredient = Self.questKey(ingredients.count == 1 ? ingredients[0] : "")
        let grade = Self.questKey(ingredientGrade ?? "")
        let hasSlotClue = !ingredient.isEmpty || !grade.isEmpty
        var matches: [(candidate: QuestCandidate, card: Recipe?, slots: [Recipe.Dish.Slot])] = []
        for candidate in candidates.prefix(takesAll.isEmpty ? 8 : 4) {
            let detail = try? await recipe(candidate.slug)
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
            let match = takesAll.contains(row.id) ? "takes the named ingredients" : (row.exact ? "exact catalogue name" : "possible name match")
            let evidence = [match, row.memo ? "named in a matching Memo" : nil]
                .compactMap { $0 }.joined(separator: ", ")
            lines.append("\n\(row.name) [\(row.id)] · \(evidence)")
            guard let detail = card else {
                lines.append("Exact cooking card unavailable.")
                continue
            }
            guard detail.dish != nil else {
                lines.append("The catalogue lists this title as a craft. Confirm the quest asks for a cooked dish.")
                continue
            }
            let saved = SavedRecipe(detail)
            let recorded = plan.recipeBookEntries.first { $0.recipeID == row.id }
            let legacy = plan.recipeCollectionEntry(named: row.name, recipeID: row.id, uniqueName: false)
            lines.append("Recipe book: " + String(describing: PlayGoals.recipeKnowledge(recorded, legacy: legacy, at: now)))
            if let check = chefEvidence?.check(required: detail.chefLevel) { lines.append("Recipe source · " + check) }
            lines += saved.instructions.dropFirst()
            if let teacher = detail.neighborTeacher { lines.append("Recipe teacher: " + teacher) }
            else if let source = detail.sourceText ?? detail.sourceType { lines.append("Listed recipe source: " + source) }
            let teachers = listedDishes?.recipeBookDish(id: row.id)?.secretTeachers ?? []
            if !teachers.isEmpty {
                lines.append("Secret recipe teacher: " + teachers.joined(separator: ", ") + " · Miracle Parade cooking table")
                if let teacher = detail.neighborTeacher, !teachers.contains(teacher) {
                    lines.append("The card and cooking table name different teachers. Check the in-game event.")
                }
            }
            if let cookwareMemo = detail.cookwareMemo { lines.append("Cookware Memo: " + cookwareMemo) }
            if let check = CookingReadings.cookwareCheck(for: saved.station, in: cookware) {
                lines.append(check + " The pantry and reward figures below are estimates for after that check.")
            }
            if hasSlotClue {
                lines.append(matchingSlots.isEmpty ? "The listed slots leave this ingredient clue unconfirmed." :
                    "Ingredient clue matches: " + matchingSlots.map(\.title).joined(separator: ", "))
            }
            let packing = RecipePacking.cooking([(saved, 1)], in: plan, reserving: reserving)
            lines.append(packing.report)
            if let reward {
                let slots = detail.dish?.slots ?? []
                let prices = Dictionary(grouping: slots.flatMap(\.listedPrices), by: \.id)
                let priced = packing.ingredientUses.compactMap { id, amount -> Double? in
                    guard let options = prices[id], let first = options.first?.price,
                          options.allSatisfy({ $0.price == first }) else { return nil }
                    return first * Double(amount)
                }
                let value = priced.reduce(0, +)
                if packing.covered, !priced.isEmpty, priced.count == packing.ingredientUses.count, value.isFinite {
                    lines.append("Reported order reward: \(reward) Dough. Listed raw sell value for allocated ingredients: \(value.formatted()) Dough. Difference before other costs: \((Double(reward) - value).formatted()) Dough.")
                } else {
                    lines.append("Reported order reward: \(reward) Dough. Raw sell value stays unknown until the allocation and all its prices are known.")
                }
            }
            if (row.exact || row.memo), packing.canLookUpStops {
                if let stops = try? await gathering(for: packing) { lines.append(stops.report) }
                else { try Task.checkCancellation() }
            }
        }
        if !byIngredients && unique.isEmpty { lines.append("No recipe matched that clue in the public index.") }
        else if takesAll.isEmpty && unique.count > 8 { lines.append("\(unique.count) candidates matched. A more exact title or Memo can narrow the list.") }
        lines.append("Confirm the exact objective and card in game. Candidate matches never change learned marks or ingredient counts.")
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

private struct QuestRecipe: Decodable, Sendable {
    let id, kind: String
    let slug, name, alt: String?
}

private struct QuestCandidate {
    let id, slug, name: String
    let exact, memo: Bool
    let score: Double

    func rank(slotMatch: Bool = false) -> (Int, Int, Int, Double, String) {
        (exact ? 0 : 1, memo ? 0 : 1, slotMatch ? 0 : 1, -score, id)
    }
}
