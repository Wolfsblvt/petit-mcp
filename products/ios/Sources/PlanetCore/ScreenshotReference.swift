import Foundation

/// A saved checklist keeps source requirements separate from item choices and current inventory.
public struct SavedSetup: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable {
        public let name: String
        public let quantity: Int
        public private(set) var selectedID: String?
        public private(set) var selectedName: String?
        private var marketID: String?
        private var requiresChoice: Bool?
        var shoppingMarketID: String? { marketID }
        var canMatchShoppingName: Bool { selectedID == nil && requiresChoice != true }

        public init(requirement: ScreenshotText.SetupRequirement, selected: CatalogueReader.BackpackItem?, requiresChoice: Bool = false) {
            name = requirement.name
            quantity = requirement.quantity
            selectedID = selected?.id
            selectedName = selected?.name
            marketID = selected?.marketGrade?.itemID
            self.requiresChoice = requiresChoice ? true : nil
        }

        /// A public table can identify a specific item before the player opens their bag.
        public init(reference: ReferenceTable.ItemReference, quantity: Int) {
            self.init(publishedName: reference.title, quantity: quantity, id: reference.ref)
        }

        init(publishedName: String, quantity: Int, id: String?) {
            name = publishedName
            self.quantity = quantity
            if let id, RecipeGuide.isGatheringItemID(id) {
                selectedID = id
                selectedName = publishedName
            }
        }

        public var label: String { label(copy: .tool) }

        /// Keep the recorded requirement and the confirmed item distinguishable.
        public func label(copy: AdviceLanguage, names: GameNames = .init()) -> String {
            if !copy.isTool, let selectedID, name == selectedName {
                let title = names.playerName(selectedID, fallback: name)
                return copy.core("%@ × %@ required", title, copy.number(quantity))
            }
            let identity = selectedID.map { id in
                if copy == .player { return " · " + names.playerName(id, fallback: selectedName ?? id) }
                return " · \(selectedName ?? id) [\(id)]"
            } ?? copy.core(" · exact item unconfirmed")
            return copy.core("%@ × %@ required", name, quantity) + identity
        }

        public func comparison(in plan: PlayGoals, copy: AdviceLanguage = .tool) -> String {
            if requiresChoice == true, selectedID == nil { return copy.core("Choose an item you confirmed qualifies for this category in game.") }
            let requirement = ScreenshotText.SetupRequirement(name: name, quantity: quantity)
            return requirement.backpackComparison(in: plan, selectedID: selectedID, marketID: marketID, selectedName: selectedName, copy: copy)
        }

