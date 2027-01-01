import CoreData
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import os

/// Both voices belong to one moment. Reading an agent's note never changes who said what.
public struct MemoryPage: Codable, Equatable, Identifiable, Sendable {
    public enum Voice: String, CaseIterable, Codable, Sendable { case all = "All", player = "Me", agent = "Agent" }
    /// Omitted for ordinary pages, including pages written before ideas were introduced.
    public enum Idea: String, Codable, Sendable { case open = "idea", done = "idea_done" }

    public let id: UUID
    public let recordedAt: Date
    public fileprivate(set) var happenedAt: Date?
    public let title: String
    public fileprivate(set) var playerText: String
    public fileprivate(set) var agentNote: String
    public fileprivate(set) var agentName: String?
    public fileprivate(set) var pictures: [String]
    public fileprivate(set) var correction: String?
    // Older native pages carry the correction but may have no date for it.
    fileprivate var correctedAt: String?
    fileprivate var portableEvent: String?
    public fileprivate(set) var allowsRecall: Bool
    public fileprivate(set) var place: String?
    fileprivate var formerPlaceNames: [String]?
    fileprivate var referencePicture: String?
    public fileprivate(set) var travelingRecipe: TravelingRecipe?
    public fileprivate(set) var travelingInvitation: TravelingInvitation?
    public fileprivate(set) var postcard: TravelingPostcard.Captions?
    /// Words from the saved card, including when its pictures are removed later.
    public fileprivate(set) var keptCardText: String?
    fileprivate var screenshotDraft: Bool?
    /// The goal to link when the player publishes this draft.
    public fileprivate(set) var draftGoalID: UUID?
    public fileprivate(set) var idea: Idea?
    public var isIdea: Bool { idea != nil }
    public var ideaLabel: String? { idea.map { AdviceLanguage.player.core($0 == .done ? "Idea · Done" : "Idea") } }
    /// A title from the screenshot sorter in the player's language. The player's own words stay as written.
    public var playerTitle: String {
        ScreenshotText.Subject.allCases.contains { !title.isEmpty && $0.journalTitle == title }
            ? AdviceLanguage.player.core(title) : title
    }
    public var date: Date { happenedAt ?? recordedAt }

    /// Pictures belong to the moment regardless of the selected voice.
    public func hasBookContent(_ voice: Voice, includingIdea: Bool = false) -> Bool {
        (includingIdea || !isIdea) && (!pictures.isEmpty || (voice != .agent && (!playerText.isEmpty || correction != nil))
            || (voice != .player && !agentNote.isEmpty) || (voice == .all && keptCardText != nil))
    }

    /// Keep a reference attached to the original, even when earlier pictures are removed.
    public var referencePictureIndex: Int? {
        guard !isIdea, place != nil, let referencePicture else { return nil }
        return pictures.firstIndex(of: referencePicture)
    }

    /// Old links and searches follow a deliberate rename within this journal.
    public func hasPlace(named name: String) -> Bool {
        ([place].compactMap { $0 } + (formerPlaceNames ?? []))
            .contains { $0.localizedCaseInsensitiveCompare(name) == .orderedSame }
    }

    /// A preview for the goal editor. A private page starts with a blank plan.
    public func goalDraft() -> PlayGoal {
        guard allowsRecall else { return PlayGoal(title: "") }
        let words = correction ?? playerText
        if isIdea {
            let heading = title.isEmpty ? words.split(whereSeparator: \.isNewline).first.map(String.init) ?? "" : title
            var goal = PlayGoal(title: heading)
            goal.journalPageID = id
            goal.setNote(([AdviceLanguage.player.core("From a journal idea"), place].compactMap { $0 } + [words]).joined(separator: "\n"))
            return goal
        }
        let lines = words.split(maxSplits: 1, whereSeparator: \.isNewline)
        let first = lines.first.map(String.init) ?? ""
        let reference = ["Tracked quest · ", "Quest · ", "Setup checklist · "].contains(where: first.hasPrefix)
        let generatedScreenshotTitle = !pictures.isEmpty && ScreenshotText.Subject.allCases.contains {
            title == $0.rawValue + " · Screenshot"
        }
        let useWords = correction != nil || reference || (generatedScreenshotTitle && !first.isEmpty)
            || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let heading = useWords ? first : title
        var goal = PlayGoal(title: heading)
        goal.journalPageID = id
        let detail = useWords ? lines.dropFirst().joined(separator: "\n") : words
        if reference || title.hasSuffix(" · Screenshot") {
            goal.setNote([captureLabel, detail].filter { !$0.isEmpty }.joined(separator: "\n"))
        } else if !detail.isEmpty {
            goal.setNote(AdviceLanguage.player.core("Journal · %@", date.formatted(date: .abbreviated, time: .omitted)) + "\n" + detail)
        }
        return goal
    }

    /// The player chooses a visible row to follow up on. Its screenshot cannot establish current quest progress.
    public func goalDraft(for quest: ScreenshotText.QuestEntry) -> PlayGoal {
        guard allowsRecall else { return PlayGoal(title: "") }
        let selected = goalDraft()
        if selected.title == "Tracked quest · " + quest.title || selected.title == "Quest · " + quest.title {
            return selected
        }
        var goal = PlayGoal(title: quest.title)
        goal.journalPageID = id
        let copy = AdviceLanguage.player
        goal.setNote([captureLabel, copy.core("Visible quest · %@", quest.area), copy.core("Check the current objective in game.")]
            .joined(separator: "\n"))
        return goal
    }

    private var captureLabel: String {
        let copy = AdviceLanguage.player
        return happenedAt.map { copy.core("Screenshot captured %@", $0.formatted(date: .abbreviated, time: .shortened)) }
            ?? copy.core("Screenshot capture time unknown")
    }

    public var month: Date {
        Calendar.current.dateInterval(of: .month, for: date)?.start ?? date
    }

    public func wouldBeEmpty(removingPictures: Set<Int>, correction: String) -> Bool {
        removingPictures.count == pictures.count && playerText.isEmpty && agentNote.isEmpty && keptCardText == nil &&
        title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        correction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func matches(_ phrase: String, voice: Voice) -> Bool {
        matches(terms: phrase.split(whereSeparator: \.isWhitespace).map(String.init), voice: voice)
    }

    /// Reuse a search's already-separated words across its candidate pages.
    public func matches(terms: [String], voice: Voice) -> Bool {
        let player = [playerText, correction ?? ""]
        if voice == .player && (pictures.isEmpty || keptCardText != nil) && player.allSatisfy({ $0.isEmpty }) { return false }
        if voice == .agent && agentNote.isEmpty { return false }
        if terms.isEmpty { return true }
        var words = [title, playerTitle, place ?? ""] + (formerPlaceNames ?? [])
        if voice != .player { words.append(agentNote) }
        if voice != .agent { words += player }
        if voice == .all, let keptCardText { words.append(keptCardText) }
        return terms.allSatisfy { term in
            words.contains { $0.localizedStandardContains(term) }
        }
    }

    fileprivate func restoringCardAttribution() -> Self {
        guard keptCardText == nil,
              let card = travelingRecipe?.readableCard ?? travelingInvitation?.readableCard ?? postcard?.readableCard
        else { return self }
        var page = self
        page.keptCardText = card
        // Earlier saves copied the full rendered card into the player's words.
        if playerText == card.trimmingCharacters(in: .whitespacesAndNewlines) { page.playerText = "" }
        return page
    }
}

/// A keepsake page retains its source, even if a restored copy elsewhere has the same page ID.
public struct KeepsakePage: Identifiable, Sendable {
    public struct ID: Codable, Hashable, Sendable {
        public let scope: PlayGoalScope
        public let pageID: UUID

        public init(scope: PlayGoalScope, pageID: UUID) {
            self.scope = scope
            self.pageID = pageID
        }
    }

    public let scope: PlayGoalScope
    public let page: MemoryPage
    public var id: ID { ID(scope: scope, pageID: page.id) }

    public init(scope: PlayGoalScope, page: MemoryPage) {
        self.scope = scope
        self.page = page
    }

    public static func chronological(_ journals: [PlayGoalScope: [MemoryPage]]) -> [KeepsakePage] {
        journals.flatMap { scope, pages in pages.map { KeepsakePage(scope: scope, page: $0) } }
            .sorted {
                ($0.page.date, $0.page.recordedAt, $0.page.id.uuidString, $0.sourceOrder)
                    < ($1.page.date, $1.page.recordedAt, $1.page.id.uuidString, $1.sourceOrder)
            }
    }

    /// Pages that can appear in the book review or export before the player chooses which ideas to include.
    public static func eligible(in journals: [PlayGoalScope: [MemoryPage]], includePrivate: Bool,
                                within dates: Range<Date>?, voice: MemoryPage.Voice) -> [KeepsakePage] {
        chronological(journals.mapValues { pages in
            pages.filter { page in
                (includePrivate || page.allowsRecall) && (dates?.contains(page.date) ?? true)
                    && page.hasBookContent(voice, includingIdea: page.isIdea)
            }
        })
    }

    private var sourceOrder: String {
        "\(scope.role?.server ?? "")/\(scope.role?.uid ?? "")/\(scope.journalID?.uuidString ?? "")"
    }
}

/// One local keepsake draft. References are resolved against the journal each time it opens.
public struct KeepsakeDraft: Codable, Equatable, Sendable {
    public var title = ""
    public var voice: MemoryPage.Voice = .all
    public var order: [UUID] = []
    public var omitted = Set<UUID>()
    public var includePrivate = false
    public var chooseDates = false
    public var start = Date.now
    public var end = Date.now
    public var openingWords: String?
    public var scopedOrder: [KeepsakePage.ID]?
    public var scopedOmitted: Set<KeepsakePage.ID>?
    // Optional so drafts written by earlier app versions still decode.
    public var includedIdeas: Set<UUID>?
    public var scopedIncludedIdeas: Set<KeepsakePage.ID>?

    public init() {}

