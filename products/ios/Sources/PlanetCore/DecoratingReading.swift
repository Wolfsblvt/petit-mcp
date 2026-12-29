import Foundation

/// Sprout's reading of a player's words. Only the evidence for the suggestion comes from the catalogue.
struct DecoratingReading {
    private struct Mood {
        let names, colors, materials, words: [String]
        init(_ names: [String], colors: [String], materials: [String], words: [String]) {
            self.names = names
            self.colors = colors
            self.materials = materials
            self.words = words
        }
    }

    private static let moods: [Mood] = [
        Mood(["cozy", "cosy", "snug", "warm", "comfy", "homey", "homely", "gemütlich", "hygge"],
             colors: ["brown", "yellow", "orange"], materials: ["wood", "fabric", "plush", "natural-fiber"],
             words: ["cozy", "cuddly", "nook", "home", "fluffy", "warm", "toasty"]),
        Mood(["cottage", "cottagecore", "farmhouse", "countryside", "country", "rustic", "village", "cabin"],
             colors: ["brown", "green", "white"], materials: ["wood", "natural-fiber", "stone"],
             words: ["cottage", "rustic", "harvest*", "grain*", "farm*", "wooden"]),
        Mood(["modern", "minimal", "minimalist", "sleek", "clean", "urban", "city"],
             colors: ["white", "black", "gray", "silver"], materials: ["metal", "glass", "plastic"],
             words: ["modern", "minimalist", "urban", "street", "laneway"]),
        Mood(["natural", "nature", "fresh", "forest", "woodland", "green", "plants", "botanical"],
             colors: ["green", "brown"], materials: ["wood", "bamboo", "natural-fiber"],
             words: ["grove", "garden", "leaf", "forest", "greenhouse", "sprout*", "woodland", "meadow", "moss*"]),
        Mood(["romantic", "cute", "sweet", "pretty", "girly", "kawaii", "lovely", "floral", "flowery"],
             colors: ["pink", "white", "red", "purple"], materials: ["fabric", "plush"],
             words: ["heart", "flower*", "floral", "daisy", "rose", "peach", "plushie", "blossom"]),
        Mood(["elegant", "classy", "luxury", "luxurious", "fancy", "royal", "chic"],
             colors: ["gold", "white", "silver"], materials: ["ceramic", "glass", "metal"],
             words: ["golden", "marble", "radiant", "elegant", "refined", "ornate"]),
        Mood(["winter", "wintry", "snowy", "frosty", "icy", "christmas", "festive", "holiday"],
             colors: ["white", "blue", "red"], materials: ["snow-ice"],
             words: ["snow*", "frost*", "icy", "winter", "holiday", "glacial"]),
        Mood(["colorful", "colourful", "playful", "fun", "bright", "cheerful", "happy", "sunny"],
             colors: ["multicolor", "yellow", "orange"], materials: [],
             words: ["colorful", "balloon", "sunflower", "sunny", "bright", "patchwork"]),
        Mood(["beach", "seaside", "ocean", "coastal", "summer", "nautical", "harbor", "harbour"],
             colors: ["blue", "teal", "white"], materials: [],
             words: ["harbor*", "sea", "seaside", "shell", "seashell", "beach", "wave", "tidepool"]),
        Mood(["starry", "cosmic", "space", "night", "dreamy", "magical", "celestial", "fairy"],
             colors: ["blue", "purple", "gold"], materials: [],
             words: ["star", "starry", "starlight", "night", "moon*", "cloud*", "radiant"]),
        Mood(["japanese", "zen", "calm", "tea", "oriental", "peaceful", "quiet"],
             colors: ["brown", "green"], materials: ["bamboo", "wood", "stone", "paper"],
             words: ["bamboo", "tea", "teapot", "stone", "plum", "lotus", "nelumbra", "leisurely", "pagoda"])
    ]
    private static let plain: Set<String> = ["the", "and", "with", "all", "this", "that", "for", "can", "own", "your", "get", "set", "way", "far", "two", "good",
               "real", "first", "free", "his", "room", "house", "home", "garden", "left", "right", "life", "day"]
    private static let knownColors: Set<String> = ["brown", "white", "green", "yellow", "blue", "multicolor", "orange", "red", "black", "gray", "pink",
                 "gold", "purple", "teal", "silver"]
    private static let knownMaterials: Set<String> = ["wood", "metal", "fabric", "stone", "ceramic", "natural-fiber", "paper", "glass", "plastic", "plush",
                   "snow-ice", "bamboo", "leather", "rubber", "yarn"]
    private static let colorWords = ["grey": "gray", "colourful": "multicolor", "colorful": "multicolor", "multicolour": "multicolor",
                "rainbow": "multicolor", "beige": "brown", "cream": "white", "golden": "gold"]
    private static let materialWords = ["wooden": "wood", "timber": "wood", "cloth": "fabric", "textile": "fabric", "rattan": "natural-fiber",
                  "wicker": "natural-fiber", "straw": "natural-fiber", "fiber": "natural-fiber", "fibre": "natural-fiber",
                  "snow": "snow-ice", "ice": "snow-ice", "porcelain": "ceramic", "iron": "metal"]
    private static let currencies = ["dough": "Dough", "footprint": "Footprint", "footprints": "Footprint", "bazaar jelly": "Bazaar Jelly",
                  "bazaar jellies": "Bazaar Jelly", "jelly": "Bazaar Jelly", "jellies": "Bazaar Jelly"]

    static func color(_ word: String) -> String? {
        let key = RecipeGuide.catalogueNameKey(word)
        return colorWords[key] ?? (knownColors.contains(key) ? key : nil)
    }