        public mutating func choose(_ item: CatalogueReader.BackpackItem?) {
            selectedID = item?.id
            selectedName = item?.name
            marketID = item?.marketGrade?.itemID
        }
    }

    public let capturedAt: Date?
    public let referenceURL: URL?
    public let referenceReadAt: Date?
    public let referenceName: String?
    public var items: [Item]

    public init(capturedAt: Date?, items: [Item], referenceURL: URL? = nil, referenceReadAt: Date? = nil, referenceName: String? = nil) {
        self.capturedAt = capturedAt
        self.items = items
        self.referenceURL = referenceURL
        self.referenceReadAt = referenceReadAt
        self.referenceName = referenceName
    }

    public var valid: Bool {
        let ids = items.compactMap(\.selectedID)
        return !items.isEmpty && Set(ids).count == ids.count && items.allSatisfy {
            !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.quantity > 0 &&
                ($0.selectedID.map(RecipeGuide.isGatheringItemID) ?? true) &&
                (($0.selectedID == nil) == ($0.selectedName == nil))
        }
    }

    public var gatheringTargets: [String: Int] {
        guard valid else { return [:] }
        return Dictionary(uniqueKeysWithValues: items.compactMap { item in
            item.selectedID.flatMap { $0 == PlayGoals.doughID ? nil : ($0, item.quantity) }
        })
    }

    /// Apply saved choices only to the same observed checklist, including its quantities.
    public func matches(_ requirements: [ScreenshotText.SetupRequirement]) -> Bool {
        referenceURL == nil && items.count == requirements.count && zip(items, requirements).allSatisfy { item, requirement in
            item.quantity == requirement.quantity && item.name == requirement.name
        }
    }

    public var report: String { report(copy: .tool) }

    /// Show the requirement checklist without changing its saved source or selections.
    public func report(copy: AdviceLanguage, names: GameNames = .init()) -> String {
        let heading = !copy.isTool && referenceURL == ReferenceTable.source("vignettes")
            ? copy.core("Saved Vignette checklist · %@", sourceLabel(copy: copy))
            : copy.core("Saved setup checklist · %@", sourceLabel(copy: copy))
        return ([heading] + items.map { $0.label(copy: copy, names: names) }).joined(separator: "\n")
    }

    public var sourceLabel: String { sourceLabel(copy: .tool) }

    /// Keep a published reference, a captured screenshot and an unknown capture time distinct.
    public func sourceLabel(copy: AdviceLanguage) -> String {
        if let referenceURL {
            let date = referenceReadAt.map { copy.core(" · Read %@", copy.stamp($0)) } ?? ""
            return copy.core("Published reference%@ · %@", date, referenceURL.absoluteString)
        }
        return capturedAt.map { copy.core("Captured %@", copy.stamp($0)) } ?? copy.core("Capture time unknown")
    }

    public func comparisonReport(in plan: PlayGoals, copy: AdviceLanguage = .tool, names: GameNames = .init()) -> String {
        ([copy.core("Current saved bag comparison")] + items.map {
            $0.label(copy: copy, names: names) + " · " + $0.comparison(in: plan, copy: copy)
        }).joined(separator: "\n")
    }

    /// Older snapshots contain source wording as a note. Keep that evidence dated and attributed.
    public func publishedVignetteNote(_ note: String, copy: AdviceLanguage) -> String? {
        guard referenceURL == ReferenceTable.source("vignettes") else { return nil }
        // Newer notes were saved ready to read, in the language the app had at the time.
        if ReferenceTable.Match.vignetteClosings.contains(where: note.hasSuffix) { return note }
        let footer = "\n" + ReferenceTable.Match.vignetteNote
        let excerpt: String
        if note == ReferenceTable.Match.vignetteNote {
            excerpt = ""
        } else if note.hasSuffix(footer) {
            excerpt = note.dropLast(footer.count).split(separator: "\n").compactMap { line -> String? in
                if line.hasPrefix("No.: ") || line.hasPrefix("Number: ") || line.hasPrefix("Id: ") { return nil }
                return String(line).replacingOccurrences(of: #" \[[a-z][a-z-]*\.[a-zA-Z0-9._-]+\]"#,
                                                         with: "", options: .regularExpression)
            }.joined(separator: "\n")
        } else { return nil }
        let guidance = ReferenceTable.Match.vignetteGuidance(copy: copy)
        return excerpt.isEmpty ? guidance : copy.core("Saved guide excerpt (original wording):\n%@\n%@", excerpt, guidance)
    }
}

extension ScreenshotText.SetupRequirement {
    public var label: String { label(copy: .tool) }

    public func label(copy: AdviceLanguage) -> String { copy.core("%@ × %@ required", name, quantity) }

    /// A setup label can refer to a category or variant. A selected public item uses its exact ID, otherwise compare names.
    public func backpackComparison(in plan: PlayGoals, selected item: CatalogueReader.BackpackItem? = nil,
                                   copy: AdviceLanguage = .tool) -> String {
        backpackComparison(in: plan, selectedID: item?.id, marketID: item?.marketGrade?.itemID, selectedName: item?.name, copy: copy)
    }