    public mutating func reconcile(with pages: [MemoryPage], includeNew: Bool) {
        let byDate = pages.filter { !$0.isIdea }
            .sorted { ($0.date, $0.id.uuidString) < ($1.date, $1.id.uuidString) }.map(\.id)
        let current = Set(pages.map(\.id))
        let ideas = Set(pages.filter(\.isIdea).map(\.id))
        includedIdeas = (includedIdeas ?? []).intersection(ideas)
        let existing = Set(order)
        let added = byDate.filter { !existing.contains($0) }
        order = order.filter { current.contains($0) && (!ideas.contains($0) || includedIdeas?.contains($0) == true) } + added
        omitted.formIntersection(current)
        if !includeNew { omitted.formUnion(added) }
    }
}

/// One writer for every window. Photos and entries commit together, separate from play plans and readings.
public actor MemoryBook {
    public static let device: MemoryBook = {
        #if targetEnvironment(simulator)
        // A chat receipt and the journal must reopen the same synthetic personal book.
        if let value = ProcessInfo.processInfo.environment["JOURNAL_TEST_CHAT_PAGE"],
           let id = UUID(uuidString: value) {
            return MemoryBook(directory: URL.temporaryDirectory.appendingPathComponent(id.uuidString))
        }
        #endif
        return MemoryBook(directory: .applicationSupportDirectory)
    }()
    public static let portablePictureLimit = 32
    /// Posted with the affected scope when existing material changes or loses recall permission.
    public static let recallDidChange = Notification.Name("PlanetJournal.memoryRecallDidChange")
    /// An open journal can reload after a page or draft changes in its book.
    public static let journalDidChange = Notification.Name("PlanetJournal.memoryJournalDidChange")
    /// Posted after committed page changes, without firing for draft-only writes.
    public static let savedPagesDidChange = Notification.Name("PlanetJournal.savedPagesDidChange")
    public enum Problem: Error { case empty, changed, unavailable, unreadableImage, damaged, placeNameInUse, pictureLimit }
    private let directory: URL
    enum OriginalFileCheckpoint { case installed, referencesRetired }
    private let afterOriginalChange: (@Sendable (OriginalFileCheckpoint) throws -> Void)?
    private var storage: Storage?
    private var revisions: [PlayGoalScope: Int] = [:]

    #if DEBUG
    struct StorageWork: Sendable {
        var decodedIndexBytes = 0
        var encodedIndexBytes = 0
        var readPictureBytes = 0
        var pictureReads = 0
    }

    func measuredStorageWork() throws -> StorageWork { try open().measuredWork() }
    #endif

    /// A live chat should discard context built from pages that have since been changed or removed.
    public func revision(in scope: PlayGoalScope) -> Int { revisions[scope, default: 0] }

    private func invalidateRecall(in scope: PlayGoalScope) {
        revisions[scope, default: 0] += 1
        NotificationCenter.default.post(name: Self.recallDidChange, object: scope)
    }

    /// This preference belongs to this installation and book, never to an imported page.
    public func writesAlong(in scope: PlayGoalScope) throws -> Bool {
        try open().writesAlong(scope)
    }

    public func setWriteAlong(_ enabled: Bool, in scope: PlayGoalScope) throws {
        try open().setWriteAlong(enabled, in: scope)
        revisions[scope, default: 0] += 1
    }

    public func keepsake(in scope: PlayGoalScope, allJournals: Bool = false) throws -> KeepsakeDraft? {
        try open().setting(KeepsakeDraft.self, key: allJournals ? "keepsake-all" : "keepsake",
                           in: allJournals ? .personal : scope)
    }

    /// Only replace the version this editor opened. Backups and assistant recall read separate rows.
    public func keepKeepsake(_ draft: KeepsakeDraft?, replacing previous: KeepsakeDraft?, in scope: PlayGoalScope,
                             allJournals: Bool = false) throws {
        let store = try open()
        let destination = allJournals ? .personal : scope
        let key = allJournals ? "keepsake-all" : "keepsake"
        guard try store.setting(KeepsakeDraft.self, key: key, in: destination) == previous else { throw Problem.changed }
        if let draft {
            guard draft.start <= draft.end else { throw Problem.changed }
            if allJournals {
                let order = draft.scopedOrder ?? []
                let ids = Set(order)
                guard ids.count == order.count, (draft.scopedOmitted ?? []).isSubset(of: ids) else { throw Problem.changed }
                if previous == nil, try !order.contains(where: { try store.page($0.pageID, in: $0.scope) != nil }) {
                    throw Problem.changed
                }
            } else {
                let ids = Set(draft.order)
                guard ids.count == draft.order.count, draft.omitted.isSubset(of: ids) else { throw Problem.changed }
                if previous == nil, try !store.read(scope).contains(where: { ids.contains($0.id) }) {
                    throw Problem.changed
                }
            }
        }
        try store.writeSetting(draft, key: key, in: destination)
    }

    public func landmarks(in scope: PlayGoalScope) throws -> [JournalLandmark] {
        let store = try open()
        return try JournalLandmark.arrange(store.read(scope), using: store.setting([[UUID]].self, key: "landmarks", in: scope) ?? [])
    }

    /// Keep landmark placement local to the selected book. Refuse an order based on a stale set of places.
    public func arrangeLandmarks(_ names: [String], matching previous: [String], in scope: PlayGoalScope) throws -> [JournalLandmark] {
        let current = try landmarks(in: scope)
        guard current.map(\.name) == previous, names.count == previous.count, Set(names) == Set(previous) else {
            throw Problem.changed
        }
        let byName = Dictionary(uniqueKeysWithValues: current.map { ($0.name, $0) })
        let arranged = names.compactMap { byName[$0] }
        try open().writeSetting(arranged.map { $0.pages.map(\.id) }, key: "landmarks", in: scope)
        return arranged
    }

    private static func normalizedCaption(_ words: String) -> String {
        words.lowercased().replacingOccurrences(of: "’", with: "'")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Only a leading instruction counts. “Remember this?” is a question about a past moment.
    public static func requestsMemory(_ words: String) -> Bool {
        guard !declinesMemory(words) else { return false }
        let text = normalizedCaption(words)
        return ["remember this", "please remember this", "merk dir das", "bitte merk dir das"].contains { command in
            guard text.hasPrefix(command) else { return false }
            let rest = text.dropFirst(command.count).drop(while: \.isWhitespace)
            guard let next = rest.first else { return true }
            return ".!:,—–-".contains(next)
        }
    }

    /// A direct refusal in the caption wins even when an image looks like a milestone.
    public static func declinesMemory(_ words: String) -> Bool {
        let text = normalizedCaption(words)
        let refusals = ["don't remember", "dont remember", "do not remember", "don't save", "dont save",
                        "do not save", "don't write", "do not write", "don't keep", "do not keep", "just look",
                        "no journal", "not for the journal", "off the record", "keep this private", "no memory",
                        "nicht merken", "nicht speichern", "nicht aufschreiben", "nur anschauen",
                        "merk dir das nicht", "speicher das nicht", "don't actually save", "don't log", "never save"]
        return refusals.contains { text.contains($0) }
    }

    /// A question about a previous picture should not create another copy of it.
    public static func permitsAutomaticPage(_ words: String) -> Bool {
        let text = normalizedCaption(words)
        return !declinesMemory(words) && !["remember this?", "remember this ?", "do you remember", "erinnerst du dich"].contains {
            text.hasPrefix($0)
        }
    }

    /// Recheck the current choice inside the same actor turn that commits the original and observation.
    public func writeAlong(id: UUID, in scope: PlayGoalScope, revision: Int, playerText: String,
                           picture: Data, observation: String) throws -> MemoryPage? {
        guard revisions[scope, default: 0] == revision, Self.permitsAutomaticPage(playerText),
              !observation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              try writesAlong(in: scope), try !containsOriginal(picture, in: scope) else { return nil }
        return try save(id: id, in: scope, playerText: playerText, agentNote: observation, pictures: [picture],
                        happenedAt: ScreenshotText.captureTime(picture))
    }

    /// Capture the journal revision only when this original is eligible for automatic scene filing.
    public func sceneFilingRevision(for picture: Data, in scope: PlayGoalScope) throws -> Int? {
        guard try writesAlong(in: scope), try !containsOriginal(picture, in: scope) else { return nil }
        return revisions[scope, default: 0]
    }

    /// Recheck after image analysis, since Write along or the journal may have changed.
    public func keepScene(_ picture: Data, in scope: PlayGoalScope, revision: Int,
                          observation: String, captured: Date?, place: String? = nil) throws -> MemoryPage? {
        guard revisions[scope, default: 0] == revision,
              !observation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              try sceneFilingRevision(for: picture, in: scope) == revision else { return nil }
        return try save(id: UUID(), in: scope, agentNote: observation, pictures: [picture], happenedAt: captured, place: place)
    }

    private func containsOriginal(_ picture: Data, in scope: PlayGoalScope) throws -> Bool {
        let key = Self.digest(picture)
        // Check the whole local book, including pages and drafts the assistant cannot recall.
        return try pages(in: scope).contains { $0.pictures.contains(key) }
            || drafts(in: scope).contains { $0.pictures.contains(key) }
    }

    /// Keep the evidence for an imported inventory grid locally, once per book.
    /// The caller can still review or remove the page using the ordinary journal controls.
    public func keepInventoryOriginal(_ picture: Data, in scope: PlayGoalScope, captured: Date?,
                                      place: String?) throws -> MemoryPage {
        let key = Self.digest(picture)
        if let page = try pages(in: scope).first(where: { $0.pictures.contains(key) }) { return page }
        return try save(id: UUID(), in: scope, title: ScreenshotText.Subject.inventory.journalTitle,
                        pictures: [picture], happenedAt: captured, allowsRecall: false, place: place)
    }

    public init(directory: URL) {
        self.directory = directory
        afterOriginalChange = nil
    }

    init(directory: URL, afterOriginalChange: @escaping @Sendable (OriginalFileCheckpoint) throws -> Void) {
        self.directory = directory
        self.afterOriginalChange = afterOriginalChange
    }

    private func open() throws -> Storage {
        if let storage { return storage }
        let store = try Storage(directory: directory, afterOriginalChange: afterOriginalChange)
        storage = store
        if afterOriginalChange == nil {
            Task(priority: .background) { [weak self] in
                await self?.recoverOriginalFiles()
            }
        }
        return store
    }

    func recoverOriginalFiles() {
        storage?.recoverOriginalFiles()
    }

    /// The local player can always read their own private pages.
    public func pages(in scope: PlayGoalScope) throws -> [MemoryPage] {
        try open().read(scope)
    }

    /// Find saved books for a derived index without decoding their pages or enumerating picture rows in Swift.
    public func savedPageScopes() throws -> [PlayGoalScope] {
        try open().savedPageScopes()
    }

    /// Read one current page by ID. Assistant callers must respect the current recall choice.
    public func page(_ id: UUID, in scope: PlayGoalScope, forAssistant: Bool) throws -> MemoryPage? {
        guard let page = try open().page(id, in: scope), !forAssistant || page.allowsRecall else { return nil }
        return page
    }

    /// The assistant cannot request a different visibility or a cached version.
    public func recall(_ query: String, in scope: PlayGoalScope, ideasOnly: Bool = false) throws -> [MemoryPage] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return try pages(in: scope).filter {
            $0.allowsRecall && $0.isIdea == ideasOnly && $0.matches(terms: terms, voice: .all)
        }
    }

    @discardableResult
    public func save(id: UUID, in scope: PlayGoalScope, title: String = "", playerText: String = "",
                     agentNote: String = "", agentName: String = "Sprout", pictures: [Data] = [], happenedAt: Date? = nil,
                     allowsRecall: Bool = true, place: String? = nil, travelingRecipe: TravelingRecipe? = nil,
                     travelingInvitation: TravelingInvitation? = nil, postcard: TravelingPostcard.Captions? = nil,
                     requireNew: Bool = false, idea: MemoryPage.Idea? = nil) throws -> MemoryPage {
        let words = playerText.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = agentNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let card = travelingRecipe?.readableCard ?? travelingInvitation?.readableCard ?? postcard?.readableCard
        guard !words.isEmpty || !note.isEmpty || !pictures.isEmpty || card != nil else { throw Problem.empty }
        let (identifiers, originals) = try Self.preparePictures(pictures)
        let store = try open()
        var pages = try store.read(scope)
        let existing = pages.first { $0.id == id }
        let currentPlace = place.map { Self.placePage(named: $0, in: pages)?.place ?? $0 }
        let page = MemoryPage(id: id, recordedAt: existing?.recordedAt ?? Date(), happenedAt: happenedAt,
                              title: title, playerText: words, agentNote: note, agentName: note.isEmpty ? nil : agentName,
                              pictures: identifiers,
                              correction: existing?.correction, correctedAt: existing?.correctedAt,
                              portableEvent: existing?.portableEvent, allowsRecall: allowsRecall, place: currentPlace ?? existing?.place,
                              formerPlaceNames: existing?.formerPlaceNames, referencePicture: existing?.referencePicture,
                              travelingRecipe: travelingRecipe ?? existing?.travelingRecipe,
                              travelingInvitation: travelingInvitation ?? existing?.travelingInvitation,
                              postcard: postcard, keptCardText: card ?? existing?.keptCardText, idea: idea)
        if let existing {
            guard !requireNew, existing == page else { throw Problem.changed }
            return existing
        }
        // A newly saved page preceded existing pages with the same date in the stable sort.
        let insertion = pages.firstIndex { $0.date <= page.date } ?? pages.endIndex
        pages.insert(page, at: insertion)
        try store.write(pages, in: scope, adding: originals)
        return page
    }

    public func savePostcard(_ card: TravelingPostcard, id: UUID, in scope: PlayGoalScope) throws -> MemoryPage {
        let pictures = [card.front.picture, card.reply?.picture].compactMap { $0 }
        return try save(id: id, in: scope, title: AdviceLanguage.player.core("Traveling postcard"),
                        pictures: pictures, allowsRecall: false, postcard: card.captions)
    }

    public func openPostcard(on page: MemoryPage, in scope: PlayGoalScope) throws -> TravelingPostcard {
        guard try self.page(page.id, in: scope, forAssistant: false) == page, let captions = page.postcard,
              page.pictures.count == (captions.reply == nil ? 1 : 2) else { throw Problem.changed }
        let front = try TravelingPostcard.Side(bytes: original(page.pictures[0], in: scope), caption: captions.front)
        let reply = try captions.reply.map { try TravelingPostcard.Side(bytes: original(page.pictures[1], in: scope), caption: $0) }
        return TravelingPostcard(front: front, reply: reply)
    }

    /// Drafts use a separate index, never searched by an assistant or included in a backup.
    public func drafts(in scope: PlayGoalScope) throws -> [MemoryPage] {
        try open().read(scope, item: "drafts")
    }

    /// Recover only an unambiguous single-picture draft made in the importer for this place.
    public func screenshotDraft(for original: Data, in scope: PlayGoalScope, place: String?) throws -> MemoryPage? {
        let key = Self.digest(original)
        let candidates = try drafts(in: scope).filter {
            $0.screenshotDraft == true && $0.pictures == [key] && $0.place == place
        }
        return candidates.count == 1 ? candidates.first : nil
    }

    /// Pass nil for unchanged pictures. Editing words needn't decode or rewrite the originals.
    public func keepDraft(id: UUID, replacing prior: MemoryPage?, in scope: PlayGoalScope,
                          title: String = "", playerText: String = "", agentNote: String = "",
                          agentName: String = "Sprout", pictures: [Data]? = nil,
                          happenedAt: Date? = nil, allowsRecall: Bool = true, place: String? = nil,
                          fromScreenshot: Bool = false, idea: Bool? = nil, goalID: UUID? = nil) throws -> MemoryPage {
        var drafts = try self.drafts(in: scope)
        guard drafts.first(where: { $0.id == id }) == prior,
              try page(id, in: scope, forAssistant: false) == nil else { throw Problem.changed }
        let (keys, originals) = try pictures.map(Self.preparePictures) ?? (prior?.pictures ?? [], [:])
        let selectedPlace = place == nil ? prior?.place : place.flatMap { $0.isEmpty ? nil : $0 }
        let selectedIdea: MemoryPage.Idea? = idea == nil ? prior?.idea : (idea == true ? .open : nil)
        let draft = MemoryPage(id: id, recordedAt: Date(), happenedAt: happenedAt, title: title,
                               playerText: playerText, agentNote: agentNote, agentName: agentNote.isEmpty ? nil : agentName,
                               pictures: keys, correction: nil, allowsRecall: allowsRecall,
                               place: selectedPlace,
                               screenshotDraft: fromScreenshot ? true : prior?.screenshotDraft,
                               draftGoalID: goalID ?? prior?.draftGoalID,
                               idea: selectedIdea)
        drafts.removeAll { $0.id == id }
        drafts.insert(draft, at: 0)
        let removed = pictures == nil ? Set<String>() : Set(prior?.pictures ?? [])
        try open().write(nil, in: scope, adding: originals, removing: removed, drafts: drafts)
        return draft
    }

    public func draftPictures(_ draft: MemoryPage, in scope: PlayGoalScope) throws -> [Data] {
        guard try drafts(in: scope).contains(draft) else { throw Problem.changed }
        return try draft.pictures.map { try original($0, in: scope) }
    }

    public func discardDraft(_ draft: MemoryPage, in scope: PlayGoalScope) throws {
        var current = try drafts(in: scope)
        guard let index = current.firstIndex(of: draft) else { throw Problem.changed }
        current.remove(at: index)
        try open().write(nil, in: scope, removing: Set(draft.pictures), drafts: current)
    }

    /// Publish the page and retire the exact draft in one transaction, even if the app closes.
    public func finishDraft(_ draft: MemoryPage, in scope: PlayGoalScope) throws -> MemoryPage {
        var unfinished = try drafts(in: scope)
        var current = try pages(in: scope)
        guard unfinished.contains(draft), !current.contains(where: { $0.id == draft.id }) else { throw Problem.changed }
        let words = draft.playerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty || !draft.agentNote.isEmpty || !draft.pictures.isEmpty else { throw Problem.empty }
        for key in Set(draft.pictures) { _ = try original(key, in: scope) }
        let currentPlace = draft.place.flatMap { Self.placePage(named: $0, in: current) }
        let page = MemoryPage(id: draft.id, recordedAt: Date(), happenedAt: draft.happenedAt, title: draft.title,
                              playerText: words, agentNote: draft.agentNote, agentName: draft.agentName,
                              pictures: draft.pictures, correction: nil, allowsRecall: draft.allowsRecall,
                              place: currentPlace?.place ?? draft.place, idea: draft.idea)
        current.append(page)
        current.sort { $0.date > $1.date }
        unfinished.removeAll { $0.id == draft.id }
        try open().write(current, in: scope, drafts: unfinished)
        return page
    }

    /// A slow model result can only annotate the exact eligible page it saw.
    public func annotate(_ page: MemoryPage, in scope: PlayGoalScope, note: String) throws -> MemoryPage {
        var current = try pages(in: scope)
        guard page.allowsRecall, page.agentNote.isEmpty, let index = current.firstIndex(of: page)
        else { throw Problem.changed }
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw Problem.empty }
        current[index].agentNote = trimmed
        current[index].agentName = "Sprout"
        try open().write(current, in: scope)
        invalidateRecall(in: scope)
        return current[index]
    }

