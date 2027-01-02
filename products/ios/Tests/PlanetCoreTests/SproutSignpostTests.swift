import Foundation
import Testing
@testable import PlanetCore

struct SproutSignpostTests {
    @Test(arguments: [
        ("Welche Tiere verschwinden nach dem Winter?", GameLanguage.deu, SproutSignpost.leaving(.winter)),
        ("What can I catch at the river right now?", .eng, .catchNow(habitat: "river")),
        ("What do turnips sell for?", .eng, .price(nil)),
        ("Can you water my crops for me while I'm away?", .eng, .cannotAct(.crops)),
        ("Was kostet das nächste Haus?", .deu, .house),
        ("Who can read my journal?", .eng, .journalPrivacy),
        ("What should I give to Tansy?", .eng, .gifts(nil)),
        ("What should I give Manna?", .eng, .gifts(nil)),
        ("Was kann ich Manna schenken?", .deu, .gifts(nil)),
        ("What ingredients do I need for Mushroom Soup?", .eng, .recipe(nil)),
        ("What should I do first? I have 10 minutes.", .eng, .firstMove(minutes: 10)),
        ("Where should I sell my harvest?", .eng, .market),
        ("Can you take a screenshot of the planet for me?", .eng, .cannotAct(.photo)),
        ("kannst du einen nachbarn umsiedeln", .deu, .cannotAct(.move)),
        ("welcher bewohner hat als nächstes geburstag", .deu, .page(.birthdays)),
        ("how do I actually cook a soup please", .eng, .recipe(nil)),
        ("Was kann ich denn aus Kartoffeln und Pilzen machen?", .deu, .page(.pantry)),
        ("where can i get seeds", .eng, .page(.shop)),
        ("Was schwimmt denn spätabends so herum?", .deu, .page(.evening)),
        ("can i put in any codes for prizes", .eng, .page(.codes)),
        ("wann fängt der neue spieltag an", .deu, .page(.reset)),
        ("done my watering and fishing, give me one small thing", .eng, .firstMove(minutes: nil)),
        ("What can I catch tonight?", .eng, .page(.evening)),
        ("Welche Fische kann ich heute Abend fangen?", .deu, .page(.evening)),
        ("What do I need for Mushroom Soup?", .eng, .recipe(nil)),
        ("What is needed for Mushroom Soup?", .eng, .recipe(nil)),
        ("no fishing. surprise me", .eng, .firstMove(minutes: nil)),
        ("Kein Angeln. Gib mir irgendwas Kleines", .deu, .firstMove(minutes: nil))
    ])
    func directAnswers(question: String, language: GameLanguage, expected: SproutSignpost) {
        #expect(SproutSignpost(question, language: language) == expected)
    }

    @Test(arguments: [
        ("Cheap gifts for Manna?", GameLanguage.eng),
        ("Günstiges Geschenk für Manna?", .deu),
        ("I've just seen Manna, what can I give her?", .eng),
        ("What should I give Mann?", .eng),
        ("Was kann ich Manna schenken?", .deu)
    ])
    func quickGiftUsesTheBundledPick(question: String, language: GameLanguage) throws {
        let intent = try #require(SproutSignpost(question, language: language))
        let answer = try #require(intent.quickGift(in: question, language: language))
        #expect(answer.slug == "manna")
        #expect(answer.row.first.basis == .category)
        #expect(EasyGifts.localized(answer.row.first.item, language: "eng") == "White Flower")
        #expect(EasyGifts.localized(answer.row.first.item, language: "deu") == "Weiße Blume")
    }

    @Test(arguments: [
        "Cheap gifts for Manna and Heyu?",
        "Cheap gifts for Manna and someone else?",
        "Cheap gifts for an unknown Neighbor?",
        "What can I give Manna for her birthday?",
        "Can I give Manna a White Flower?",
        "What gifts does Manna love?"
    ])
    func otherGiftQuestionsDoNotBecomeQuickPicks(question: String) {
        let intent = SproutSignpost(question, language: .eng)
        #expect(intent?.quickGift(in: question, language: .eng) == nil)
    }

    @Test func quickGiftDoesNotChooseBetweenSharedNames() throws {
        let row = try #require(EasyGifts.guide["manna"])
        let question = "Cheap gifts for Mann?"
        let intent = try #require(SproutSignpost(question, language: .eng))
        #expect(intent.quickGift(in: question, language: .eng, guide: ["manna": row, "another": row]) == nil)
    }

    @Test(arguments: [
        ("Wie angle ich? Ich stehe am Wasser und hab das noch nie gemacht.", GameLanguage.deu, "Angeln"),
        ("How does fishing work? I cast my line 3 times and nothing happened.", .eng, "fishing"),
        ("Wie komme ich an die Bäume? Ich brauche Holz.", .deu, "Axt"),
        ("Meine Figur ist plötzlich voll langsam und kann nicht mehr rennen. Was ist los und was hilft?", .deu, "keine Kraft"),
        ("wie besuche ich den planeten von meiner cousine??", .deu, "Sternencode"),
        ("wie komm ich auf den planeten von meinem bruder?", .deu, "Sternencode"),
        ("how do i walk around on my flatmate's planet?", .eng, "star code")
    ])
    func howToUsesTheSameFixedTopic(question: String, language: GameLanguage, search: String) throws {
        let topic = try #require(GameGuideSearch(search, language: language))
        #expect(SproutSignpost(question, language: language) == .guide(topic))
    }

