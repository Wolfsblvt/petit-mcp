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
        var groups = names.compactMap { name, records -> JournalLandmark? in
            let entries = records.map(\.page).sorted { $0.date > $1.date }
            guard let featured = entries.first(where: { $0.referencePictureIndex != nil })
                ?? entries.first(where: { !$0.pictures.isEmpty }) ?? entries.first else { return nil }
            return JournalLandmark(name: name, pages: entries, featuredPage: featured,
                                   pictureIndex: featured.referencePictureIndex ?? (featured.pictures.isEmpty ? nil : 0))
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        var arranged: [JournalLandmark] = []
        for references in savedOrder {
            let ids = Set(references)
            let index = groups.firstIndex { $0.pages.contains { ids.contains($0.id) } }
            if let index { arranged.append(groups.remove(at: index)) }
        }
        return arranged + groups
    }
}
