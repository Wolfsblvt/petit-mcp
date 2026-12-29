import Testing
@testable import PlanetCore

struct SproutSignpostTests {
    @Test(arguments: [
        ("Welche Tiere verschwinden nach dem Winter?", GameLanguage.deu, SproutSignpost.leaving(.winter)),
        ("What can I catch at the river right now?", .eng, .catchNow(habitat: "river")),
        ("What do turnips sell for?", .eng, .price("turnips")),
        ("Can you water my crops for me while I'm away?", .eng, .cannotWater),
        ("Was kostet das nächste Haus?", .deu, .house),
        ("Who can read my journal?", .eng, .journalPrivacy),
        ("What should I give to Tansy?", .eng, .gifts("tansy")),
        ("What ingredients do I need for Mushroom Soup?", .eng, .recipe("mushroom soup")),
        ("What should I do first? I have 10 minutes.", .eng, .firstMove(minutes: 10)),
        ("Where should I sell my harvest?", .eng, .market)
    ])
    func directAnswers(question: String, language: GameLanguage, expected: SproutSignpost) {
        #expect(SproutSignpost(question, language: language) == expected)
    }

    @Test(arguments: [
        ("Wie angle ich? Ich stehe am Wasser und hab das noch nie gemacht.", GameLanguage.deu, "Angeln"),
        ("How does fishing work? I cast my line 3 times and nothing happened.", .eng, "fishing"),
        ("Wie komme ich an die Bäume? Ich brauche Holz.", .deu, "Axt"),
        ("Meine Figur ist plötzlich voll langsam und kann nicht mehr rennen. Was ist los und was hilft?", .deu, "keine Kraft"),
        ("wie besuche ich den planeten von meiner cousine??", .deu, "Sternencode"),
        ("how do i walk around on my flatmate's planet?", .eng, "star code")
    ])
    func howToUsesTheSameFixedTopic(question: String, language: GameLanguage, search: String) throws {
        let topic = try #require(GameGuideSearch(search, language: language))
        #expect(SproutSignpost(question, language: language) == .guide(topic))
    }

    @Test func slowCropsAreNotATiredCharacter() throws {
        let crops = try #require(GameGuideSearch("pflanzen", language: .deu))
        #expect(SproutSignpost("Warum wachsen meine Pflanzen so langsam?", language: .deu) == .guide(crops))
        #expect(SproutSignpost("Why do my crops grow so slow?", language: .eng) == nil)
        #expect(GameGuideSearch("langsam", language: .deu)?.topic.english == GameGuideSearch("müde", language: .deu)?.topic.english)
    }

    @Test func unrecognisedQuestionHasNoTopic() {
        #expect(SproutSignpost("Could you turn my lamp off?", language: .eng) == nil)
    }
}
