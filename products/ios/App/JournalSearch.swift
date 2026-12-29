import AppIntents
import CoreSpotlight
import CryptoKit
import ImageIO
import OSLog
import PlanetCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A result identifies the book as well as the page. A restored copy can reuse a page UUID.
struct JournalSearchRoute: Codable, Hashable, Sendable {
    enum Target: Codable, Hashable, Sendable { case page(UUID), place(String) }

    let scope: PlayGoalScope
    let target: Target
    private static let prefix = "journal-search:"

    func identifier() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return Self.prefix + (try encoder.encode(self)).base64EncodedString()
    }

    static func decode(_ identifier: String) -> Self? {
        guard identifier.hasPrefix(prefix),
              let data = Data(base64Encoded: String(identifier.dropFirst(prefix.count))) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    static func pageTitle(_ page: MemoryPage) -> String {
        let text = page.correction ?? page.playerText
        let words = text.split(whereSeparator: \.isNewline).first.map { String($0.prefix(90)) }
        let title = page.title.isEmpty ? words : page.playerTitle
        if let label = page.ideaLabel { return [label, title].compactMap { $0 }.joined(separator: " · ") }
        return title ?? String(localized: "Journal page")
    }
}

/// Schedule one writer for the phone's derived index, independently of journal saves.
@MainActor
final class JournalSearch: NSObject, ObservableObject, CSSearchableIndexDelegate {
    nonisolated static let preferenceKey = "includeJournalInPhoneSearch"
    static let shared = JournalSearch()
    @Published private(set) var removalPending = false

    private let worker = JournalSearchIndex()
    private var scopes = Set<PlayGoalScope>()
    private var reconcileAll = true
    private var purge = false
    private var running = false
    private var acknowledgements: [() -> Void] = []
    private var retry: Task<Void, Never>?
    private var updateTask: Task<Void, Never>?

    nonisolated static var enabled: Bool {
        let defaults = UserDefaults.standard
        return defaults.object(forKey: preferenceKey) == nil || defaults.bool(forKey: preferenceKey)
    }

    func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: Self.preferenceKey)
        if !enabled {
            purge = true
            removalPending = true
        }
        reconcileAll = true
        start()
    }

    func resume() { start() }

    func changed(_ scope: PlayGoalScope) {
        guard Self.enabled else { return }
        scopes.insert(scope)
        start()
    }

    func open(_ activity: NSUserActivity) {
        guard activity.activityType == CSSearchableItemActionType,
              let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
              let route = JournalSearchRoute.decode(identifier) else { return }
        JournalRequest.shared.pending = .journalSearch(route)
    }

    nonisolated func searchableIndex(_ searchableIndex: CSSearchableIndex,
                                     reindexAllSearchableItemsWithAcknowledgementHandler acknowledge: @escaping () -> Void) {
        requestReindex(acknowledge)
    }

    nonisolated func searchableIndex(_ searchableIndex: CSSearchableIndex, reindexSearchableItemsWithIdentifiers identifiers: [String],
                                     acknowledgementHandler acknowledge: @escaping () -> Void) {
        requestReindex(acknowledge)
    }

    private nonisolated func requestReindex(_ acknowledge: @escaping () -> Void) {
        Task { @MainActor in
            acknowledgements.append(acknowledge)
            reconcileAll = true
            purge = true
            start()
        }
    }

    private func start(retryAllowed: Bool = true) {
        guard !running, CSSearchableIndex.isIndexingAvailable(),
              UIApplication.shared.isProtectedDataAvailable,
              reconcileAll || purge || !scopes.isEmpty else { return }
        retry?.cancel()
        retry = nil
        running = true
        updateTask = Task(priority: .utility) { await drain(retryAllowed: retryAllowed) }
    }

    private func drain(retryAllowed: Bool) async {
        let application = UIApplication.shared
        // Give a hide, delete or opt-out time to reach Spotlight if the player leaves immediately.
        var background = UIBackgroundTaskIdentifier.invalid
        background = application.beginBackgroundTask(withName: "Update journal search") { [weak self] in
            self?.updateTask?.cancel()
            if background != .invalid { application.endBackgroundTask(background) }
            background = .invalid
        }
        defer {
            if background != .invalid { application.endBackgroundTask(background) }
            updateTask = nil
            running = false
        }
        await worker.setDelegate(self)
        while reconcileAll || purge || !scopes.isEmpty {
            guard application.isProtectedDataAvailable, !Task.isCancelled else { return }
            let work = reconcileAll ? nil : scopes
            let reset = purge || !Self.enabled
            let receipts = acknowledgements
            reconcileAll = false
            purge = false
            scopes.removeAll()
            acknowledgements.removeAll()
            do {
                try await worker.update(scopes: work, reset: reset)
                if reset && !purge { removalPending = false }
                for acknowledge in receipts { acknowledge() }
            } catch {
                reconcileAll = true
                purge = purge || reset
                acknowledgements.insert(contentsOf: receipts, at: 0)
                Logger(subsystem: "com.wolfsblvt.petitplanet", category: "JournalSearch")
                    .error("Could not update iPhone search (\((error as NSError).code)).")
                if retryAllowed, application.applicationState == .active {
                    retry = Task { [weak self] in
                        do { try await Task.sleep(for: .seconds(5)) }
                        catch { return }
                        self?.start(retryAllowed: false)
                    }
                }
                return
            }
        }
    }
}

