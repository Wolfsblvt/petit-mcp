import Foundation

/// Public objectives and rewards. The caller supplies only the tasks still open on the player's boards.
public struct DailyGuide: Decodable, Sendable {
    private struct Section: Decodable {
        let id: String
        let rows: [Row]
    }

    private struct Row: Decodable {
        let task, goal, note: [String: String]?
        let set, count: Int?
        let reward: [Reward]?

        var archiboos: Int? {
            let listed = (reward ?? []).filter { $0.name?["eng"] == "Snowspring Archiboo" }
            guard listed.count == 1, let amount = listed.first?.qty, amount > 0 else { return nil }
            return amount
        }

        func prizes(language: String) -> String {
            (reward ?? []).compactMap { item -> String? in
                guard let name = item.name?.gameName(language) else { return nil }
                return name + (item.qty.map { " × \($0)" } ?? "")
            }.joined(separator: ", ")
        }
    }

    private struct Reward: Decodable {
        let name: [String: String]?
        let qty: Int?
    }

    public enum Board: String, CaseIterable, Codable, Sendable {
        case footprints, starter = "footprints-starter", mingle, bazaar = "bazaar-first-tasks"

        public var label: String {
            switch self {
            case .footprints: return "Footprints"
            case .starter: return "Starter Footprints"
            case .mingle: return "Mingle"
            case .bazaar: return "First Bazaar tasks"
            }
        }

        public func label(copy: AdviceLanguage) -> String { copy.core(label) }

        public func label(in passage: PlayerPassage) -> String { passage.core(label) }
    }

    public struct Entry: Identifiable, Codable, Equatable, Sendable {
        public fileprivate(set) var id: Int
        public let board: Board
        public let title, action: String
        public fileprivate(set) var note: String
        public let prizes: String
        public let archiboos: Int?
        // Earlier saved lists can contain one counter covering several listed sets.
        public let sets: [Int]
        // An appended task can reuse a removed row number, never its assistant-facing ID.
        fileprivate var reportID: UUID?
        fileprivate var addedReferenceDate: Date?
        fileprivate var reportedAt: Date?
        fileprivate var observation: Checklist.Observation?

        fileprivate func overlaps(_ board: Board, title: String, sets: [Int]) -> Bool {
            self.board == board && self.title.caseInsensitiveCompare(title) == .orderedSame
                && (self.sets.isEmpty || sets.isEmpty || self.sets.contains(where: sets.contains))
        }

        public var label: String {
            let suffix = sets.isEmpty ? "" : " · Set " + sets.map(String.init).joined(separator: ", ")
            return board.label + " · " + title + suffix
        }

        public var details: String {
            [label, note, prizes].filter { !$0.isEmpty }.joined(separator: "\n")
        }

        public func label(copy: AdviceLanguage, title: String? = nil) -> String {
            let heading = board.label(copy: copy) + " · " + (title ?? self.title)
            if sets.isEmpty { return heading }
            return heading + copy.core(" · Set %@", sets.map(String.init).joined(separator: ", "))
        }
    }

    public struct Activity: Identifiable, Sendable {
        public var id: String { action }
        public let action: String
        public let tasks: [Entry]

        /// The guide supplies the objective in the player's game language.
        public func goal(sample: Bool, guide: DailyGuide? = nil, gameLanguage: GameLanguage = .eng) -> PlayGoal {
            let copy = AdviceLanguage.player
            var goal = PlayGoal(title: tasks.first.flatMap { guide?.playerAction($0, gameLanguage: gameLanguage) } ?? action)
            let source = copy.core(sample ? "Sample board" : "Miracle Parade · Check each counter in game.")
            let details = tasks.map { task in
                let translated = copy.usesLocalizedProse ? guide : nil
                let title = translated?.playerTitle(task, gameLanguage: gameLanguage)
                return [task.label(copy: copy, title: title), translated?.playerNote(task) ?? task.note, task.prizes]
                    .filter { !$0.isEmpty }.joined(separator: "\n")
            }
            goal.setNote((details + [source, guide?.offlineNotice(copy: copy)].compactMap { $0 }).joined(separator: "\n"))
            return goal
        }
    }