    /// Append to the exact page the player reviewed, preserving its words, date and recall choice.
    /// The page and all new originals commit together, even when another window has edited the book.
    public func addPictures(_ pictures: [Data], to page: MemoryPage, in scope: PlayGoalScope) throws -> MemoryPage {
        var current = try pages(in: scope)
        guard let index = current.firstIndex(of: page) else { throw Problem.changed }
        let (keys, originals) = try Self.preparePictures(pictures)
        var seen = Set(page.pictures)
        let added = keys.filter { seen.insert($0).inserted }
        guard !added.isEmpty else { return page }
        let all = page.pictures + added
        guard all.count <= Self.portablePictureLimit else { throw Problem.pictureLimit }
        let bytes = try all.map { key in
            if let data = originals[key] { return data }
            return try original(key, in: scope)
        }
        guard Self.withinPictureLimits(bytes) else { throw Problem.pictureLimit }
        current[index].pictures = all
        try open().write(current, in: scope, adding: originals)
        if page.allowsRecall { invalidateRecall(in: scope) }
        return current[index]
    }

    public enum ReferencePictureEdit: Sendable { case keep, clear, select(Int) }

    /// Carry the reviewed version through edits so another window cannot silently replace a correction.
    @discardableResult
    public func revise(_ page: MemoryPage, in scope: PlayGoalScope, correction: String,
                       allowsRecall: Bool, removingPictures: Set<Int> = [],
                       firstWords: String = "", happenedAt: Date? = nil, place: String? = nil,
                       referencePicture: ReferencePictureEdit = .keep) throws -> MemoryPage {
        var current = try pages(in: scope)
        guard let index = current.firstIndex(of: page) else { throw Problem.changed }
        let trimmed = correction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard removingPictures.isSubset(of: page.pictures.indices) else { throw Problem.changed }
        let kept = page.pictures.indices.filter { !removingPictures.contains($0) }
        let words = firstWords.trimmingCharacters(in: .whitespacesAndNewlines)
        if !words.isEmpty {
            guard page.playerText.isEmpty else { throw Problem.changed }
            current[index].playerText = words
        }
        if let happenedAt, happenedAt != page.happenedAt {
            current[index].happenedAt = happenedAt
            current[index].portableEvent = nil
        }
        if let place {
            let name = place.trimmingCharacters(in: .whitespacesAndNewlines)
            let listed = Self.placePage(named: name, in: current)
            let selected = name.isEmpty ? nil : listed?.place ?? name
            if selected != current[index].place {
                current[index].place = selected
                current[index].formerPlaceNames = nil
            }
        }
        guard !current[index].wouldBeEmpty(removingPictures: removingPictures, correction: trimmed) else { throw Problem.empty }
        current[index].pictures = kept.map { page.pictures[$0] }
        if !removingPictures.isEmpty { current[index].postcard = nil }
        switch referencePicture {
        case .keep: break
        case .clear: current[index].referencePicture = nil
        case let .select(picture):
            guard kept.contains(picture), current[index].place != nil else { throw Problem.changed }
            current[index].referencePicture = page.pictures[picture]
        }
        if current[index].referencePictureIndex == nil { current[index].referencePicture = nil }
        let correction = trimmed.isEmpty ? nil : trimmed
        if correction != page.correction {
            current[index].correction = correction
            current[index].correctedAt = correction == nil ? nil : PortableJournalPage.timestamp(.now)
        }
        current[index].allowsRecall = allowsRecall
        let updated = current[index]
        if updated.date != page.date { current.sort { $0.date > $1.date } }
        try open().write(current, in: scope, removing: Set(removingPictures.map { page.pictures[$0] }))
        invalidateRecall(in: scope)
        return updated
    }

