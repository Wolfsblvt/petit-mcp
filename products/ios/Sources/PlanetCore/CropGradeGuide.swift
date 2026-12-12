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
        let table = try await CropTable.load(using: self)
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

/// Seed and harvest details from the same public table used by the market picker.
public struct CropTable: Decodable, Sendable {
    public static let source = URL(string: "https://api.miracleparade.com/v1/datasets/crop-grades?langs=eng")!

    public static func load(using reader: CatalogueReader = .shared) async throws -> Self {
        try await reader.read(Self.self, path: "datasets/crop-grades", route: "crop-grades", params: [])
    }

    let sections: [Section]
    struct Section: Decodable {
        let id: String?
        let title: [String: String]?
        let rows: [Row]
        struct Row: Decodable {
            let crop, grade: [String: String]?
            let stages, seed_price: Int?
            let item, seed: [Item]?
            struct Item: Decodable {
                let ref: String?
                let name: Name?
                struct Name: Decodable { let eng: String? }
            }
        }
    }

    private var seeds: [Section.Row] { sections.first { $0.id == "crops" }?.rows ?? [] }
    public var names: [String] { Array(Set(seeds.compactMap { $0.crop?["eng"] })).sorted() }

    public func details(for crop: String, grade: FarmingGuide.Grade) -> [String] {
        let term = crop.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = seeds.filter { $0.crop?["eng"]?.caseInsensitiveCompare(term) == .orderedSame }
        guard matches.count == 1, let row = matches.first, let name = row.crop?["eng"] else {
            return names.isEmpty ? ["No seed details listed."] : ["Choose one crop: " + names.joined(separator: ", ")]
        }
        var result = [name]
        let seedNames = (row.seed ?? []).compactMap { $0.name?.eng }
        if !seedNames.isEmpty { result.append(seedNames.joined(separator: ", ")) }
        if let price = row.seed_price { result.append("Seed price · \(price) Dough") }
        if let stages = row.stages { result.append("Growth stages · \(stages)") }
        let variants = sections.filter { $0.id != "crops" && $0.title?["eng"] == name }
            .flatMap(\.rows).filter { $0.grade?["eng"] == grade.label }
            .flatMap { $0.item ?? [] }.compactMap { $0.name?.eng }
        result.append(variants.isEmpty ? "No \(grade.label) variant listed." : variants.joined(separator: ", "))
        return result
    }
}