    public let entries: [Entry]
    private let milestones: [Int: String]
    /// Public names for this read only. Checklist titles and action IDs continue to use English.
    private let displayNames: [Int: (title: String?, action: String?, note: String?)]
    public static let source = URL(string: "https://api.miracleparade.com/v1/datasets/daily-tasks?langs=eng")!

    private var referenceDate: Date?
    public var offlineNotice: String? { Self.notice(referenceDate) }

    public func offlineNotice(copy: AdviceLanguage) -> String? { Self.notice(referenceDate, copy: copy) }

    public func offlineNotice(in passage: PlayerPassage) -> String? {
        referenceDate.map { passage.core("Daily tasks · Saved reference from %@. Check active tasks in game.", passage.date($0)) }
    }

    /// Only confirmed public wording is used as the game's name. Keep the original label separate otherwise.
    public func publishedTitle(_ task: Entry) -> String? { displayNames[task.id]?.title }

    public func publishedAction(_ task: Entry) -> String? { displayNames[task.id]?.action }

    public func playerNote(_ task: Entry) -> String { displayNames[task.id]?.note ?? task.note }

    private static func notice(_ date: Date?, copy: AdviceLanguage = .tool) -> String? {
        date.map { copy.core("Daily tasks · Saved reference from %@. Check active tasks in game.", copy.stamp($0)) }
    }

    public static func load(using reader: CatalogueReader = .shared, language: String = "eng") async throws -> Self {
        let (table, date) = try await reader.rewardGuide(Self.self, from: source, language: language)
        var guide = table
        guide.referenceDate = date
        return guide
    }