    /// Change the status of an exact idea while leaving its entry and originals in place.
    public func setIdeaDone(_ page: MemoryPage, in scope: PlayGoalScope, done: Bool) throws -> MemoryPage {
        var current = try pages(in: scope)
        guard page.isIdea, let index = current.firstIndex(of: page) else { throw Problem.changed }
        current[index].idea = done ? .done : .open
        try open().write(current, in: scope)
        invalidateRecall(in: scope)
        return current[index]
    }

    private static func placePage(named name: String, in pages: [MemoryPage]) -> MemoryPage? {
        pages.first { $0.place?.localizedCaseInsensitiveCompare(name) == .orderedSame }
            ?? pages.first { $0.hasPlace(named: name) }
    }

    /// Rename the place across every page in this book in one write.
    public func renamePlace(_ name: String, to proposedName: String, in scope: PlayGoalScope) throws {
        let updatedName = proposedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !updatedName.isEmpty else { throw Problem.empty }
        var current = try pages(in: scope)
        let affected = Set(current.indices.filter { current[$0].place?.localizedCaseInsensitiveCompare(name) == .orderedSame })
        guard !affected.isEmpty else { throw Problem.changed }
        guard affected.contains(where: { current[$0].place != updatedName }) else { return }
        let conflicts = current.indices.contains { index in
            !affected.contains(index) && current[index].hasPlace(named: updatedName)
        }
        guard !conflicts else { throw Problem.placeNameInUse }
        for index in affected {
            guard let previous = current[index].place, previous != updatedName else { continue }
            var history = current[index].formerPlaceNames ?? []
            if previous.localizedCaseInsensitiveCompare(updatedName) != .orderedSame {
                history.removeAll { $0.localizedCaseInsensitiveCompare(updatedName) == .orderedSame }
                history.append(previous)
            }
            current[index].place = updatedName
            current[index].formerPlaceNames = history.isEmpty ? nil : history
        }
        try open().write(current, in: scope)
        invalidateRecall(in: scope)
    }

    /// Resolve a one-based picture reference against the current book, including later privacy changes.
    public func recalledPicture(on id: UUID, number: Int, in scope: PlayGoalScope) throws -> Data {
        guard let page = try self.page(id, in: scope, forAssistant: true),
              number > 0, number <= page.pictures.count else { throw Problem.unavailable }
        return try original(page.pictures[number - 1], in: scope)
    }

    public func picture(_ key: String, on page: MemoryPage, in scope: PlayGoalScope,
                        forAssistant: Bool) throws -> Data {
        guard page.pictures.contains(key), !forAssistant || page.allowsRecall,
              try self.page(page.id, in: scope, forAssistant: forAssistant) == page else { throw Problem.unavailable }
        return try original(key, in: scope)
    }

    /// Decode at the requested display size off the main thread. The original is the only stored image.
    public func thumbnail(_ key: String, on page: MemoryPage, in scope: PlayGoalScope, pixels: Int = 480) throws -> CGImage {
        try Task.checkCancellation()
        let data = try picture(key, on: page, in: scope, forAssistant: false)
        return try Self.preview(data, pixels: pixels)
    }

    private func original(_ key: String, in scope: PlayGoalScope) throws -> Data {
        let data = try open().picture(key, in: scope)
        guard Self.digest(data) == key else { throw Problem.damaged }
        return data
    }

    public func forget(_ page: MemoryPage, in scope: PlayGoalScope) throws {
        var current = try pages(in: scope)
        guard let index = current.firstIndex(of: page) else { throw Problem.changed }
        current.remove(at: index)
        try open().write(current, in: scope, removing: Set(page.pictures))
        invalidateRecall(in: scope)
    }

    /// Move the reviewed page and its originals in one transaction. Existing goal links follow the move.
    public func move(_ page: MemoryPage, from source: PlayGoalScope, to destination: PlayGoalScope) throws {
        guard source != destination else { return }
        var sourcePages = try pages(in: source)
        var destinationPages = try pages(in: destination)
        guard let index = sourcePages.firstIndex(of: page),
              !destinationPages.contains(where: { $0.id == page.id }),
              try !drafts(in: destination).contains(where: { $0.id == page.id }) else { throw Problem.changed }
        var pictures: [String: Data] = [:]
        for key in Set(page.pictures) { pictures[key] = try original(key, in: source) }
        sourcePages.remove(at: index)
        destinationPages.append(page)
        destinationPages.sort { $0.date > $1.date }
        try open().move(page.id, from: source, sourcePages: sourcePages,
                        to: destination, destinationPages: destinationPages, pictures: pictures)
        invalidateRecall(in: source)
        invalidateRecall(in: destination)
    }

    public struct LinkedPage: Identifiable, Sendable {
        public let scope: PlayGoalScope
        public let page: MemoryPage
        public var id: UUID { page.id }
    }

    /// Follow the recorded move of this page without searching other journals by ID.
    public func linkedPage(_ id: UUID, from source: PlayGoalScope, forAssistant: Bool = true) throws -> LinkedPage? {
        let store = try open()
        var scope = source
        var checked = Set<PlayGoalScope>()
        while checked.insert(scope).inserted {
            if let page = try store.page(id, in: scope) {
                return !forAssistant || page.allowsRecall ? LinkedPage(scope: scope, page: page) : nil
            }
            guard let destination = try store.moveDestination(id, from: scope) else { return nil }
            scope = destination
        }
        return nil
    }

    public func clear(_ scope: PlayGoalScope, matching reviewed: [MemoryPage], drafts reviewedDrafts: [MemoryPage] = []) throws {
        guard try pages(in: scope) == reviewed, try drafts(in: scope) == reviewedDrafts else { throw Problem.changed }
        try open().write([], in: scope, removing: Set((reviewed + reviewedDrafts).flatMap(\.pictures)), drafts: [], clearSettings: true)
        invalidateRecall(in: scope)
    }

    private static func preparePictures(_ pictures: [Data]) throws -> ([String], [String: Data]) {
        var originals: [String: Data] = [:]
        let keys = try pictures.map { bytes in
            try validateImage(bytes)
            let key = digest(bytes)
            originals[key] = bytes
            return key
        }
        return (keys, originals)
    }

    private static func validateImage(_ bytes: Data) throws {
        _ = try preview(bytes, pixels: 64)
    }

    /// Decode a small, oriented preview without saving a picture into the journal.
    public static func preview(_ bytes: Data, pixels: Int) throws -> CGImage {
        try preview(CGImageSourceCreateWithData(bytes as CFData, nil), pixels: pixels)
    }

