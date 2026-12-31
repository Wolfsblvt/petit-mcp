import Foundation

/// A bundled answer for Rebella's stone interaction, which the community guide catalogue does not index.
enum RebellaStoneGuide {
    private static let englishSource = URL(string: "https://tooltip.gg/petit-planet/tutorials/how-do-i-have-rebella-guess-the-quality-of-stones-and-crack-them-open/")!

    static func passage(language: GameLanguage) -> CatalogueReader.GuidePassage {
        let german = language == .deu
        let title = german ? "Welche Steine kann Rebella heute öffnen?" : "Which stones can Rebella open today?"
        let text = german ? germanText : englishText
        return .init(title: title, text: text, path: "/guides/rebella-stone-guessing", linkedSource: englishSource)
    }

    private static let englishText = """
    First, Rebella must live on your planet and have Bond level 4. Mining an ore deposit can give you an Unidentified Stone; the drop is a chance, not a daily guarantee. Give each stone to Rebella once so she can guess its quality and return it. Only a guessed stone can be brought back to crack open.

    Guessing has no daily limit, but Rebella can crack open three stones per day. With four stones, ask her to guess all four, then choose three guessed stones to open today. If rare minerals are your goal, prioritize stones she guessed Rare: that rating gives a better chance than Common or Impure, but it does not promise a particular result. Keep any Rough Gemstone: Rebella turns it into furniture and sends it by PuffPost the next day.

    Sources: Tooltip.GG's tutorial (checked 31 Dec 2026) and the BWiki life guide, updated 21 Dec 2026. Both describe the Bond requirement, the guessed-stone return trip, three daily openings and next-day furniture mail; the quality odds are community-reported chances, not guarantees. Chinese reference: https://wiki.biligame.com/xbgd/%E7%94%9F%E6%B4%BB%E6%8C%87%E5%8D%97/%E5%A6%82%E4%BD%95%E4%B8%8E%E7%83%AD%E8%B4%9D%E5%B0%94%E7%8C%9C%E7%9F%B3%E5%92%8C%E5%BC%80%E7%9F%B3%EF%BC%9F
    """

    private static let germanText = """
    Zuerst muss Rebella auf deinem Planeten wohnen und Vertrautheit auf Stufe 4 haben. Beim Abbau eines Erzvorkommens kannst du einen unbekannten Stein erhalten; der Fund ist eine Chance, keine tägliche Garantie. Gib jeden Stein einmal Rebella, damit sie seine Qualität schätzt und ihn zurückgibt. Nur einen geschätzten Stein kannst du zum Öffnen wieder zu ihr bringen.

    Die Qualität schätzen zu lassen hat kein Tageslimit, aber Rebella kann pro Tag drei Steine öffnen. Hast du vier Steine, lass alle vier schätzen und wähle anschließend drei davon zum Öffnen aus. Wenn du auf seltene Erze hoffst, nimm bevorzugt Steine mit der Schätzung „selten“: Dabei ist die Chance höher als bei gewöhnlichen oder unreinen Steinen. Das ist keine Garantie für einen bestimmten Fund. Hebe jeden Roh-Edelstein auf: Rebella verarbeitet ihn zu einem Möbelstück und schickt es am nächsten Tag per Flugpost.

    Quellen: das Tutorial von Tooltip.GG (geprüft am 31.12.2026) und der BWiki-Lebensratgeber, aktualisiert am 21.12.2026. Beide nennen die Vertrautheitsstufe, den Rückweg mit geschätztem Stein, drei Öffnungen pro Tag und Möbel per Post am Folgetag. Qualitätschancen sind Community-Angaben, keine Zusage. Chinesische Referenz: https://wiki.biligame.com/xbgd/%E7%94%9F%E6%B4%BB%E6%8C%87%E5%8D%97/%E5%A6%82%E4%BD%95%E4%B8%8E%E7%83%AD%E8%B4%9D%E5%B0%94%E7%8C%9C%E7%9F%B3%E5%92%8C%E5%BC%80%E7%9F%B3%EF%BC%9F
    """
}