    @Test func slowCropsAreNotATiredCharacter() throws {
        let german = try #require(GameGuideSearch("Warum wachsen meine Pflanzen so langsam?", language: .deu))
        let english = try #require(GameGuideSearch("Why do my crops grow so slow?", language: .eng))
        #expect(SproutSignpost("Warum wachsen meine Pflanzen so langsam?", language: .deu) == .guide(german))
        #expect(SproutSignpost("Why do my crops grow so slow?", language: .eng) == .guide(english))
        #expect(english.topic.english == german.topic.english)
        #expect(GameGuideSearch("langsam", language: .deu)?.topic.english == GameGuideSearch("müde", language: .deu)?.topic.english)
    }

    @Test func competingQuestionsDoNotPretendToHaveOneAnswer() {
        #expect(SproutSignpost("Can I catch fish now, and when is the next birthday?", language: .eng) == nil)
        #expect(SproutSignpost("How do I fish and how do I take photos?", language: .eng) == nil)
    }

    @Test func theQuestionCountsMoreThanTheStoryAroundIt() throws {
        let fishing = try #require(GameGuideSearch("How do I fish?", language: .eng))
        #expect(SproutSignpost("My neighbor wants stone. How do I fish? I found a rod.", language: .eng) == .guide(fishing))
        #expect(SproutSignpost("Winter is almost over. Which animals leave the planet this season?", language: .eng) == .leaving(.winter))
        #expect(SproutSignpost("I have ten strawberries. What do they sell for?", language: .eng) == .price(nil))
        #expect(SproutSignpost("Ich möchte eine Pilzsuppe kochen. Was kommt da hinein?", language: .deu) == .recipe(nil))
    }

    @Test func anUnclearQuestionOffersItsLikelyTopics() {
        func titles(_ question: String, _ language: GameLanguage) -> [String] {
            SproutSignpost.suggestions(for: question, language: language).compactMap { suggestion in
                guard case .guide(let guide) = suggestion else { return nil }
                return guide.title
            }
        }
        #expect(SproutSignpost("I saw a snowman near the museum", language: .eng) == nil)
        #expect(titles("I saw a snowman near the museum", .eng) == ["Build a snowman", "Donate creatures"])
        #expect(titles("Schneemann neben dem Museum", .deu) == ["Einen Schneemann bauen", "Lebewesen abgeben"])
        #expect(Array(SproutSignpost.suggestions(for: "Can I catch fish now, and when is the next birthday?", language: .eng)
            .prefix(2)) == [.catchNow(habitat: nil), .page(.birthdays)])
        #expect(SproutSignpost.suggestions(for: "Could you turn my lamp off?", language: .eng).isEmpty)
    }

    @Test func languagesWithoutSpacesStillMatchTheirWords() {
        let line = QuestionWords("10分で今どの魚が釣れる")
        #expect(line.has("魚"))
        #expect(line.has("釣れる"))
        #expect(!line.has("虫"))
        #expect(line.tokens.starts(with: ["10", "分"]))
        #expect(QuestionWords.sentences("川にいる。何が釣れる？").map { $0.isQuestion } == [false, true])
    }

    @Test(arguments: [GameLanguage.eng, .deu])
    func everyTopicHasAShortTitle(language: GameLanguage) throws {
        let topics = try #require(GameGuideSearch.vocabularies[language.rawValue]?.topics)
        #expect(topics.allSatisfy { ($0.title ?? "").isEmpty == false })
    }

    @Test func askingHowDoesNotAskSproutToAct() throws {
        let crops = try #require(GameGuideSearch("watering crops", language: .eng))
        #expect(SproutSignpost("Could you tell me how to water my crops?", language: .eng) == .guide(crops))
    }

    @Test func pluralNamesResolveAcrossGameLanguagesAndDifferentItemsCompete() throws {
        let decoder = JSONDecoder()
        let german = try decoder.decode([IndexName].self, from: Data("""
        [{"id":"crop.1","name":"Erdbeere"},{"id":"crop.2","name":"Himbeere"}]
        """.utf8))
        let english = try decoder.decode([IndexName].self, from: Data("""
        [{"id":"crop.1","name":"Strawberry"},{"id":"crop.2","name":"Raspberry"}]
        """.utf8))
        let rows = zip(german, english).map { (row: $0.0, english: Optional($0.1)) }
        let price = SproutSignpost.price(nil)
        #expect(price.matchingName(in: QuestionWords("was bekomme ich für Erdbeeren"), language: .deu, rows: rows)
                == .price("Strawberry"))
        #expect(price.matchingName(in: QuestionWords("how much for strawberries"), language: .deu, rows: rows)
                == .price("Strawberry"))
        #expect(price.matchingName(in: QuestionWords("strawberries and Himbeeren"), language: .deu, rows: rows) == nil)
    }

    @Test func unrecognisedQuestionHasNoTopic() {
        #expect(SproutSignpost("Could you turn my lamp off?", language: .eng) == nil)
    }

    @Test func guideToolKeepsItsExistingChapterSelection() {
        #expect(GameGuideSearch.toolTopic("wood")?.topic.english == "Life Guide: How do I use the Mattock?")
        #expect(GameGuideSearch.toolTopic("camera") == nil)
        #expect(GameGuideSearch("camera", language: .eng)?.topic.english == "Life Guide: How do I take photos?")
    }
}