    private static func preview(_ imageSource: CGImageSource?, pixels: Int) throws -> CGImage {
        guard let source = imageSource,
              CGImageSourceGetStatus(source) == .statusComplete,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels
              ] as CFDictionary) else { throw Problem.unreadableImage }
        return image
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The book index contains only words and references. Load original bytes on demand.
    // The context and its in-memory view are used only inside performAndWait.
    // No managed object escapes that queue. Core Data cannot express that guarantee to Swift.
    private final class Storage: @unchecked Sendable {
        private let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        private let restoredOriginals: URL
        private let afterOriginalChange: (@Sendable (OriginalFileCheckpoint) throws -> Void)?
        // A separate book key keeps the launch lookup on the existing (book, item) index.
        private static let cleanupBook = "original-cleanup"
        private static let log = Logger(subsystem: "com.wolfsblvt.petitplanet", category: "JournalOriginals")
        // Existing payloads are complete, ImageIO-readable originals. This tag identifies a
        // file reference without changing the Core Data model or migrating those originals.
        private static let fileReference = Data("petit-original:".utf8)
        // One active book is enough for the journal and its visible pictures. Never cache originals here.
        private struct OpenBook {
            let scope: PlayGoalScope
            let pages: [MemoryPage]
            let positions: [UUID: Int]

            init(_ scope: PlayGoalScope, pages: [MemoryPage]) {
                self.scope = scope
                self.pages = pages
                positions = Dictionary(pages.enumerated().map { ($0.element.id, $0.offset) },
                                       uniquingKeysWith: { first, _ in first })
            }
        }
        private var openBook: OpenBook?

        #if DEBUG
        private var work = StorageWork()

        func measuredWork() -> StorageWork { context.performAndWait { work } }
        #endif

        init(directory: URL, afterOriginalChange: (@Sendable (OriginalFileCheckpoint) throws -> Void)?) throws {
            let folder = directory.appendingPathComponent("PlanetJournal", isDirectory: true)
            restoredOriginals = folder.appendingPathComponent("RestoredOriginals", isDirectory: true)
            self.afterOriginalChange = afterOriginalChange
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let entity = NSEntityDescription()
            entity.name = "MemoryRecord"
            entity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
            let fields: [(String, NSAttributeType)] = [("book", .stringAttributeType), ("item", .stringAttributeType),
                                                       ("payload", .binaryDataAttributeType)]
            entity.properties = fields.map { name, type in
                let field = NSAttributeDescription()
                field.name = name
                field.attributeType = type
                field.isOptional = false
                return field
            }
            entity.uniquenessConstraints = [["book", "item"]]
            let model = NSManagedObjectModel()
            model.entities = [entity]
            let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
            try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil,
                                               at: folder.appendingPathComponent("pages.sqlite"), options: nil)
            context.performAndWait { context.persistentStoreCoordinator = coordinator }
        }

        private func bookKey(_ scope: PlayGoalScope) throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return try encoder.encode(scope).base64EncodedString()
        }

        private func row(_ scope: PlayGoalScope, _ item: String, create: Bool = false) throws -> NSManagedObject? {
            try row(book: bookKey(scope), item, create: create)
        }

        private func row(book: String, _ item: String, create: Bool = false) throws -> NSManagedObject? {
            let request = NSFetchRequest<NSManagedObject>(entityName: "MemoryRecord")
            request.predicate = NSPredicate(format: "book == %@ AND item == %@", book, item)
            request.fetchLimit = 1
            if let found = try context.fetch(request).first { return found }
            guard create else { return nil }
            let record = NSEntityDescription.insertNewObject(forEntityName: "MemoryRecord", into: context)
            record.setValue(book, forKey: "book")
            record.setValue(item, forKey: "item")
            return record
        }

        func writesAlong(_ scope: PlayGoalScope) throws -> Bool {
            try context.performAndWait { try row(scope, "quiet") == nil }
        }

        func setWriteAlong(_ enabled: Bool, in scope: PlayGoalScope) throws {
            try context.performAndWait {
                defer { context.reset() }
                if enabled {
                    if let quiet = try row(scope, "quiet") { context.delete(quiet) }
                } else {
                    try row(scope, "quiet", create: true)?.setValue(Data([1]), forKey: "payload")
                }
                try context.save()
            }
        }

        func setting<Value: Decodable>(_ type: Value.Type, key: String, in scope: PlayGoalScope) throws -> Value? {
            try context.performAndWait {
                guard let record = try row(scope, key) else { return nil }
                guard let bytes = record.value(forKey: "payload") as? Data else { throw Problem.damaged }
                return try JSONDecoder().decode(type, from: bytes)
            }
        }

        func writeSetting<Value: Encodable>(_ value: Value?, key: String, in scope: PlayGoalScope) throws {
            try context.performAndWait {
                defer { context.reset() }
                if let value {
                    try row(scope, key, create: true)?.setValue(JSONEncoder().encode(value), forKey: "payload")
                } else if let record = try row(scope, key) {
                    context.delete(record)
                }
                try context.save()
            }
        }

        func read(_ scope: PlayGoalScope, item: String = "pages") throws -> [MemoryPage] {
            try context.performAndWait { try readIndex(scope, item) }
        }

        func savedPageScopes() throws -> [PlayGoalScope] {
            try context.performAndWait {
                let request = NSFetchRequest<NSDictionary>(entityName: "MemoryRecord")
                request.resultType = .dictionaryResultType
                request.propertiesToFetch = ["book"]
                request.predicate = NSPredicate(format: "item == %@", "pages")
                return try context.fetch(request).map { record in
                    guard let key = record["book"] as? String, let data = Data(base64Encoded: key) else {
                        throw Problem.damaged
                    }
                    return try JSONDecoder().decode(PlayGoalScope.self, from: data)
                }
            }
        }

        func page(_ id: UUID, in scope: PlayGoalScope) throws -> MemoryPage? {
            try context.performAndWait {
                _ = try readIndex(scope, "pages")
                guard let openBook, let index = openBook.positions[id] else { return nil }
                return openBook.pages[index]
            }
        }

        private func readIndex(_ scope: PlayGoalScope, _ item: String) throws -> [MemoryPage] {
            if item == "pages", let openBook, openBook.scope == scope { return openBook.pages }
            var pages: [MemoryPage] = []
            if let index = try row(scope, item) {
                guard let bytes = index.value(forKey: "payload") as? Data else { throw Problem.damaged }
                pages = try JSONDecoder().decode([MemoryPage].self, from: bytes).map { $0.restoringCardAttribution() }
                // The decoded view is sufficient. Do not retain the encoded payload too.
                context.refresh(index, mergeChanges: false)
                #if DEBUG
                work.decodedIndexBytes += bytes.count
                #endif
            }
            if item == "pages" { openBook = OpenBook(scope, pages: pages) }
            return pages
        }

        func picture(_ key: String, in scope: PlayGoalScope) throws -> Data {
            try context.performAndWait {
                guard let record = try row(scope, key), let bytes = record.value(forKey: "payload") as? Data else {
                    throw Problem.unavailable
                }
                // Release the managed copy before the next original, even during one long export.
                if !record.hasChanges { context.refresh(record, mergeChanges: false) }
                let original = try originalReference(for: bytes, key: key)
                    .map { try Data(contentsOf: originalFile(for: $0), options: .mappedIfSafe) } ?? bytes
                #if DEBUG
                work.readPictureBytes += original.count
                work.pictureReads += 1
                #endif
                return original
            }
        }

        private struct Original: Codable {
            let key: String
            let group: UUID

            var reference: Data { Storage.fileReference + Data(group.uuidString.utf8) }
            var hasDigestKey: Bool {
                key.utf8.count == 64 && key.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
            }
        }

        private struct OriginalCleanup: Codable {
            let book: String
            let originals: [Original]
        }

        private func originalReference(for payload: Data, key: String) -> Original? {
            guard payload.starts(with: Self.fileReference),
                  let group = UUID(uuidString: String(decoding: payload.dropFirst(Self.fileReference.count), as: UTF8.self))
            else { return nil }
            let original = Original(key: key, group: group)
            return original.hasDigestKey ? original : nil
        }

        private func originalFile(for original: Original) -> URL {
            restoredOriginals.appendingPathComponent(original.group.uuidString, isDirectory: true)
                .appendingPathComponent(original.key)
        }

        func restore(_ pages: [MemoryPage], in scope: PlayGoalScope, from staging: JournalBackupStaging,
                     keys: Set<String>, progress: TransferProgress?) throws {
            let group = UUID()
            var additions: [String: Data] = [:]
            var alreadyKept: [URL] = []
            progress?(0, keys.count)
            for (offset, key) in keys.sorted().enumerated() {
                try Task.checkCancellation()
                let file = staging.directory.appendingPathComponent(key)
                // Each read is released before the next, and only small references enter the managed context.
                try autoreleasepool {
                    let bytes = try Data(contentsOf: file, options: .mappedIfSafe)
                    guard MemoryBook.digest(bytes) == key else { throw ArchiveProblem.damagedArchive }
                    if let existing = try? picture(key, in: scope), MemoryBook.digest(existing) == key {
                        alreadyKept.append(file)
                    } else {
                        additions[key] = Original(key: key, group: group).reference
                    }
                }
                progress?(offset + 1, keys.count)
            }
            try Task.checkCancellation()
            guard !additions.isEmpty else { return try write(pages, in: scope) }
            let manager = FileManager.default
            for file in alreadyKept { try manager.removeItem(at: file) }
            try manager.createDirectory(at: restoredOriginals, withIntermediateDirectories: true)
            let destination = restoredOriginals.appendingPathComponent(group.uuidString, isDirectory: true)
            // Commit the cleanup candidates before installing any originals. Committing their
            // references and pages together also clears this record.
            let installing = try context.performAndWait {
                defer { context.reset() }
                let item = try markOriginals(additions.keys.map { Original(key: $0, group: group) }, in: scope)
                try context.save()
                return item
            }
            do {
                try manager.moveItem(at: staging.directory, to: destination)
            } catch {
                recoverOriginalFiles(item: installing)
                throw error
            }
            try afterOriginalChange?(.installed)
            do {
                try write(pages, in: scope, adding: additions, completingInstall: installing)
            } catch {
                recoverOriginalFiles(item: installing)
                throw error
            }
        }

        func write(_ pages: [MemoryPage]?, in scope: PlayGoalScope, adding: [String: Data] = [:],
                   removing: Set<String> = [], drafts: [MemoryPage]? = nil, clearSettings: Bool = false,
                   completingInstall: String? = nil) throws {
            let retired = try context.performAndWait {
                defer { context.reset() }
                if clearSettings {
                    for key in ["quiet", "keepsake", "landmarks"] {
                        if let record = try row(scope, key) { context.delete(record) }
                    }
                    let moves = NSFetchRequest<NSManagedObject>(entityName: "MemoryRecord")
                    moves.predicate = NSPredicate(format: "book == %@ AND item BEGINSWITH %@", try bookKey(scope), "moved-")
                    for record in try context.fetch(moves) { context.delete(record) }
                }
                let retired = try markOriginals(update(pages, in: scope, adding: adding, removing: removing, drafts: drafts), in: scope)
                if let completingInstall, let record = try row(book: Self.cleanupBook, completingInstall) {
                    context.delete(record)
                }
                try context.save()
                if let pages { openBook = OpenBook(scope, pages: pages) }
                return retired
            }
            if pages != nil { NotificationCenter.default.post(name: MemoryBook.savedPagesDidChange, object: scope) }
            if let retired {
                try afterOriginalChange?(.referencesRetired)
                recoverOriginalFiles(item: retired)
            }
            NotificationCenter.default.post(name: MemoryBook.journalDidChange, object: scope)
        }

        func move(_ id: UUID, from source: PlayGoalScope, sourcePages: [MemoryPage],
                  to destination: PlayGoalScope, destinationPages: [MemoryPage], pictures: [String: Data]) throws {
            let retired = try context.performAndWait {
                defer { context.reset() }
                let replaced = try markOriginals(update(destinationPages, in: destination, adding: pictures), in: destination)
                let removed = try markOriginals(update(sourcePages, in: source, removing: Set(pictures.keys)), in: source)
                let key = "moved-" + id.uuidString
                try row(source, key, create: true)?.setValue(JSONEncoder().encode(destination), forKey: "payload")
                if let prior = try row(destination, key) { context.delete(prior) }
                try context.save()
                if let openBook, openBook.scope == source || openBook.scope == destination {
                    self.openBook = nil
                }
                return [replaced, removed].compactMap { $0 }
            }
            NotificationCenter.default.post(name: MemoryBook.savedPagesDidChange, object: source)
            NotificationCenter.default.post(name: MemoryBook.savedPagesDidChange, object: destination)
            if !retired.isEmpty { try afterOriginalChange?(.referencesRetired) }
            for item in retired { recoverOriginalFiles(item: item) }
            NotificationCenter.default.post(name: MemoryBook.journalDidChange, object: source)
            NotificationCenter.default.post(name: MemoryBook.journalDidChange, object: destination)
        }

        func moveDestination(_ id: UUID, from scope: PlayGoalScope) throws -> PlayGoalScope? {
            try context.performAndWait {
                guard let bytes = try row(scope, "moved-" + id.uuidString)?.value(forKey: "payload") as? Data else { return nil }
                return try JSONDecoder().decode(PlayGoalScope.self, from: bytes)
            }
        }

        private func markOriginals(_ originals: [Original], in scope: PlayGoalScope) throws -> String? {
            guard !originals.isEmpty else { return nil }
            let item = UUID().uuidString
            let pending = try OriginalCleanup(book: bookKey(scope), originals: originals)
            try row(book: Self.cleanupBook, item, create: true)?.setValue(JSONEncoder().encode(pending), forKey: "payload")
            return item
        }

        /// A failed file removal leaves its durable candidates for the next open.
        func recoverOriginalFiles(item: String? = nil) {
            context.performAndWait {
                defer { context.reset() }
                let request = NSFetchRequest<NSManagedObject>(entityName: "MemoryRecord")
                request.predicate = item.map { NSPredicate(format: "book == %@ AND item == %@", Self.cleanupBook, $0) }
                    ?? NSPredicate(format: "book == %@", Self.cleanupBook)
                do {
                    for record in try context.fetch(request) {
                        do {
                            try recoverOriginalFiles(record)
                            context.delete(record)
                        } catch {
                            Self.log.error("Journal original cleanup is still pending")
                        }
                    }
                    if context.hasChanges { try context.save() }
                } catch {
                    Self.log.error("Could not reconcile pending journal originals")
                }
            }
        }

        private func recoverOriginalFiles(_ record: NSManagedObject) throws {
            guard let payload = record.value(forKey: "payload") as? Data else { throw Problem.damaged }
            let pending = try JSONDecoder().decode(OriginalCleanup.self, from: payload)
            guard pending.originals.allSatisfy(\.hasDigestKey) else { throw Problem.damaged }
            let manager = FileManager.default
            var groups: Set<URL> = []
            for original in pending.originals {
                if let existing = try row(book: pending.book, original.key) {
                    guard let reference = existing.value(forKey: "payload") as? Data else { throw Problem.damaged }
                    if reference == original.reference { continue }
                }
                let file = originalFile(for: original)
                try removeIfPresent(file)
                groups.insert(file.deletingLastPathComponent())
            }
            for group in groups {
                do {
                    if try manager.contentsOfDirectory(atPath: group.path).isEmpty { try removeIfPresent(group) }
                } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {}
            }
        }

        private func removeIfPresent(_ file: URL) throws {
            do { try FileManager.default.removeItem(at: file) }
            catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {}
        }

        private func update(_ pages: [MemoryPage]?, in scope: PlayGoalScope, adding: [String: Data] = [:],
                            removing: Set<String> = [], drafts: [MemoryPage]? = nil) throws -> [Original] {
            var retired: [Original] = []
            for (key, bytes) in adding {
                if let record = try row(scope, key, create: true) {
                    if let previous = record.value(forKey: "payload") as? Data,
                       previous != bytes, let file = originalReference(for: previous, key: key) { retired.append(file) }
                    record.setValue(bytes, forKey: "payload")
                }
            }
            if !removing.isEmpty {
                let saved = try pages ?? readIndex(scope, "pages")
                let unfinished = try drafts ?? readIndex(scope, "drafts")
                for key in removing.subtracting((saved + unfinished).flatMap(\.pictures)) {
                    if let image = try row(scope, key) {
                        if let payload = image.value(forKey: "payload") as? Data,
                           let file = originalReference(for: payload, key: key) { retired.append(file) }
                        context.delete(image)
                    }
                }
            }
            for (item, entries) in [("pages", pages), ("drafts", drafts)] {
                guard let entries else { continue }
                if entries.isEmpty {
                    if let index = try row(scope, item) { context.delete(index) }
                } else {
                    let bytes = try JSONEncoder().encode(entries)
                    try row(scope, item, create: true)?.setValue(bytes, forKey: "payload")
                    #if DEBUG
                    work.encodedIndexBytes += bytes.count
                    #endif
                }
            }
            return retired
        }
    }
}

