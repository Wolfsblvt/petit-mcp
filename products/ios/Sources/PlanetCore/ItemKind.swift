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

    /// The piece itself in “reading chair” or “small bookshelf”.
    static func headWord(_ phrase: String) -> String { words(phrase).last ?? "" }

    /// Whether a piece’s own name says it, in English or inside a longer word of the player’s language.
    /// Without `whole`, only the last English word counts: a table lamp is a lamp.
    static func names(_ piece: FurniturePiece, _ phrase: String, whole: Bool = true) -> Bool {
        let word = headWord(phrase)
        let forms = ([word] + GiftFinder.singularForms(word)).filter { !$0.isEmpty }
        let english = whole ? words(piece.english) : [headWord(piece.english)]
        let own = whole && piece.name != piece.english ? RecipeGuide.catalogueNameKey(piece.name) : ""
        return forms.contains { form in
            english.contains { $0 == form || $0 == form + "s" || $0 == form + "es" } || own.contains(form)
        }
    }

    /// The pieces behind one word the player used. A garden lantern can be Street Decor, so a piece that is called one
    /// counts beside its type. A word that is no type, such as “fence”, counts only through names.
    static func pieces(_ phrase: String, in pieces: [FurniturePiece]) -> Set<String> {
        let head = headWord(phrase)
        for said in phrase == head ? [phrase] : [phrase, head] {
            let part = widerType(said)
            let wanted = part ?? type(said)
            let types = Set(pieces.filter { isKind(wanted, $0) }.map(\.kind))
            guard !types.isEmpty else { continue }
            return Set(pieces.filter { types.contains($0.kind) || part != nil && names($0, said, whole: false) }.map(\.id))
        }
        return Set(pieces.filter { names($0, phrase) }.map(\.id))
    }

    /// “tree” is not Street Decor. Other languages join their words, so there a part of the label is enough.
    private static func isKind(_ said: String, _ piece: FurniturePiece) -> Bool {
        guard !piece.kind.isEmpty else { return false }
        if isType(said, piece.kind) || piece.displayKind.map({ isType(said, $0) }) == true { return true }
        var key = RecipeGuide.catalogueNameKey(said)
        while key.hasSuffix("s") { key.removeLast() }
        guard !key.isEmpty else { return false }
        let label = RecipeGuide.catalogueNameKey(piece.kind)
        if label.hasPrefix(key) || label.contains(" " + key) { return true }
        return piece.displayKind.map { RecipeGuide.catalogueNameKey($0).contains(key) } ?? false
    }

    /// The piece’s type, first in English and then in the player’s game language.
    static func labels(_ row: CatalogueValue, language: String) -> [String] {
        guard let kind = row["subCategory"]?.string, !kind.isEmpty else { return [] }
        return [kind] + row.facts(["Type"], language: language).filter { $0 != kind }
    }
}