private actor JournalSearchIndex {
    private static let domain = "dear-planet.journal"
    private let index = CSSearchableIndex(name: JournalSearchIndex.domain, protectionClass: .complete)
    private let book = MemoryBook.device
    // This cache has no titles, note text or images. Missing means the native index may contain
    // untracked items (for instance after termination between a native write and the checkpoint).
    private var checkpoint: URL {
        URL.cachesDirectory.appendingPathComponent("PlanetJournal", isDirectory: true)
            .appendingPathComponent("PhoneSearch-v1.json")
    }

    func setDelegate(_ delegate: JournalSearch) { index.indexDelegate = delegate }

    func update(scopes: Set<PlayGoalScope>?, reset: Bool) async throws {
        let enabled = JournalSearch.enabled
        let previous = reset ? nil : readCheckpoint()
        if !enabled {
            try removeCheckpoint()
            try await index.deleteSearchableItems(withDomainIdentifiers: [Self.domain])
            return
        }
        if previous == nil {
            try removeCheckpoint()
            try await index.deleteSearchableItems(withDomainIdentifiers: [Self.domain])
        }

        let books: Set<PlayGoalScope>
        if let scopes, previous != nil {
            books = scopes
        } else {
            books = Set(try await book.savedPageScopes()).union(previous.map { Array($0.keys) } ?? [])
        }
        var next = previous ?? [:]
        var obsolete: [String] = []
        var changed: [(id: String, entry: Entry)] = []
        for scope in books {
            try Task.checkCancellation()
            let entries = try await entries(in: scope)
            let old = next[scope] ?? [:]
            var current: [String: Data] = [:]
            for entry in entries {
                let id = try entry.route.identifier()
                let signature = try entry.signature()
                current[id] = signature
                if signature != old[id] { changed.append((id, entry)) }
            }
            obsolete += old.keys.filter { current[$0] == nil }
            next[scope] = current.isEmpty ? nil : current
        }

        // An opt-out during the journal read must go straight to deletion.
        guard JournalSearch.enabled else {
            try removeCheckpoint()
            try await index.deleteSearchableItems(withDomainIdentifiers: [Self.domain])
            return
        }
        guard previous == nil || !obsolete.isEmpty || !changed.isEmpty else { return }
        if previous != nil {
            try removeCheckpoint()
            if !obsolete.isEmpty { try await index.deleteSearchableItems(withIdentifiers: obsolete) }
        }
        for start in stride(from: 0, to: changed.count, by: 32) {
            try Task.checkCancellation()
            var items: [CSSearchableItem] = []
            let batch = changed[start..<min(start + 32, changed.count)]
            for (id, entry) in batch {
                guard JournalSearch.enabled else { return }
                items.append(await item(id, entry: entry))
            }
            // A rebuild can spend time preparing images. Check again before donating content
            // that might have been changed, moved, hidden or removed while that work was in flight.
            var stale = Set<String>()
            for (id, entry) in batch {
                if try await book.page(entry.page.id, in: entry.route.scope, forAssistant: true) != entry.page {
                    stale.insert(id)
                    next[entry.route.scope]?.removeValue(forKey: id)
                }
            }
            guard JournalSearch.enabled else { return }
            if !stale.isEmpty { try await index.deleteSearchableItems(withIdentifiers: Array(stale)) }
            let current = items.filter { !stale.contains($0.uniqueIdentifier) }
            if !current.isEmpty, JournalSearch.enabled { try await index.indexSearchableItems(current) }
        }
        try FileManager.default.createDirectory(at: checkpoint.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: checkpoint, options: [.atomic, .completeFileProtection])
    }

    private func readCheckpoint() -> [PlayGoalScope: [String: Data]]? {
        guard let bytes = try? Data(contentsOf: checkpoint) else { return nil }
        return try? JSONDecoder().decode([PlayGoalScope: [String: Data]].self, from: bytes)
    }

    private func removeCheckpoint() throws {
        do { try FileManager.default.removeItem(at: checkpoint) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { }
    }

    private struct Entry {
        let route: JournalSearchRoute
        let page: MemoryPage

        func signature() throws -> Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return Data(SHA256.hash(data: try encoder.encode(page)))
        }
    }

    private func entries(in scope: PlayGoalScope) async throws -> [Entry] {
        let pages = try await book.pages(in: scope).filter(\.allowsRecall)
        var seenPlaces = Set<String>()
        var entries: [Entry] = []
        for page in pages {
            entries.append(Entry(route: .init(scope: scope, target: .page(page.id)), page: page))
            if !page.isIdea, let place = page.place, seenPlaces.insert(place.lowercased()).inserted {
                entries.append(Entry(route: .init(scope: scope, target: .place(place)), page: page))
            }
        }
        return entries
    }

    private func item(_ identifier: String, entry: Entry) async -> CSSearchableItem {
        let page = entry.page
        let attributes = CSSearchableItemAttributeSet(contentType: .text)
        switch entry.route.target {
        case .page:
            let title = JournalSearchRoute.pageTitle(page)
            attributes.title = title
            attributes.displayName = title
            let words = [page.correction ?? "", page.playerText, page.agentNote, page.keptCardText ?? ""]
                .filter { !$0.isEmpty }
            attributes.textContent = words.joined(separator: "\n")
            attributes.keywords = page.place.map { [$0] }
            attributes.contentDescription = String(([page.place].compactMap { $0 } + Array(words.prefix(1)))
                .joined(separator: " · ").prefix(160))
            if #available(iOS 18, *) {
                attributes.associateAppEntity(SearchableJournalPage(id: identifier, title: title))
            }
        case .place(let name):
            attributes.title = name
            attributes.displayName = name
            attributes.contentDescription = String(localized: "Place in your journal")
        }
        attributes.contentCreationDate = page.date
        if !page.isIdea, let key = page.pictures.first {
            attributes.thumbnailData = await thumbnail(key, entry: entry)
        }
        let item = CSSearchableItem(uniqueIdentifier: identifier, domainIdentifier: Self.domain, attributeSet: attributes)
        item.expirationDate = .distantFuture
        return item
    }

    private func thumbnail(_ key: String, entry: Entry) async -> Data? {
        guard let data = try? await book.picture(key, on: entry.page, in: entry.route.scope, forAssistant: true),
              let image = try? MemoryBook.preview(data, pixels: 160) else { return nil }
        let bytes = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(bytes as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? bytes as Data : nil
    }
}

