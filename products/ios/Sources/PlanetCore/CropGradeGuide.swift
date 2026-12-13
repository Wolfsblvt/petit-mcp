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
            let stages, seed_price, limit: Int?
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

    /// Price a shopping list at catalogue rates. Unknown prices cannot establish affordability.
    public func seedShopping(_ crops: [String: Int], availableDough: Int?) -> [String] {
        var lines: [String] = []
        guard !crops.isEmpty else { return ["Choose a crop first."] }
        if let availableDough, availableDough < 0 { return ["Use a nonnegative Dough budget."] }
        var used = Set<Int>()
        var total = 0
        var complete = true
        for (request, count) in crops.sorted(by: { $0.key < $1.key }) {
            let term = request.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty, count > 0 else { return ["Enter a crop and a positive seed count."] }
            let matches = seeds.enumerated().filter { _, row in
                let names = [row.crop?["eng"]] + (row.seed ?? []).map { $0.name?.eng }
                return names.contains { $0?.caseInsensitiveCompare(term) == .orderedSame }
            }
            guard matches.count == 1, let (index, row) = matches.first else {
                lines.append("\(count) × \(term) · \(matches.isEmpty ? "no match" : "ambiguous name")")
                complete = false
                continue
            }
            let name = row.crop?["eng"] ?? term
            guard used.insert(index).inserted else { return ["Combine the quantities for \(name) into one entry."] }
            var line = "\(count) × \(name)"
            if let price = row.seed_price, price >= 0 {
                let (cost, overflow) = price.multipliedReportingOverflow(by: count)
                guard !overflow, cost <= Int.max - total else { return ["The total is too large. Check the quantities."] }
                total += cost
                line += " at \(price) each · \(cost) Dough"
            } else {
                complete = false
                line += " · price unknown"
            }
            if let limit = row.limit, limit >= 0 {
                line += count > limit ? " · exceeds listed limit of \(limit)" : " · listed limit \(limit)"
            } else { line += " · limit unknown" }
            lines.append(line)
        }
        var summary = complete ? "Reference total · \(total) Dough" : "Known subtotal · \(total) Dough"
        if let availableDough {
            if total > availableDough {
                summary += complete ? " · short by \(total - availableDough)" : " · short by at least \(total - availableDough)"
            } else if complete { summary += " · \(availableDough - total) left" }
        }
        return [summary] + lines + ["Reference prices for the requested quantities. Check stock and purchase limits in game."]
    }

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