extension MemoryBook {
    /// A private transfer keeps both voices, corrections, local-only choices and original image metadata.
    private struct Archive: Codable {
        let format: String
        let index: Data
        let indexSHA256: String
        let pictures: [String: Data]
    }

    private struct Index: Codable {
        let role: PlanetReading.Role?
        let pages: [MemoryPage]
    }

    public enum ArchiveProblem: Error, Equatable { case wrongBook, missingPicture, damagedArchive, newerVersion, tooLarge }

    /// Completed and total originals, reported off the UI thread.
    public typealias TransferProgress = @Sendable (_ completed: Int, _ total: Int) -> Void

    fileprivate enum RestoreOriginals: Sendable {
        case memory([String: Data])
        case staged(JournalBackupStaging, Set<String>)

        var count: Int {
            switch self {
            case .memory(let pictures): return pictures.count
            case .staged(_, let keys): return keys.count
            }
        }
    }

    public struct RestorePreview: Sendable {
        public let additions: [MemoryPage]
        public let duplicates: Int
        public let conflicts: [MemoryPage]
        /// Pages the player moved to another book here. Their goals still open them there.
        public internal(set) var moved: [MemoryPage] = []
        public var pictureCount: Int { originals.count }
        fileprivate let scope: PlayGoalScope
        fileprivate let reviewed: [MemoryPage]
        fileprivate var originals: RestoreOriginals
    }

    /// Export the reviewed pages in this book. Do not copy the device's internal journal identifier.
    public func backup(in scope: PlayGoalScope, matching reviewed: [MemoryPage]) throws -> Data {
        guard !reviewed.isEmpty, try pages(in: scope) == reviewed else { throw Problem.changed }
        return try archive(reviewed, in: scope)
    }