    fileprivate func backpackComparison(in plan: PlayGoals, selectedID: String?, marketID: String?, selectedName: String?, copy: AdviceLanguage) -> String {
        let stack: BagCrop
        let identity: String
        if let selectedID {
            let ingredient = RecipeIngredient(id: selectedID, name: name)
            let recordedMarket = plan.cropBag.first { $0.catalogueItemID == selectedID }?.itemID
            guard let count = plan.count(for: ingredient, marketID: marketID ?? recordedMarket) else {
                return copy.core("No count saved for the selected item. Check this item in game.")
            }
            stack = count
            identity = selectedID
        } else {
            let matches = (plan.cropBag + plan.ingredientBag).filter {
                $0.label.localizedCaseInsensitiveCompare(name) == .orderedSame
            }
            guard !matches.isEmpty else { return copy.core("No matching count saved. Check this item in game.") }
            let identified = matches.filter { !$0.isPersonalItem }
            guard identified.count == 1, let match = identified.first else {
                return identified.isEmpty ? copy.core("Personal label only. Confirm the exact item in game.")
                    : copy.core("Several identified stacks match. Confirm the exact item in game.")
            }
            stack = match
            identity = stack.catalogueItemID ?? stack.itemID
        }
        let date = copy.stamp(stack.observedAt)
        let source = stack.sourceLabel(copy: copy)
        let saved = copy.isTool ? "\(stack.quantity) counted on \(date) · \(source) · ID \(identity)"
            : copy.core("%@ counted on %@ · %@", stack.quantity, date, source)
        if let warning = plan.countWarning(stack, ingredientID: identity, ingredientName: selectedName ?? name, copy: copy) {
            return saved + " · " + warning
        }
        let shortfall = max(0, quantity - stack.quantity)
        let estimate = shortfall == 0 ? copy.core("Recorded count covers this number") : copy.core("Recorded count is %@ short", shortfall)
        return saved + " · " + estimate + copy.core(". Verify item and current count in game.")
    }
}

extension ScreenshotText {
    /// Vision rectangles use a bottom-left origin. Leave the suggested text editable.
    static func reference(lines: [String], boxes: [CGRect]) -> (note: String?, requirements: [SetupRequirement], quests: [QuestEntry])? {
        guard boxes.count == lines.count else { return nil }
        let rows = zip(lines, boxes).map { ReferenceLine(text: $0.0, box: $0.1) }
            .filter { !$0.key.isEmpty && !$0.key.hasPrefix("uid") }
            .sorted { $0.box.midY > $1.box.midY }
        if let checklist = rows.first(where: { $0.key == "setup checklist" }) {
            return setupNote(rows, heading: checklist).map { ($0.note, $0.requirements, []) }
        }
        let isTracked = rows.contains { $0.key == "stop tracking" }
        let hasStory = rows.contains { $0.key == "story" }
        guard isTracked || hasStory else { return overlayNote(rows).map { ($0, [], []) } }
        guard let area = rows.first(where: { $0.key == "current area" }) else { return nil }
        let quests = visibleQuestRows(rows, detail: area)
        let panel = rows.filter { area.aligned($0) }
        let objectives = panel.drop(while: { $0.box.midY >= area.box.minY })
        guard let title = panel.last(where: { $0.box.midY > area.box.maxY }),
              let step = objectives.first,
              !step.isTrackingControl, area.box.midY - step.box.midY < 5 * area.box.height else {
            return quests.isEmpty ? nil : (nil, [], quests)
        }
        var note = [(isTracked ? "Tracked quest · " : "Quest · ") + title.text,
                    wrappedObjective(step, continuingWith: objectives.dropFirst())]
        if let timer = panel.first(where: { $0.key.hasPrefix("time remaining") }) {
            note.append("At capture · " + timer.text)
        }
        return (note.joined(separator: "\n"), [], quests)
    }

    /// The quest list places the area's smaller label immediately under an individual quest title.
    /// Only the observed Planet Outdoors label establishes this row shape today.
    private static func visibleQuestRows(_ rows: [ReferenceLine], detail: ReferenceLine) -> [QuestEntry] {
        let left = rows.filter { $0.box.maxX < detail.box.minX }
        guard left.contains(where: { $0.key == "story" || $0.key == "life" }) else { return [] }
        var seen = Set<String>()
        return left.indices.compactMap { index in
            let location = left[index]
            guard location.key == "planet outdoors", index > 0 else { return nil }
            let title = left[index - 1]
            let gap = title.box.midY - location.box.midY
            guard gap > 0, gap <= 2.5 * max(title.box.height, location.box.height),
                  abs(title.box.minX - location.box.minX) <= location.box.height * 2,
                  !["story", "life", "main", "neighbor", "planet outdoors"].contains(title.key),
                  title.text.contains(where: \.isLetter), seen.insert(title.key).inserted else { return nil }
            return QuestEntry(title: title.text, area: location.text)
        }
    }