    static func material(_ word: String) -> String? {
        let key = RecipeGuide.catalogueNameKey(word)
        return materialWords[key] ?? (knownMaterials.contains(key) ? key : nil)
    }

    static func currency(_ word: String) -> String? { currencies[RecipeGuide.catalogueNameKey(word)] }

    static var feelChoices: [String] { moods.compactMap(\.names.first) }
    static var colorChoices: [String] { knownColors.sorted() }
    static var materialChoices: [String] { knownMaterials.sorted() }

    let feel: String
    private var colors, materials: [String]
    private var words: [String] = []
    private var own: [String] = []

    var understood: Bool { !colors.isEmpty || !materials.isEmpty || !words.isEmpty || !own.isEmpty }

    private static func tokens(_ text: String) -> [String] {
        RecipeGuide.catalogueNameKey(text).split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static func mentions(_ word: String, in tokens: [String]) -> Bool {
        if word.hasSuffix("*") {
            let prefix = String(word.dropLast())
            return tokens.contains { $0.hasPrefix(prefix) }
        }
        return tokens.contains { $0 == word || $0 == word + "s" || $0 == word + "es" }
    }

    init(_ question: DecoratingGuide.Question, pieces: [FurniturePiece]) {
        feel = RecipeGuide.catalogueNameKey(question.feel)
        colors = question.colors
        materials = question.materials
        let said = Self.tokens(feel)
        let active = Self.moods.filter { !Set($0.names).isDisjoint(with: said) }
        for mood in active {
            if question.colors.isEmpty { colors += mood.colors }
            if question.materials.isEmpty { materials += mood.materials }
            words += mood.words
        }
        colors += said.compactMap(Self.color)
        materials += said.compactMap(Self.material)
        func unique(_ traits: [String]) -> [String] {
            var seen = Set<String>()
            return traits.filter { seen.insert($0).inserted }
        }
        colors = unique(colors)
        materials = unique(materials)
        words = unique(words)
        let known = Set(Self.moods.flatMap(\.names)).union(Self.plain)
        let names = pieces.map { Self.tokens($0.name) }
        for word in said where word.count >= 3 && !known.contains(word) && Self.color(word) == nil && Self.material(word) == nil {
            let singular = word.hasSuffix("s") ? String(word.dropLast()) : word
            guard !own.contains(singular), !words.contains(singular), !known.contains(singular),
                  names.contains(where: { Self.mentions(singular, in: $0) }) else { continue }
            own.append(singular)
        }
    }

    struct Match {
        var score: Double = 0
        var reasons: [String] = []
        mutating func add(_ points: Double, _ reason: String) {
            score += points
            reasons.append(reason)
        }
    }

    func names(_ theme: String) -> Bool {
        let key = RecipeGuide.catalogueNameKey(theme)
        return key.count > 1 && feel.contains(key)
    }

    func match(_ theme: String, pieces: [FurniturePiece], copy: AdviceLanguage) -> Match {
        var result = Match()
        if names(theme) { result.add(4, copy.core("you named this set")) }
        let name = Self.tokens(theme)
        let hints = words.filter { Self.mentions($0, in: name) }
        if !hints.isEmpty { result.add(Double(hints.count * 2), copy.core("its name suggests %@", Self.spoken(hints))) }
        let count = pieces.count
        for (traits, field) in [(colors, \FurniturePiece.colors), (materials, \FurniturePiece.materials)] {
            for trait in traits {
                let hits = pieces.filter { $0[keyPath: field].contains(trait) }.count
                if hits * 3 >= count {
                    result.add(Double(hits) / Double(count), copy.core("%@ of %@ pieces are %@", hits, count, Self.spoken([trait])))
                }
            }
        }
        for word in own {
            let hits = pieces.filter { Self.mentions(word, in: Self.tokens($0.name)) }.count
            if hits > 0 { result.add(2 * Double(hits) / Double(count), copy.core("%@ of %@ pieces have “%@” in their name", hits, count, word)) }
        }
        if hints.isEmpty && !words.isEmpty {
            let hits = pieces.filter { piece in
                let text = Self.tokens(piece.name + " " + piece.description)
                return words.contains { Self.mentions($0, in: text) }
            }.count
            if hits > 0 { result.add(Double(hits) / Double(count), copy.core("%@ of %@ names or descriptions suggest this feel", hits, count)) }
        }
        return result
    }

    /// `asked` holds the kinds the player named, such as “reading chair”.
    func match(_ piece: FurniturePiece, asked: [String] = [], copy: AdviceLanguage) -> Match {
        var result = Match()
        let name = Self.tokens(piece.name)
        let carried = asked.map(ItemKind.headWord).filter { !own.contains($0) && ItemKind.names(piece, $0) }
        if !carried.isEmpty {
            let words = carried.map { "“\($0)”" }
            result.add(4, copy.core("its name has %@", copy.usesLocalizedProse ? copy.names(words) : words.joined(separator: " and ")))
        }
        for word in own where Self.mentions(word, in: name) { result.add(4, copy.core("its name has %@", "“\(word)”")) }
        let traits = colors.filter(piece.colors.contains) + materials.filter(piece.materials.contains)
        if !traits.isEmpty { result.add(Double(traits.count), Self.spoken(traits)) }
        let text = name + Self.tokens(piece.description)
        let hints = words.filter { Self.mentions($0, in: text) }
        if !hints.isEmpty { result.add(1.5 * Double(hints.count), copy.core("its name or description suggests %@", Self.spoken(hints))) }
        return result
    }

    private static func spoken(_ words: [String]) -> String {
        words.map { $0.replacingOccurrences(of: "*", with: "").replacingOccurrences(of: "-", with: " ") }.joined(separator: ", ")
    }
}