/// Use the same ID and eligibility check for Shortcuts and the protected Spotlight item.
@available(iOS 18, *)
struct SearchableJournalPage: IndexedEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Journal Page"
    static let defaultQuery = JournalPageEntityQuery()

    let id: String
    let title: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }
}

@available(iOS 18, *)
struct JournalPageEntityQuery: EntityStringQuery {
    @MainActor func entities(for identifiers: [String]) async throws -> [SearchableJournalPage] {
        guard canRead else { return [] }
        var matches: [SearchableJournalPage] = []
        for identifier in identifiers {
            guard let route = JournalSearchRoute.decode(identifier), case .page(let id) = route.target,
                  let found = try await MemoryBook.device.linkedPage(id, from: route.scope) else { continue }
            matches.append(.init(id: identifier, title: JournalSearchRoute.pageTitle(found.page)))
        }
        return canRead ? matches : []
    }

    @MainActor func entities(matching string: String) async throws -> [SearchableJournalPage] {
        guard canRead, !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let book = MemoryBook.device
        var matches: [SearchableJournalPage] = []
        for scope in try await book.savedPageScopes() {
            let memories = try await book.recall(string, in: scope)
            let ideas = try await book.recall(string, in: scope, ideasOnly: true)
            for page in memories + ideas {
                let route = JournalSearchRoute(scope: scope, target: .page(page.id))
                matches.append(.init(id: try route.identifier(), title: JournalSearchRoute.pageTitle(page)))
            }
        }
        return canRead ? matches : []
    }

    @MainActor private var canRead: Bool {
        JournalSearch.enabled && UIApplication.shared.isProtectedDataAvailable
    }
}

@available(iOS 18, *)
struct OpenSearchableJournalPage: OpenIntent {
    static let title: LocalizedStringResource = "Open Journal Page"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Journal page") var target: SearchableJournalPage

    @MainActor func perform() async throws -> some IntentResult {
        guard let route = JournalSearchRoute.decode(target.id), case .page = route.target,
              let current = try await JournalPageEntityQuery().entities(for: [target.id]).first,
              current.id == target.id else { throw PlanetShortcut.Problem.missingPage }
        JournalRequest.shared.pending = .journalSearch(route)
        return .result()
    }
}