    /// Stream a whole reviewed book to a new protected file. The actor keeps the index and
    /// originals on the same revision, and a failed or cancelled write removes its output.
    public func writeBackup(to destination: URL, in scope: PlayGoalScope, matching reviewed: [MemoryPage],
                            progress: TransferProgress? = nil) throws {
        try Task.checkCancellation()
        guard !reviewed.isEmpty, try pages(in: scope) == reviewed else { throw Problem.changed }
        let index = try JSONEncoder().encode(Index(role: scope.role, pages: reviewed))
        let keys = Set(reviewed.flatMap(\.pictures)).sorted()
        try JournalBackupFile.createExport(at: destination)
        do {
            let file = try FileHandle(forWritingTo: destination)
            defer { try? file.close() }
            try JournalBackupFile.writeHeader(index: index, to: file)
            progress?(0, keys.count)
            for (offset, key) in keys.enumerated() {
                try Task.checkCancellation()
                try autoreleasepool {
                    try JournalBackupFile.writeRecord(original(key, in: scope), to: file)
                }
                progress?(offset + 1, keys.count)
            }
            try Task.checkCancellation()
            try file.close()
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    /// Keep a portable copy of just the open page, including its privacy choice and originals.
    public func backup(_ page: MemoryPage, in scope: PlayGoalScope) throws -> Data {
        guard try pages(in: scope).contains(page) else { throw Problem.changed }
        return try archive([page], in: scope)
    }

    private func archive(_ reviewed: [MemoryPage], in scope: PlayGoalScope) throws -> Data {
        let index = try JSONEncoder().encode(Index(role: scope.role, pages: reviewed))
        var pictures: [String: Data] = [:]
        for key in Set(reviewed.flatMap(\.pictures)) {
            pictures[key] = try original(key, in: scope)
        }
        let archive = Archive(format: "petit-journal-v1", index: index, indexSHA256: Self.digest(index), pictures: pictures)
        return try JSONEncoder().encode(archive)
    }

    /// Export a browser-readable album without any account fields beyond the reviewed page content.
    public func album(in scope: PlayGoalScope, name: String, matching reviewed: [MemoryPage],
                      includePrivate: Bool, within dates: Range<Date>? = nil,
                      order: [UUID]? = nil, voice: MemoryPage.Voice = .all) throws -> Data {
        var result = Data()
        try renderAlbum(in: scope, name: name, matching: reviewed, includePrivate: includePrivate,
                        within: dates, order: order, voice: voice) { result.append($0) }
        return result
    }

    /// Write a self-contained album into a new staging file, retaining only one original at a time.
    public func writeAlbum(to destination: URL, in scope: PlayGoalScope, name: String, matching reviewed: [MemoryPage],
                           includePrivate: Bool, within dates: Range<Date>? = nil,
                           order: [UUID]? = nil, voice: MemoryPage.Voice = .all, recallOnly: Bool = false,
                           presentationLocale: Locale? = nil) throws {
        try writeStagedAlbum(to: destination) { write in
            try renderAlbum(in: scope, name: name, matching: reviewed, includePrivate: includePrivate,
                            within: dates, order: order, voice: voice, recallOnly: recallOnly,
                            presentationLocale: presentationLocale, write: write)
        }
    }

    public enum KeepsakeProblem: Error { case tooLarge }

    /// Fetch current journal snapshots together so a review can check the same source set at export.
    public func keepsakePages(in scope: PlayGoalScope?, recallOnly: Bool) throws -> [PlayGoalScope: [MemoryPage]] {
        let scopes: [PlayGoalScope]
        if let scope { scopes = [scope] }
        else { scopes = try savedPageScopes() }
        var result: [PlayGoalScope: [MemoryPage]] = [:]
        for source in scopes {
            let current = recallOnly ? try recall("", in: source) : try pages(in: source)
            if scope != nil || !current.isEmpty { result[source] = current }
        }
        return result
    }

    /// Use the same printable album for every selection, resolving each picture inside its own journal.
    public func writeKeepsake(to destination: URL, in scope: PlayGoalScope?, name: String, openingWords: String,
                              matching reviewed: [PlayGoalScope: [MemoryPage]], order: [KeepsakePage.ID],
                              sourceLabels: [PlayGoalScope: String], includePrivate: Bool,
                              voice: MemoryPage.Voice, recallOnly: Bool, locale: Locale,
                              selectedIdeas: Set<KeepsakePage.ID> = [], within dates: Range<Date>? = nil,
                              limitPreviewSize: Bool = false) throws {
        guard !recallOnly || !includePrivate,
              try keepsakePages(in: scope, recallOnly: recallOnly) == reviewed else { throw Problem.changed }
        let eligible = KeepsakePage.eligible(in: reviewed, includePrivate: includePrivate, within: dates, voice: voice)
        let available = Dictionary(uniqueKeysWithValues: eligible.lazy
            .filter { !$0.page.isIdea || (!recallOnly && selectedIdeas.contains($0.id)) }
            .map { ($0.id, $0) })
        let included = order.compactMap { available[$0] }
        guard !included.isEmpty, included.count == order.count, Set(order).count == order.count else {
            throw Problem.changed
        }
        let byteLimit = scope == nil && limitPreviewSize ? 40 * 1024 * 1024 : nil
        try writeStagedAlbum(to: destination, byteLimit: byteLimit) { write in
            try JournalAlbum.render(name: name, pages: included.map(\.page), voice: voice,
                                    presentationLocale: locale, openingWords: openingWords,
                                    sourceLabels: included.map { sourceLabels[$0.scope] },
                                    picture: { index, key in try original(key, in: included[index].scope) }, write: write)
        }
    }

    private func writeStagedAlbum(to destination: URL, byteLimit: Int? = nil,
                                  writeContents: ((Data) throws -> Void) throws -> Void) throws {
        var options: Data.WritingOptions = [.withoutOverwriting]
        #if os(iOS)
        options.insert(.completeFileProtection)
        #endif
        try Data().write(to: destination, options: options)
        do {
            let file = try FileHandle(forWritingTo: destination)
            do {
                var written = 0
                try writeContents { data in
                    if let byteLimit, data.count > byteLimit - written { throw KeepsakeProblem.tooLarge }
                    try file.write(contentsOf: data)
                    written += data.count
                }
                try Task.checkCancellation()
                try file.close()
            } catch {
                try? file.close()
                throw error
            }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    private func renderAlbum(in scope: PlayGoalScope, name: String, matching reviewed: [MemoryPage],
                             includePrivate: Bool, within dates: Range<Date>?,
                             order: [UUID]?, voice: MemoryPage.Voice, recallOnly: Bool = false,
                             presentationLocale: Locale? = nil,
                             write: (Data) throws -> Void) throws {
        guard !recallOnly || !includePrivate else { throw Problem.changed }
        let current = recallOnly ? try recall("", in: scope) : try pages(in: scope)
        guard current == reviewed else { throw Problem.changed }
        let available = Self.albumPages(from: reviewed, includePrivate: includePrivate, within: dates)
        let included: [MemoryPage]
        if let order {
            let byID = Dictionary(uniqueKeysWithValues: available.map { ($0.id, $0) })
            included = order.compactMap { byID[$0] }
            guard included.count == order.count, Set(order).count == order.count else { throw Problem.changed }
        } else {
            included = available
        }
        guard !included.isEmpty else { throw Problem.empty }
        try JournalAlbum.render(name: name, pages: included, voice: voice,
                                presentationLocale: presentationLocale,
                                picture: { _, key in try original(key, in: scope) }, write: write)
    }

    /// The date and privacy selection used by both preview and export.
    public static func albumPages(from pages: [MemoryPage], includePrivate: Bool, within dates: Range<Date>?) -> [MemoryPage] {
        pages.filter { !$0.isIdea && (includePrivate || $0.allowsRecall) && (dates?.contains($0.date) ?? true) }
    }

    public func preview(from url: URL, in scope: PlayGoalScope, progress: TransferProgress? = nil) throws -> RestorePreview {
        try Task.checkCancellation()
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        return try SharedFileFormat.readFile(at: url) { coordinated in
            let file = try FileHandle(forReadingFrom: coordinated)
            defer { try? file.close() }
            if try file.read(upToCount: JournalBackupFile.signature.count) == JournalBackupFile.signature {
                return try previewBackup(file, in: scope, progress: progress)
            }
            return try previewLegacy(file, in: scope, progress: progress)
        }
    }

    private func previewLegacy(_ file: FileHandle, in scope: PlayGoalScope, progress: TransferProgress?) throws -> RestorePreview {
        do {
            return try previewLegacy(file.readWholeFile(upTo: JournalBackupFile.maximumLegacyBytes),
                                     in: scope, stage: true, progress: progress)
        } catch is FileReadLimitExceeded {
            throw ArchiveProblem.tooLarge
        }
    }

    /// No writes until the player accepts the exact destination and preview.
    public func preview(_ data: Data, in scope: PlayGoalScope) throws -> RestorePreview {
        try previewLegacy(data, in: scope, stage: false, progress: nil)
    }

    private func previewLegacy(_ data: Data, in scope: PlayGoalScope, stage: Bool,
                               progress: TransferProgress?) throws -> RestorePreview {
        try Task.checkCancellation()
        guard data.count <= JournalBackupFile.maximumLegacyBytes else { throw ArchiveProblem.tooLarge }
        let archive = try JSONDecoder().decode(Archive.self, from: data)
        if archive.format.hasPrefix("petit-journal-v"), let version = Int(archive.format.dropFirst("petit-journal-v".count)),
           version > 1 { throw ArchiveProblem.newerVersion }
        guard archive.format == "petit-journal-v1", archive.indexSHA256 == Self.digest(archive.index) else {
            throw ArchiveProblem.damagedArchive
        }
        let restoredPages = try archivePages(archive.index, in: scope)
        var preview = try previewPages(restoredPages, pictures: stage ? [:] : archive.pictures, in: scope)
        let required = Set(preview.additions.flatMap(\.pictures))
        let staging = stage && !required.isEmpty ? try JournalBackupStaging() : nil
        let keys = Set(restoredPages.flatMap(\.pictures)).sorted()
        progress?(0, keys.count)
        for (offset, key) in keys.enumerated() {
            try Task.checkCancellation()
            guard let bytes = archive.pictures[key] else { throw ArchiveProblem.missingPicture }
            guard Self.digest(bytes) == key else { throw ArchiveProblem.damagedArchive }
            try autoreleasepool {
                try Self.validateImage(bytes)
                if let staging, required.contains(key) {
                    try JournalBackupFile.createOriginal(at: staging.directory.appendingPathComponent(key), contents: bytes)
                }
            }
            progress?(offset + 1, keys.count)
        }
        try Task.checkCancellation()
        if let staging { preview.originals = .staged(staging, required) }
        return preview
    }

    private func previewBackup(_ file: FileHandle, in scope: PlayGoalScope, progress: TransferProgress?) throws -> RestorePreview {
        let reader = try JournalBackupFile.Reader(afterSignature: file)
        let version = try reader.readNumber()
        if version > JournalBackupFile.version { throw ArchiveProblem.newerVersion }
        guard version == JournalBackupFile.version else { throw ArchiveProblem.damagedArchive }
        let restoredPages = try archivePages(reader.readIndex(), in: scope)
        var preview = try previewPages(restoredPages, pictures: [:], in: scope)
        let required = Set(preview.additions.flatMap(\.pictures))
        let keys = Set(restoredPages.flatMap(\.pictures)).sorted()
        let staging = try JournalBackupStaging()
        let incoming = staging.directory.appendingPathComponent("incoming")
        let manager = FileManager.default
        progress?(0, keys.count)
        for (offset, key) in keys.enumerated() {
            try Task.checkCancellation()
            try autoreleasepool {
                try reader.readPicture(key, to: incoming)
                _ = try Self.preview(CGImageSourceCreateWithURL(incoming as CFURL, nil), pixels: 64)
            }
            if required.contains(key) {
                // readPicture verified the key against its lowercase hex digest before use as a path.
                try manager.moveItem(at: incoming, to: staging.directory.appendingPathComponent(key))
            } else {
                try manager.removeItem(at: incoming)
            }
            progress?(offset + 1, keys.count)
        }
        guard try reader.isAtEnd() else { throw ArchiveProblem.damagedArchive }
        try Task.checkCancellation()
        if !required.isEmpty { preview.originals = .staged(staging, required) }
        return preview
    }

    private func archivePages(_ indexData: Data, in scope: PlayGoalScope) throws -> [MemoryPage] {
        let index = try JSONDecoder().decode(Index.self, from: indexData)
        guard index.role == scope.role else { throw ArchiveProblem.wrongBook }
        let restoredPages = index.pages.map { $0.restoringCardAttribution() }
        guard !restoredPages.isEmpty, Set(restoredPages.map(\.id)).count == restoredPages.count
        else { throw ArchiveProblem.damagedArchive }
        return restoredPages
    }

    private func previewPages(_ restoredPages: [MemoryPage], pictures: [String: Data],
                      in scope: PlayGoalScope) throws -> RestorePreview {
        let reviewed = try pages(in: scope)
        let current = Dictionary(uniqueKeysWithValues: reviewed.map { ($0.id, $0) })
        let additions = restoredPages.filter { current[$0.id] == nil }
        let conflicts = restoredPages.filter { current[$0.id] != nil && current[$0.id] != $0 }
        let required = Set(additions.flatMap(\.pictures))
        return RestorePreview(additions: additions, duplicates: restoredPages.count - additions.count - conflicts.count,
                              conflicts: conflicts, scope: scope, reviewed: reviewed,
                              originals: .memory(pictures.filter { required.contains($0.key) }))
    }

    /// A second import is a no-op. A changed local copy always wins over an older archive.
    public func restore(_ preview: RestorePreview, in scope: PlayGoalScope, progress: TransferProgress? = nil) throws {
        try Task.checkCancellation()
        guard preview.scope == scope, try pages(in: scope) == preview.reviewed else { throw Problem.changed }
        guard !preview.additions.isEmpty else { return }
        let merged = (preview.reviewed + preview.additions).sorted { $0.date > $1.date }
        let store = try open()
        switch preview.originals {
        case .memory(let originals):
            try Task.checkCancellation()
            try store.write(merged, in: scope, adding: originals)
        case .staged(let staging, let keys):
            try store.restore(merged, in: scope, from: staging, keys: keys, progress: progress)
        }
    }
}

/// The desktop archive keeps the original text, its correction and ordered picture bytes.
/// A goal references these records by scope and ID, never by title.
struct PortableJournalPage: Decodable, Sendable {
    struct Picture: Decodable, Sendable {
        let image: Data
        let image_sha256: String
    }

    let id: UUID
    let scope: String
    let title: String
    let player_text: String
    let agent_note: String
    let recorded_at: String
    let happened_at: String?
    let correction: String?
    let corrected_at: String?
    let place: String?
    let page_kind: MemoryPage.Idea?
    let recall: Bool
    let image: Data?
    let image_sha256: String?
    let extra_pictures: [Picture]?
    let request_hash: String

    // Python hashes json.dumps([title, player_text, agent_note, event, digest, ...]).
    // Its default ASCII encoding uses UTF-16 escapes, including surrogate pairs.
    static func fingerprint(title: String, words: String, note: String, event: String?,
                            place: String?, digests: [String], idea: MemoryPage.Idea? = nil) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        func quoted(_ value: String?) throws -> String {
            guard let value else { return "null" }
            let json = String(decoding: try encoder.encode(value), as: UTF8.self)
            return json.utf16.map { unit in
                unit < 127 ? String(UnicodeScalar(UInt8(unit))) : String(format: "\\u%04x", unit)
            }.joined()
        }
        var fields = try [quoted(title), quoted(words), quoted(note), quoted(event), quoted(digests.first)]
        if let place { fields.append(try quoted(place)) }
        if digests.count > 1 {
            let extra = try digests.dropFirst().map { try quoted($0) }
            fields.append("[" + extra.joined(separator: ", ") + "]")
        }
        if let idea { fields.append("{\"page_kind\": " + (try quoted(idea.rawValue)) + "}") }
        let bytes = Data(("[" + fields.joined(separator: ", ") + "]").utf8)
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    static func timestamp(_ date: Date) -> String {
        let whole = Date(timeIntervalSinceReferenceDate: floor(date.timeIntervalSinceReferenceDate))
        let micros = min(999_999, Int((date.timeIntervalSince(whole) * 1_000_000).rounded()))
        let suffix = micros == 0 ? "" : String(format: ".%06d", micros)
        return String(whole.ISO8601Format().dropLast()) + suffix + "+00:00"
    }
}

extension MemoryBook {
    /// Portable pages accept a single original or up to 32 pictures sharing 20 MiB.
    private static func withinPictureLimits(_ bytes: [Data]) -> Bool {
        bytes.count <= portablePictureLimit && (bytes.count < 2 || bytes.reduce(0, { $0 + $1.count }) <= 20 * 1024 * 1024)
    }

    /// Only the open book's recallable pages can travel with its plan. A moved,
    /// forgotten or private page must never be replaced by a same-ID page elsewhere.
    func portablePages(_ ids: Set<UUID>, in scope: PlayGoalScope) throws -> [UUID: Data] {
        guard let role = scope.role, !ids.isEmpty else { return [:] }
        var result: [UUID: Data] = [:]
        for page in try pages(in: scope) where ids.contains(page.id) && page.allowsRecall {
            let bytes = try page.pictures.map { try original($0, in: scope) }
            guard Self.withinPictureLimits(bytes),
                  bytes.allSatisfy(Self.portablePicture),
                  page.place.map({ $0.unicodeScalars.count <= 120 && $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") == $0 }) != false
            else { continue }
            let event = page.portableEvent ?? page.happenedAt.map(PortableJournalPage.timestamp)
            let recorded = PortableJournalPage.timestamp(page.recordedAt)
            let hash = try PortableJournalPage.fingerprint(title: page.title, words: page.playerText,
                note: page.agentNote, event: event, place: page.place, digests: page.pictures, idea: page.idea)
            var row: [String: Any] = [
                "scope": "\(role.server)/\(role.uid)", "id": page.id.uuidString.lowercased(),
                "recorded_at": recorded, "happened_at": event as Any? ?? NSNull(),
                "title": page.title, "player_text": page.playerText, "agent_note": page.agentNote,
                "correction": page.correction as Any? ?? NSNull(), "corrected_at": page.correctedAt as Any? ?? NSNull(),
                "place": page.place as Any? ?? NSNull(), "recall": true, "request_hash": hash,
                "image": bytes.first?.base64EncodedString() as Any? ?? NSNull(),
                "image_sha256": page.pictures.first as Any? ?? NSNull()
            ]
            if bytes.count > 1 {
                row["extra_pictures"] = zip(bytes, page.pictures).dropFirst().map {
                    ["image": $0.0.base64EncodedString(), "image_sha256": $0.1]
                }
            }
            if let idea = page.idea { row["page_kind"] = idea.rawValue }
            result[page.id] = try JSONSerialization.data(withJSONObject: row)
        }
        return result
    }

    private static func portablePicture(_ bytes: Data) -> Bool {
        if bytes.starts(with: [255, 216, 255]) { return bytes.suffix(2) == Data([255, 217]) }
        return bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82])
            && bytes.suffix(8) == Data([73, 69, 78, 68, 174, 66, 96, 130])
    }

    func previewPortablePages(_ rows: [PortableJournalPage], in scope: PlayGoalScope) throws -> RestorePreview {
        var incoming: [MemoryPage] = []
        var moved: [MemoryPage] = []
        var pictures: [String: Data] = [:]
        let here = Set(try pages(in: scope).map(\.id))
        for row in rows {
            let extras = row.extra_pictures ?? []
            let bytes = [row.image].compactMap { $0 } + extras.map(\.image)
            let keys = [row.image_sha256].compactMap { $0 } + extras.map(\.image_sha256)
            let event = row.happened_at.flatMap(PlanetReading.instant)
            let hash = try PortableJournalPage.fingerprint(title: row.title, words: row.player_text,
                note: row.agent_note, event: row.happened_at, place: row.place, digests: keys, idea: row.page_kind)
            guard row.recall, let recorded = PlanetReading.instant(row.recorded_at),
                  row.happened_at == nil || event != nil,
                  row.correction != nil || row.corrected_at == nil,
                  row.corrected_at.map({ PlanetReading.instant($0) != nil }) != false,
                  (row.image == nil) == (row.image_sha256 == nil), extras.isEmpty || row.image != nil,
                  keys.count <= Self.portablePictureLimit, Set(keys).count == keys.count, hash == row.request_hash else {
                throw PortablePlayerError.invalidFile
            }
            for (key, data) in zip(keys, bytes) {
                guard Self.portablePicture(data), Self.digest(data) == key else { throw ArchiveProblem.damagedArchive }
                try Self.validateImage(data)
                pictures[key] = data
            }
            let page = MemoryPage(id: row.id, recordedAt: recorded, happenedAt: event, title: row.title,
                                  playerText: row.player_text, agentNote: row.agent_note, pictures: keys,
                                  correction: row.correction, correctedAt: row.corrected_at,
                                  portableEvent: row.happened_at, allowsRecall: true, place: row.place, idea: row.page_kind)
            // A page moved away and back is here again, although its old forwarding note remains.
            if !here.contains(row.id), try open().moveDestination(row.id, from: scope) != nil {
                moved.append(page)
            } else {
                incoming.append(page)
            }
        }
        var preview = try previewPages(incoming, pictures: pictures, in: scope)
        preview.moved = moved
        return preview
    }
}
