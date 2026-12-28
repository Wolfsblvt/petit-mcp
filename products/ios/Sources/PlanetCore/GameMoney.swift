/// The currency names used by the game. Keep these in step with the servers' compact.MONEY
/// so even a saved sale or a price estimate made offline can use the player's words.
public enum GameMoney {
    private static let names = [
        "deu": ["Dough": "Moneten", "Footprint": "Fußspuren", "Omni-Voucher": "Omni-Gutschein"],
        "fra": ["Dough": "Sous", "Footprint": "Empreinte", "Omni-Voucher": "Omni-bon"],
        "spa": ["Dough": "Monedas", "Footprint": "Huellas", "Omni-Voucher": "Omnicupón"],
        "por": ["Dough": "Dindim", "Footprint": "Pegada", "Omni-Voucher": "Omnicupom"],
        "ita": ["Dough": "Moneta", "Footprint": "Impronte", "Omni-Voucher": "Omnicoupon"],
        "rus": ["Dough": "Монетка", "Footprint": "Веха", "Omni-Voucher": "Купон Биосферикума"],
        "tur": ["Dough": "Jeton", "Footprint": "Ayak İzi", "Omni-Voucher": "Çok Amaçlı Kupon"],
        "vie": ["Dough": "Xu", "Footprint": "Dấu Chân", "Omni-Voucher": "Voucher Vạn Tượng"],
        "tha": ["Dough": "เงินโด", "Footprint": "รอยเท้า", "Omni-Voucher": "คูปองโอมนิ"],
        "jpn": ["Dough": "コイン", "Footprint": "トレイル", "Omni-Voucher": "万象チケット"],
        "kor": ["Dough": "코인", "Footprint": "발자취", "Omni-Voucher": "만물 바우처"],
        "chs": ["Dough": "碎钱", "Footprint": "足迹", "Omni-Voucher": "万象礼券"],
        "cht": ["Dough": "碎錢", "Footprint": "足跡", "Omni-Voucher": "萬象禮券"]
    ]

    public static func name(_ currency: String, language: String) -> String {
        names[language]?[currency] ?? currency
    }

    /// Give Sprout the same words for tools that return English labels or use a typed call without language.
    public static var guide: String {
        let currencies = ["Dough", "Footprint", "Omni-Voucher"]
        let lines = CatalogueReader.languageCodes.filter { $0 != "eng" }.map { code in
            code + " · " + currencies.map { name($0, language: code) }.joined(separator: " / ")
        }
        return (["Dough / Footprint / Omni-Voucher"] + lines).joined(separator: "\n")
    }
}
