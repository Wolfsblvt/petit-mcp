import Foundation

/// A place drawn from the player's journal, without coordinates or live location.
public struct JournalLandmark: Equatable, Identifiable, Sendable {
    public let name: String
    public let pages: [MemoryPage]
    public let featuredPage: MemoryPage
    public let pictureIndex: Int?
    public var id: String { name }

    static func arrange(_ pages: [MemoryPage], using savedOrder: [[UUID]]) -> [JournalLandmark] {
        let named = pages.compactMap { page in page.place.map { (name: $0, page: page) } }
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