    /// The same tracked objective can appear over a photo. Keep the scene as the primary subject.
    private static func overlayNote(_ rows: [ReferenceLine]) -> String? {
        let shortcuts = Set(rows.filter { $0.box.midY > 0.84 && $0.box.midX > 0.5 }.flatMap {
            $0.key.replacingOccurrences(of: "planetmakerbackpack", with: "planetmaker backpack")
                .split { !$0.isLetter }
        })
        guard shortcuts.contains("backpack"),
              !shortcuts.isDisjoint(with: ["planetmaker", "starcove", "loomix", "starsea"]) else { return nil }
        let panel = rows.filter {
            $0.box.minX < 0.13 && $0.box.midY > 0.52 && $0.box.midY < 0.82 &&
                $0.text.contains(where: \.isLetter)
        }
        guard let title = panel.first, title.box.midY > 0.68, title.box.height > 0,
              let first = panel.dropFirst().first, title.aligned(first),
              title.box.midY - first.box.midY >= title.box.height,
              title.box.midY - first.box.midY <= 3 * title.box.height else { return nil }
        return "Tracked quest · " + title.text + "\n" + wrappedObjective(first, continuingWith: panel.dropFirst(2))
    }

    private static func wrappedObjective(_ first: ReferenceLine, continuingWith rows: ArraySlice<ReferenceLine>) -> String {
        var step = [first.text]
        var previous = first
        for line in rows {
            let gap = previous.box.midY - line.box.midY
            guard gap > 0, gap <= 1.8 * first.box.height,
                  abs(first.box.minX - line.box.minX) <= first.box.height,
                  !line.isTrackingControl, line.text.contains(where: \.isLetter),
                  !line.text.trimmingCharacters(in: .whitespaces).hasPrefix("•") else { break }
            step.append(line.text)
            previous = line
        }
        return step.joined(separator: " ")
    }

    private static func setupNote(_ rows: [ReferenceLine], heading: ReferenceLine) -> (note: String, requirements: [SetupRequirement])? {
        let panel = rows.filter { heading.aligned($0) }
        guard let title = panel.last(where: { $0.box.midY > heading.box.maxY }),
              let end = panel.first(where: { $0.key == "requirements" && $0.box.midY < heading.box.minY })
        else { return nil }
        let items = rows.filter { $0.box.midY < heading.box.minY && $0.box.midY > end.box.maxY }
        var list: [String] = []
        var requirements: [SetupRequirement] = []
        for item in items where heading.aligned(item) && !item.isMultiplier {
            if let count = ScreenshotCount.candidate(item.text), let name = ScreenshotText.name(item.text) {
                list.append("\(name) × \(count.quantity)")
                if count.quantity > 0 { requirements.append(SetupRequirement(name: name, quantity: count.quantity)) }
                continue
            }
            guard item.text.contains(where: \.isLetter) else { continue }
            let amounts = items.filter { $0.isMultiplier && $0.box.minX > item.box.maxX &&
                abs($0.box.midY - item.box.midY) < item.box.height / 2 }
            guard amounts.count == 1, let amount = amounts.first,
                  let count = ScreenshotCount.candidate(amount.text) else { continue }
            list.append(item.text + " " + amount.text)
            if count.quantity > 0 { requirements.append(SetupRequirement(name: item.text, quantity: count.quantity)) }
        }
        guard !list.isEmpty else { return nil }
        var note = ["Setup checklist · " + title.text] + list
        if let size = panel.first(where: { $0.key.hasPrefix("size up to") && $0.box.midY < end.box.minY }) {
            note.append(size.text)
        }
        if rows.contains(where: { $0.key == "not set up" }) { note.append("Not set up at capture") }
        return (note.joined(separator: "\n"), requirements)
    }
}

private struct ReferenceLine {
    let text: String
    let box: CGRect
    var key: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters).union(.symbols)).lowercased()
    }
    var isMultiplier: Bool {
        text.range(of: #"^[xX×]\s*\d+$"#, options: .regularExpression) != nil
    }
    var isTrackingControl: Bool { key == "track" || key == "stop tracking" }
    func aligned(_ line: Self) -> Bool {
        abs(line.box.minX - box.minX) <= 5 * box.height
    }
}
