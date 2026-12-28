import Foundation

/// Match a player’s word for furniture or clothes to the catalogue’s type, such as “lamp” to Lighting.
enum ItemKind {
    /// Another word for the whole type. Many names leave it out: a lantern is Lighting too.
    private static let sameType = ["lamp": "Lighting", "light": "Lighting", "shelf": "Racks & Shelves",
        "bookshelf": "Racks & Shelves", "bookcase": "Racks & Shelves", "carpet": "Rugs"]
    /// One sort of piece inside a type. Its name is the better match where names can be searched.
    private static let partOfType = ["chair": "Seating", "armchair": "Seating", "sofa": "Seating", "couch": "Seating",
        "stool": "Seating", "bench": "Seating", "desk": "Tables", "lantern": "Lighting", "wardrobe": "Cabinets"]
    /// The catalogue types clothes in English only.
    private static let clothesType = ["top": "top", "bottom": "bottom", "hat": "hat", "headwear": "hat", "shoe": "shoes",
        "footwear": "shoes", "dress": "dress", "sock": "socks", "accessory": "accessory"]
    private static let partOfClothes = ["blouse": "top", "cap": "hat", "beanie": "hat", "purse": "accessory",
        "jewelry": "accessory", "jewellery": "accessory"]
    /// The word the item names use.
    private static let nameWords = ["trousers": "pants", "bag": "backpack"]
    private static let irregular = ["shelves": "shelf", "bookshelves": "bookshelf"]

    /// The type itself, or the player’s word when it may already be one.
    static func type(_ said: String) -> String { lookup(said, in: sameType) ?? said }
    static func widerType(_ said: String) -> String? { lookup(said, in: partOfType) }
    static func nameWord(_ said: String) -> String { lookup(said, in: nameWords) ?? said }
    static func clothes(_ said: String) -> String? { lookup(said, in: clothesType) }
    static func widerClothes(_ said: String) -> String? { lookup(said, in: partOfClothes) }

    private static func lookup(_ said: String, in table: [String: String]) -> String? {
        let key = RecipeGuide.catalogueNameKey(said)
        let forms = [key] + [irregular[key]].compactMap { $0 } + GiftFinder.singularForms(key)
        return forms.lazy.compactMap { table[$0] }.first
    }

    static func words(_ text: String) -> [String] {
        RecipeGuide.catalogueNameKey(text).replacingOccurrences(of: "'s", with: "")
            .replacingOccurrences(of: "'", with: "").split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// Types are plural labels, so “table” also finds Tables.
    static func isType(_ said: String, _ label: String) -> Bool {
        let wanted = words(said)
        let listed = words(label)
        let available = Set(listed + listed.flatMap { GiftFinder.singularForms($0) })
        return !wanted.isEmpty && wanted.allSatisfy { available.contains($0) }
    }

    /// The piece’s type, first in English and then in the player’s game language.
    static func labels(_ row: CatalogueValue, language: String) -> [String] {
        guard let kind = row["subCategory"]?.string, !kind.isEmpty else { return [] }
        return [kind] + row.facts(["Type"], language: language).filter { $0 != kind }
    }
}
