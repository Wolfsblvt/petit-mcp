import Foundation

/// One named harvest variant that can be joined to a Starmigo market item without guessing.
public struct CropGrade: Identifiable, Hashable, Sendable {
    public let id: String
    public let itemID: String
    public let name: String

    /// Keep exact display names first when a search also matches variants of the same crop.
    public static func matches(_ grades: [Self], query: String) -> [Self] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if term.isEmpty { return grades }
        let matches = grades.filter {
            $0.name.localizedCaseInsensitiveContains(term) || $0.itemID == term || $0.id == term
        }
        return matches.filter { $0.name.caseInsensitiveCompare(term) == .orderedSame }
            + matches.filter { $0.name.caseInsensitiveCompare(term) != .orderedSame }
    }
}

extension CatalogueReader {
    /// Read the public harvest table once per browsing session. Search and grade selection stay on the phone.
    public func cropGrades() async throws -> [CropGrade] {
        let table = try await read(GradeTable.self, path: "datasets/crop-grades", route: "crop-grades", params: [])
        var candidates: [String: Set<CropGrade>] = [:]
        for section in table.sections {
            for row in section.rows {
                for item in row.item ?? [] {
                    guard let ref = item.ref, let dot = ref.firstIndex(of: "."),
                          ["crop", "forage"].contains(String(ref[..<dot])) else { continue }
                    let id = String(ref[ref.index(after: dot)...])
                    guard (1...24).contains(id.count), id.utf8.allSatisfy({ (48...57).contains($0) }) else { continue }
                    let name = item.name?.eng?.trimmingCharacters(in: .whitespacesAndNewlines)
                    candidates[id, default: []].insert(.init(id: ref, itemID: id, name: name ?? ""))
                }
            }
        }
        // A shared numeric suffix or conflicting label cannot safely identify one market grade.
        return candidates.values.compactMap { group -> CropGrade? in
            guard group.count == 1, let grade = group.first, !grade.name.isEmpty else { return nil }
            return grade
        }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }
}

private struct GradeTable: Decodable {
    let sections: [Section]
    struct Section: Decodable {
        let rows: [Row]
        struct Row: Decodable {
            let item: [Item]?
            struct Item: Decodable {
                let ref: String?
                let name: Name?
                struct Name: Decodable { let eng: String? }
            }
        }
    }
}
