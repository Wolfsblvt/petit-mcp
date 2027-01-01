import Foundation

/// The pictured pages of one place, using the dates the journal actually knows.
public struct JournalPlaceStory: Sendable {
    public struct Picture: Identifiable, Sendable {
        public let page: MemoryPage
        public let index: Int
        public var id: String { "\(page.id)-\(page.pictures[index])" }
    }

    public let name: String
    public let pages: [MemoryPage]
    public let pictures: [Picture]
    public let ideas: [MemoryPage]
    public let pinnedIndex: Int?

    /// Pass only pages the caller is allowed to see. Current names take precedence over aliases.
    public init?(named name: String, in journal: [MemoryPage]) {
        guard let currentName = (journal.first {
            $0.place?.localizedCaseInsensitiveCompare(name) == .orderedSame
        } ?? journal.first { $0.hasPlace(named: name) })?.place else { return nil }
        let pages = journal.filter {
            !$0.isIdea && !$0.pictures.isEmpty && $0.place?.localizedCaseInsensitiveCompare(currentName) == .orderedSame
        }.sorted { ($0.date, $0.recordedAt, $0.id.uuidString) < ($1.date, $1.recordedAt, $1.id.uuidString) }
        let ideas = journal.filter {
            $0.isIdea && $0.place?.localizedCaseInsensitiveCompare(currentName) == .orderedSame
        }
        guard !pages.isEmpty || !ideas.isEmpty else { return nil }
        self.name = currentName
        self.pages = pages
        self.ideas = ideas
        let pictures = pages.flatMap { page in page.pictures.indices.map { Picture(page: page, index: $0) } }
        self.pictures = pictures
        pinnedIndex = pictures.lastIndex { $0.page.referencePictureIndex == $0.index }
    }

    /// A quiet invitation while viewing the place, based on the most recent pictured page.
    public func suggestsAnotherPicture(at now: Date, calendar: Calendar = .current) -> Bool {
        guard let latest = pages.last,
              let revisit = calendar.date(byAdding: .month, value: 3, to: latest.date) else { return false }
        return revisit <= now
    }
}

/// A place drawn from the player's journal, without coordinates or live location.
public struct JournalLandmark: Equatable, Identifiable, Sendable {
    public let name: String
    public let pages: [MemoryPage]
    public let featuredPage: MemoryPage
    public let pictureIndex: Int?
    public var id: String { name }

    static func arrange(_ pages: [MemoryPage], using savedOrder: [[UUID]]) -> [JournalLandmark] {
        let named = pages.filter { !$0.isIdea }.compactMap { page in page.place.map { (name: $0, page: page) } }
        let names = Dictionary(grouping: named, by: { $0.name })
        let groups = names.compactMap { name, records -> JournalLandmark? in
            let entries = records.map(\.page).sorted { $0.date > $1.date }
            guard let featured = entries.first(where: { $0.referencePictureIndex != nil })
                ?? entries.first(where: { !$0.pictures.isEmpty }) ?? entries.first else { return nil }
            return JournalLandmark(name: name, pages: entries, featuredPage: featured,
                                   pictureIndex: featured.referencePictureIndex ?? (featured.pictures.isEmpty ? nil : 0))
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard !savedOrder.isEmpty else { return groups }
        var groupByPage: [UUID: Int] = [:]
        for (index, group) in groups.enumerated() {
            for page in group.pages where groupByPage[page.id] == nil { groupByPage[page.id] = index }
        }
        var arranged: [JournalLandmark] = []
        var placed: Set<Int> = []
        for references in savedOrder {
            // If an old place has split, keep choosing the first eligible group in name order.
            if let index = references.lazy.compactMap({ groupByPage[$0] }).filter({ !placed.contains($0) }).min() {
                placed.insert(index)
                arranged.append(groups[index])
            }
        }
        return arranged + groups.enumerated().filter { !placed.contains($0.offset) }.map(\.element)
    }
}