    private enum CodingKeys: CodingKey { case sections }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let sections = try container.decode([Section].self, forKey: .sections)
        let language = decoder.userInfo[.gameLanguage] as? String ?? "eng"
        var tasks: [Entry] = []
        var rewards: [Int: String] = [:]
        var names: [Int: (title: String?, action: String?, note: String?)] = [:]
        for section in sections {
            if section.id == "bazaar-first-rewards" {
                for row in section.rows {
                    let prizes = row.prizes(language: language)
                    if let count = row.count, !prizes.isEmpty { rewards[count] = prizes }
                }
            }
            guard let board = Board(rawValue: section.id) else { continue }
            for row in section.rows {
                guard let title = row.task?["eng"], !title.isEmpty,
                      let action = row.goal?["eng"] ?? (board == .mingle ? title : nil), !action.isEmpty else { continue }
                let note = row.note?["eng"] ?? ""
                let sets = row.set.map { [$0] } ?? []
                let prizes = row.prizes(language: language)
                guard !tasks.contains(where: {
                    $0.board == board && $0.sets == sets && $0.title == title && $0.action == action
                        && $0.note == note && $0.prizes == prizes
                }) else { continue }
                if language != "eng" {
                    names[tasks.count] = (row.task?[language], row.goal?[language] ?? (board == .mingle ? row.task?[language] : nil),
                                          row.note?[language])
                }
                tasks.append(Entry(id: tasks.count, board: board, title: title, action: action,
                                   note: note, prizes: prizes,
                                   archiboos: board == .footprints || board == .starter ? row.archiboos : nil,
                                   sets: sets))
            }
        }
        guard !tasks.isEmpty else { throw CatalogueReader.Failure.unavailable }
        entries = tasks
        milestones = rewards
        displayNames = names
    }

    /// Resolve a saved task by its catalogue title, board and overlapping sets. Ambiguous names stay unconfirmed.
    public func playerTitle(_ task: Entry, gameLanguage: GameLanguage) -> String {
        playerLabel(task, original: task.title, gameLanguage: gameLanguage) { $0.title }
    }

    /// The action belongs to the same entry as the title used to match the task.
    public func playerAction(_ task: Entry, gameLanguage: GameLanguage) -> String {
        playerLabel(task, original: task.action, gameLanguage: gameLanguage) { $0.action }
    }

    private func playerLabel(_ task: Entry, original: String, gameLanguage: GameLanguage,
                             value: ((title: String?, action: String?, note: String?)) -> String?) -> String {
        guard gameLanguage != .eng else { return original }
        let matches = entries.filter { $0.overlaps(task.board, title: task.title, sets: task.sets) }
        let translations = Set(matches.compactMap { displayNames[$0.id].flatMap(value) }.filter { !$0.isEmpty })
        if translations.count == 1, let translated = translations.first { return translated }
        return Self.unconfirmedTaskLabel(original, gameLanguage: gameLanguage)
    }

    /// Resolve labels without making a missing public guide prevent access to the saved checklist.
    public static func displayCatalogue(using reader: CatalogueReader = .shared,
                                        gameLanguage: GameLanguage) async throws -> Self? {
        guard gameLanguage != .eng else { return nil }
        do { return try await load(using: reader, language: gameLanguage.rawValue) }
        catch {
            try Task.checkCancellation()
            return nil
        }
    }

    public static func unconfirmedTaskLabel(_ original: String, gameLanguage: GameLanguage) -> String {
        gameLanguage == .eng ? original : AdviceLanguage.player.core("%@ (game name unconfirmed)", original)
    }

    /// Search displayed names and objectives locally. A match says nothing about the player's active boards.
    public func search(_ query: String, on board: Board? = nil, sharedOnly: Bool = false) -> [Entry] {
        let phrase = query.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "’", with: "'")
        let setNumber = phrase.lowercased().hasPrefix("set ") ? Int(phrase.dropFirst(4)) : nil
        let matches = entries.filter { item in
            guard board == nil || board == item.board else { return false }
            if let setNumber { return item.sets.contains(setNumber) }
            let shown = displayNames[item.id]
            return phrase.isEmpty || [item.label, item.action, item.board.rawValue, shown?.title, shown?.action].compactMap { $0 }.contains {
                $0.replacingOccurrences(of: "’", with: "'").localizedCaseInsensitiveContains(phrase)
            }
        }
        guard sharedOnly else { return matches }
        // A task title or set may match only one board. Keep the corresponding counters together.
        let hits = Dictionary(grouping: matches, by: \.action)
        return Self.group(entries).flatMap { activity -> [Entry] in
            guard let matching = hits[activity.action], Set(activity.tasks.map(\.board)).count > 1 else { return [] }
            // A search for Set 3 should include other boards without adding Set 4 on the same board.
            let boards = Set(matching.map(\.board))
            return activity.tasks.filter { !boards.contains($0.board) || matching.contains($0) }
        }
    }

    public func bazaarProgress(completed: Int) -> String {
        guard !milestones.isEmpty else { return "No first Bazaar milestones listed." }
        guard let next = milestones.keys.filter({ $0 > completed }).min(), let prize = milestones[next] else {
            return "You’ve reached the last listed first Bazaar milestone."
        }
        return "First Bazaar · \(next - completed) more to reach \(next) · \(prize)"
    }

    public func bazaarProgress(completed: Int, in passage: PlayerPassage) -> String {
        bazaarProgress(completed: completed, copy: .passage(passage))
    }

    public func bazaarProgress(completed: Int, copy: AdviceLanguage) -> String {
        guard !milestones.isEmpty else { return copy.core("No first Bazaar milestones listed.") }
        guard let next = milestones.keys.filter({ $0 > completed }).min(), let prize = milestones[next] else {
            return copy.core("You’ve reached the last listed first Bazaar milestone.")
        }
        return copy.core("First Bazaar tasks · %@ more to reach %@", copy.number(next - completed), copy.number(next))
            + "\n" + copy.core("Listed reward: %@", prize)
    }

    private func selection(_ ids: [Int]) -> [Entry] {
        var seen = Set<Int>()
        return ids.filter { entries.indices.contains($0) && seen.insert($0).inserted }.map { entries[$0] }
    }

    public func activities(openIDs: [Int]) -> [Activity] {
        Self.group(selection(openIDs))
    }

    /// Keep the player's order on ties. A shared objective is a suggestion, never a completion claim.
    private static func group(_ items: [Entry]) -> [Activity] {
        var groups: [String: [Entry]] = [:]
        var order: [String] = []
        for item in items {
            if groups[item.action] == nil { order.append(item.action) }
            groups[item.action, default: []].append(item)
        }
        return order.map { Activity(action: $0, tasks: groups[$0] ?? []) }
            .sorted { $0.tasks.count > $1.tasks.count }
    }

    /// Entry numbers belong to this saved copy of the table. Never join them to a newer table.
    public struct Checklist: Codable, Equatable, Sendable {
        /// When a screenshot supplies the task, saving it is distinct from seeing it open in game.
        public enum Observation: Codable, Equatable, Sendable {
            case playerConfirmation
            case screenshot(capturedAt: Date?)

            public var note: String? { note(copy: .tool) }

            public func note(copy: AdviceLanguage) -> String? {
                switch self {
                case .playerConfirmation: nil
                case .screenshot(let capturedAt):
                    capturedAt.map { copy.core("Screenshot captured %@.", copy.stamp($0)) }
                        ?? copy.core("Screenshot capture time unknown.")
                }
            }
        }

        public let savedAt: Date
        private let referenceDate: Date?
        public var offlineNotice: String? { offlineNotice(copy: .tool) }

        public func offlineNotice(copy: AdviceLanguage) -> String? {
            let dates = Set(entries.compactMap { $0.reportID == nil ? referenceDate : $0.addedReferenceDate })
            guard !dates.isEmpty else { return nil }
            return dates.sorted().compactMap { DailyGuide.notice($0, copy: copy) }.joined(separator: "\n")
        }
        public private(set) var entries: [Entry]
        public private(set) var completed: Set<Int> = []

        public init(guide: DailyGuide, openIDs: [Int], evidence: String? = nil,
                    observation: Observation? = nil, at date: Date = .now) {
            savedAt = date
            referenceDate = guide.referenceDate
            entries = Self.reportedEntries(guide, openIDs, evidence: evidence, observation: observation)
        }

        public enum ReportError: LocalizedError {
            case invalid, duplicate

            public var errorDescription: String? {
                switch self {
                case .invalid: return "Enter the task title and leave the set blank or use a positive whole number."
                case .duplicate: return "That task is already on this board. Check its set number or reopen the saved counter."
                }
            }
        }

        /// Preserve the age and checkmarks of an existing list. A player title supplies no guide rewards.
        public init(adding title: String, on board: Board, setNumber: Int?, to previous: Self?,
                    evidence: String? = nil, observation: Observation? = nil, at date: Date = .now) throws {
            let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, (setNumber ?? 1) > 0 else { throw ReportError.invalid }
            savedAt = previous?.savedAt ?? date
            referenceDate = previous?.referenceDate
            entries = previous?.entries ?? []
            completed = previous?.completed ?? []
            let sets = setNumber.map { [$0] } ?? []
            guard !entries.contains(where: { $0.overlaps(board, title: name, sets: sets) }) else {
                throw ReportError.duplicate
            }
            entries.append(Entry(id: availableID, board: board, title: name, action: "Check “\(name)” in game.",
                                 note: (observation?.note ?? evidence ?? "Entered by you.") + " Check the objective and rewards in game.", prizes: "",
                                 archiboos: nil, sets: sets, reportID: UUID(), reportedAt: date, observation: observation))
        }

        private var availableID: Int {
            let used = Set(entries.map(\.id))
            var id = 0
            while used.contains(id) { id += 1 }
            return id
        }

        /// Preserve earlier reports, including checked counters and their original guide facts.
        public func addingMissing(from guide: DailyGuide, openIDs: [Int], evidence: String? = nil,
                                  observation: Observation? = nil, confirmingOlderMatches: Bool = false, at date: Date = .now) -> Self {
            var next = self
            for var item in Self.reportedEntries(guide, openIDs, evidence: evidence, observation: observation) {
                let matches = next.entries.filter { $0.overlaps(item.board, title: item.title, sets: item.sets) }
                if let prior = matches.first {
                    if confirmingOlderMatches, matches.count == 1, prior.sets == item.sets {
                        if case .screenshot(let capturedAt) = observation {
                            guard let capturedAt, capturedAt <= date,
                                  capturedAt > (next.lastConfirmed(prior) ?? .distantPast) else { continue }
                        } else if !next.needsRecheck(prior, at: date) {
                            continue
                        }
                        next = next.changing(prior.id, done: false, observation: observation ?? .playerConfirmation, at: date)
                    }
                    continue
                }
                item.id = next.availableID
                item.reportID = UUID()
                item.addedReferenceDate = guide.referenceDate
                item.reportedAt = date
                next.entries.append(item)
            }
            return next
        }

        private static func reportedEntries(_ guide: DailyGuide, _ openIDs: [Int], evidence: String?, observation: Observation?) -> [Entry] {
            let selected = guide.selection(openIDs)
            guard evidence != nil || observation != nil else { return selected }
            return selected.map { item in
                var reported = item
                reported.note = [observation?.note ?? evidence, item.note].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
                reported.observation = observation
                return reported
            }
        }

        /// Removing the last counter clears this plan’s checklist.
        public func removing(_ id: Int) -> Self? {
            var changed = self
            changed.entries.removeAll { $0.id == id }
            changed.completed.remove(id)
            return changed.entries.isEmpty ? nil : changed
        }

        public var open: [Activity] { DailyGuide.group(entries.filter { !completed.contains($0.id) }) }

        /// Old lists fall back to their saved time. Day boundaries follow this device's calendar.
        public func lastReported(_ entry: Entry) -> Date { entry.reportedAt ?? savedAt }

        public func needsRecheck(_ entry: Entry, at date: Date = .now) -> Bool {
            let reported = lastReported(entry)
            return reported > date || !Calendar.current.isDate(reported, inSameDayAs: date)
        }

        public func currentOpen(at date: Date = .now) -> [Activity] {
            DailyGuide.group(entries.filter { !completed.contains($0.id) && !needsRecheck($0, at: date) })
        }

        private func confirmed(_ entry: Entry, since start: Date?, through now: Date) -> Bool {
            guard let start, let stamp = lastConfirmed(entry) else { return false }
            return start <= stamp && stamp <= now
        }

        /// Game-day work uses the actual observation window instead of the device's civil date.
        public func footprints(since start: Date?, through now: Date) -> (open: [Activity], needsRecheck: Bool) {
            let tasks = entries.filter { $0.board == .footprints || $0.board == .starter }
            var recheck = false
            let open = tasks.filter { entry in
                guard confirmed(entry, since: start, through: now) else {
                    recheck = true
                    return false
                }
                return !completed.contains(entry.id)
            }
            return (DailyGuide.group(open), recheck)
        }

        /// A saved counter describes the task board. The gift journal separately describes deliveries.
        public func giftFootprints(since start: Date, through now: Date, copy: AdviceLanguage = .tool) -> [String] {
            entries.compactMap { entry in
                guard entry.board == .footprints || entry.board == .starter else { return nil }
                guard entry.title.caseInsensitiveCompare("Gifts for Neighbors") == .orderedSame ||
                        entry.action.caseInsensitiveCompare("Give gifts to Neighbors") == .orderedSame else { return nil }
                guard confirmed(entry, since: start, through: now) else {
                    return copy.core("Recheck %@ in game for this reset.", entry.label)
                }
                let state = completed.contains(entry.id) ? copy.core("Reported done") : copy.core("Reported open")
                return state + " · " + entry.label
            }
        }

        private func lastConfirmed(_ entry: Entry) -> Date? {
            switch entry.observation {
            case .playerConfirmation: return lastReported(entry)
            case .screenshot(let capturedAt): return capturedAt
            case nil:
                // Earlier builds saved the screenshot timing in the capture note alone.
                if entry.note.hasPrefix("Screenshot capture time unknown.") { return nil }
                if let match = entry.note.prefixMatch(of: #/Screenshot captured ([^ ]+?)\.(?: |$)/#) {
                    return PlanetReading.instant(String(match.1))
                }
                return lastReported(entry)
            }
        }

        /// Counts apply only to tasks the player recorded, never to the full board in game.
        public struct BoardProgress: Identifiable, Equatable, Sendable {
            public let board: Board
            public let recordedToday: Int
            public let checkedToday: Int
            public let toRecheck: Int
            public var id: Board { board }
        }

        public func boardProgress(at date: Date = .now) -> [BoardProgress] {
            let byBoard = Dictionary(grouping: entries, by: \.board)
            return Board.allCases.compactMap { board in
                guard let entries = byBoard[board] else { return nil }
                let today = entries.filter { !needsRecheck($0, at: date) }
                return BoardProgress(board: board, recordedToday: today.count,
                                     checkedToday: today.filter { completed.contains($0.id) }.count,
                                     toRecheck: entries.count - today.count)
            }
        }

        /// Separate previous-day counters from confirmed completion and open work.
        public func statusSummary(at date: Date = .now, language: AdviceLanguage = .tool) -> String {
            let boards = boardProgress(at: date)
            let current = boards.map(\.recordedToday).reduce(0, +)
            let done = boards.map(\.checkedToday).reduce(0, +)
            let old = entries.count - current
            if old == 0 { return language.core("%@ of %@ checked off", done, entries.count) }
            return language.core("%@ checked off · %@ open · %@ to recheck", done, current - done, old)
        }

        /// The row number alone can refer to an unrelated counter after the player replaces the list.
        public func taskID(for entry: Entry) -> String {
            if let reportID = entry.reportID { return reportID.uuidString }
            return String(savedAt.timeIntervalSinceReferenceDate.bitPattern, radix: 36) + "-\(entry.id)"
        }

        /// Describe the saved snapshot even if today's catalogue or the player's boards have changed.
        public var report: String {
            let now = Date.now
            var lines = ["Checklist saved \(savedAt.ISO8601Format()) · \(statusSummary(at: now)).",
                         "Player checkmarks only. Verify these counters in game after a reset."]
            if let offlineNotice { lines.append(offlineNotice) }
            let remaining = currentOpen(at: now)
            for activity in remaining {
                lines.append("Unchecked · \(activity.action)")
                lines += activity.tasks.map {
                    "\($0.details)\nConfirmed open \(lastReported($0).ISO8601Format())\nTask ID \(taskID(for: $0))"
                }
            }
            if remaining.isEmpty, entries.allSatisfy({ completed.contains($0.id) && !needsRecheck($0, at: now) }) {
                lines.append("All selected tasks are checked off.")
            }
            for entry in entries {
                if needsRecheck(entry, at: now) {
                    let previous = completed.contains(entry.id) ? "checked off" : "open"
                    lines.append("Recheck in game · previously \(previous) at \(lastReported(entry).ISO8601Format())\n\(entry.details)\nTask ID \(taskID(for: entry))")
                } else if completed.contains(entry.id) {
                    lines.append("Checked off · \(entry.label) · \(entry.action)\nConfirmed done \(lastReported(entry).ISO8601Format())\nTask ID \(taskID(for: entry))")
                }
            }
            if let rewards = Snowfall.Footprints(remaining, savedAt: savedAt) {
                lines.append(rewards.summary)
            }
            return lines.joined(separator: "\n")
        }

        /// Explain saved checkmarks with the original task descriptions and rewards as source evidence.
        public func playerReport(at now: Date = .now, catalogue: DailyGuide? = nil,
                                 gameLanguage: GameLanguage = .selected) -> String {
            let copy = AdviceLanguage.player
            var lines = [copy.core("Checklist saved %@ · %@.", copy.stamp(savedAt), statusSummary(at: now, language: copy)),
                         copy.core("These are your checkmarks. Recheck the tasks in the game after a reset.")]
            if offlineNotice != nil { lines.append(copy.core("Task descriptions are from the saved guide.")) }
            for entry in entries {
                let previous = completed.contains(entry.id)
                    ? copy.core("Checked off") : copy.core("Open")
                let state = needsRecheck(entry, at: now) ? copy.core("Recheck in game · previously %@", previous) : previous
                let title = catalogue?.playerTitle(entry, gameLanguage: gameLanguage)
                    ?? DailyGuide.unconfirmedTaskLabel(entry.title, gameLanguage: gameLanguage)
                let action = catalogue?.playerAction(entry, gameLanguage: gameLanguage)
                    ?? DailyGuide.unconfirmedTaskLabel(entry.action, gameLanguage: gameLanguage)
                let rewards = entry.prizes.isEmpty ? "" : copy.core("Saved board rewards: “%@”", entry.prizes)
                lines.append([state + " · " + entry.label(copy: copy, title: title), action, rewards,
                              copy.core("Last reported %@", copy.stamp(lastReported(entry)))]
                    .filter { !$0.isEmpty }.joined(separator: "\n"))
            }
            if let rewards = Snowfall.Footprints(currentOpen(at: now), savedAt: savedAt) {
                lines.append(rewards.summary(copy: copy))
            }
            return lines.joined(separator: "\n")
        }

        public func changing(_ id: Int, done: Bool, at date: Date = .now) -> Self {
            changing(id, done: done, observation: .playerConfirmation, at: date)
        }

        /// A dated recheck can cross a game reset without crossing midnight or changing the checkmark.
        public func confirming(_ id: Int, done: Bool, at date: Date) -> Self? {
            guard let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
            if let previous = lastConfirmed(entries[index]) {
                if date < previous { return nil }
                if date == previous { return completed.contains(id) == done ? self : nil }
            }
            return updating(index, done: done, observation: .playerConfirmation, at: date)
        }

        private func changing(_ id: Int, done: Bool, observation: Observation, at date: Date) -> Self {
            guard let index = entries.firstIndex(where: { $0.id == id }) else { return self }
            let newerScreenshot: Bool
            if case .screenshot(let capturedAt) = observation, let capturedAt {
                newerScreenshot = capturedAt > (lastConfirmed(entries[index]) ?? .distantPast)
            } else { newerScreenshot = false }
            let confirmScreenshot = observation == .playerConfirmation && entries[index].observation != .playerConfirmation &&
                (entries[index].observation != nil || entries[index].note.hasPrefix("Screenshot "))
            guard newerScreenshot || confirmScreenshot || done != completed.contains(id) ||
                    needsRecheck(entries[index], at: date) else { return self }
            return updating(index, done: done, observation: observation, at: date)
        }

        private func updating(_ index: Int, done: Bool, observation: Observation, at date: Date) -> Self {
            let id = entries[index].id
            var changed = self
            changed.entries[index].reportedAt = date
            changed.entries[index].observation = observation
            if done { changed.completed.insert(id) }
            else { changed.completed.remove(id) }
            return changed
        }

        var valid: Bool {
            let ids = Set(entries.map(\.id))
            return !entries.isEmpty && ids.count == entries.count && completed.isSubset(of: ids)
                && Set(entries.map { taskID(for: $0) }).count == entries.count
                && entries.allSatisfy { !$0.title.isEmpty && !$0.action.isEmpty }
        }

        public func advice(at date: Date = .now, language: AdviceLanguage = .tool,
                           catalogue: DailyGuide? = nil, gameLanguage: GameLanguage = .eng) -> String? {
            guard let first = currentOpen(at: date).first else {
                return entries.contains { needsRecheck($0, at: date) }
                    ? language.core("Check which saved tasks are still open in game.") : nil
            }
            if language == .player {
                let labels = first.tasks.map {
                    catalogue?.playerTitle($0, gameLanguage: gameLanguage)
                        ?? DailyGuide.unconfirmedTaskLabel($0.title, gameLanguage: gameLanguage)
                }
                let action = first.tasks.first.flatMap { catalogue?.playerAction($0, gameLanguage: gameLanguage) }
                    ?? DailyGuide.unconfirmedTaskLabel(first.action, gameLanguage: gameLanguage)
                return language.core("%@ · %@. From your saved checklist. Check each counter in game. Time needed is unknown.",
                                     action, language.names(labels))
            }
            let names = first.tasks.map(\.label).joined(separator: ", ")
            return "\(first.action) · \(names). From your saved checklist. Check each counter in game. Time needed is unknown."
        }
    }
}
