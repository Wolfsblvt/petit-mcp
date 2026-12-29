import Foundation
@testable import PlanetCore
@testable import PlanetTools
import XCTest

/// Where an everyday question leads when no model answers it. The app decides from the words alone, on the phone.
final class SproutSignpostTests: XCTestCase {
    private typealias Case = (question: String, leadsTo: SproutSignpost?)

    private func check(_ cases: [Case], playerLanguage: String, line: UInt = #line) {
        for (question, leadsTo) in cases {
            XCTAssertEqual(SproutSignpost(question, playerLanguage: playerLanguage), leadsTo, question, line: line)
        }
    }

    func testEnglishQuestionsLeadToTheirPlaceAndOthersAreLeftToTheModel() {
        check([
            ("how much does one strawberry sell for", .price(item: "strawberry")),
            ("What do I need for mushroom soup?", .recipe(dish: "mushroom soup")),
            ("what do I need to cook a mushroom soup", .recipe(dish: "mushroom soup")),
            ("What's in the Berry Tart?", .recipe(dish: "berry tart")),
            ("ingredients for apple pie", .recipe(dish: "apple pie")),
            ("How do I make jam", .recipe(dish: "jam")),
            ("how do I make money", nil),
            ("recipe for fish stew", .recipe(dish: "fish stew")),
            ("pumpkin soup recipe", .recipe(dish: "pumpkin soup")),
            ("Hey Sprout, what is a strawberry worth?", .price(item: "strawberry")),
            ("How much do 5 strawberries sell for?", .price(item: "strawberries")),
            ("how much can I get for my plums", .price(item: "plums")),
            ("price of a pear", .price(item: "pear")),
            ("what does a lobster go for", .price(item: "lobster")),
            ("how much is it worth", nil),
            ("What does the next house cost?", .nextHouse),
            ("what do I need for the next house", .nextHouse),
            ("How much is a bigger house?", .nextHouse),
            ("how do I upgrade my house", .nextHouse),
            ("What does Glenn like?", .gifts(neighbor: "glenn")),
            ("what should I give Trixie", .gifts(neighbor: "trixie")),
            ("gift ideas for Vale", .gifts(neighbor: "vale")),
            ("Glenn's favorite gifts", .gifts(neighbor: "glenn")),
            ("what would I like", nil),
            ("What can I catch right now?", .catchNow),
            ("what fish are out tonight", .catchNow),
            ("what's biting", .catchNow),
            ("What should I do first?", .firstMove(minutes: nil)),
            ("What can I do? I've got 20 minutes", .firstMove(minutes: 20)),
            ("I have 10 minutes", .firstMove(minutes: 10)),
            ("where do I start", .firstMove(minutes: nil)),
            ("Where should I sell my harvest today?", .market),
            ("how are the prices today", .market),
            ("Who can read my journal?", .whoReads),
            ("where does my question go", .whoReads),
            ("Is my journal private?", .whoReads),
            ("what is sent", .whoReads),
            ("does anything leave my phone", .whoReads),
            ("Who are you?", .whoIsSprout),
            ("what can I ask you", .whoIsSprout),
            ("Why did I move the bench across the river last winter?", nil),
            ("What should I plant if I only log in once a day?", nil),
            ("What do I need for the soup I promised Glenn with my 12 mushrooms and 3 butter?", nil),
            ("hello", nil),
            ("Remember this", nil),
            ("I gave Glenn 3 strawberries and he loved them", nil),
            ("Was mag Glenn?", nil),
            ("How much do I get for a strawberry", .price(item: "strawberry")),
            ("What should I give Glenn", .gifts(neighbor: "glenn")),
            ("What do I need for", nil),
            ("How much do I get for", nil),
            ("What should I give", nil),
            ("Where did I leave “Berry Tart”? What’s one thing I could do next?", nil),
            ("What did I save for “Berry Tart”? Leave its status as it is.", nil),
            ("What did I write about “pond” on this planet? What could I look for next?", nil),
            ("Using my saved shop, what should I sell at home? Compare 12 × Strawberry.", nil),
            ("Using the sample shop, what are the fewest units I could sell for at least 500 Dough? Compare 12 × Strawberry.", nil),
        ], playerLanguage: "en")
    }

    func testGermanQuestionsLeadToTheirPlaceAndEnglishStillWorksBesideThem() {
        check([
            ("Welche Zutaten brauche ich für Pilzsuppe?", .recipe(dish: "pilzsuppe")),
            ("Womit soll ich anfangen? Ich habe 15 Minuten.", .firstMove(minutes: 15)),
            ("Wer kann mein Tagebuch lesen?", .whoReads),
            ("Wer ist Sprout?", .whoIsSprout),
            ("Was brauche ich für eine Pilzsuppe", .recipe(dish: "pilzsuppe")),
            ("Was kommt in den Apfelkuchen rein?", .recipe(dish: "apfelkuchen")),
            ("Wie koche ich Fischeintopf?", .recipe(dish: "fischeintopf")),
            ("Rezept für Beerentorte", .recipe(dish: "beerentorte")),
            ("Wie mache ich Geld", nil),
            ("Was bringt eine Erdbeere?", .price(item: "erdbeere")),
            ("Wie viele Moneten bringt das?", nil),
            ("Was ist ein Hummer wert?", .price(item: "hummer")),
            ("Was kostet das nächste Haus?", .nextHouse),
            ("Was brauche ich für ein größeres Haus?", .nextHouse),
            ("Wie bekomme ich das nächste Haus", .nextHouse),
            ("Wie viel bekomme ich für meine Pflaumen?", .price(item: "pflaumen")),
            ("Was mag Glenn?", .gifts(neighbor: "glenn")),
            ("Was mag Glenn am liebsten", .gifts(neighbor: "glenn")),
            ("Was schenke ich Trixie?", .gifts(neighbor: "trixie")),
            ("Was kann ich Vale schenken?", .gifts(neighbor: "vale")),
            ("Geschenk für Glenn", .gifts(neighbor: "glenn")),
            ("Was kann ich jetzt fangen?", .catchNow),
            ("Was kann ich heute Abend angeln", .catchNow),
            ("Was beißt gerade?", .catchNow),
            ("Was soll ich als Erstes tun?", .firstMove(minutes: nil)),
            ("Was soll ich jetzt machen? Ich habe nur 10 Minuten", .firstMove(minutes: 10)),
            ("Ich habe 20 Minuten Zeit", .firstMove(minutes: 20)),
            ("Wo soll ich meine Ernte verkaufen?", .market),
            ("Wie sind die Preise heute?", .market),
            ("Wer liest mit?", .whoReads),
            ("Wohin geht meine Frage?", .whoReads),
            ("Wo liegt mein Text?", .whoReads),
            ("Ist mein Tagebuch privat?", .whoReads),
            ("Verlässt etwas das Handy?", .whoReads),
            ("Was kann ich fragen?", .whoIsSprout),
            ("Was kannst du?", .whoIsSprout),
            ("what does a strawberry sell for", .price(item: "strawberry")),
            ("Warum habe ich die Bank letzten Winter über den Fluss gestellt?", nil),
            ("Ich habe Glenn 3 Erdbeeren geschenkt", nil),
            ("Was brauche ich für Pilzsuppe", .recipe(dish: "pilzsuppe")),
            ("Wie viel bekomme ich für eine Erdbeere", .price(item: "erdbeere")),
            ("Was schenke ich Glenn", .gifts(neighbor: "glenn")),
            ("Was brauche ich für", nil),
            ("Wie viel bekomme ich für", nil),
            ("Was schenke ich", nil),
            ("Wo bin ich bei „Beerentorte“ stehen geblieben? Was könnte ich als Nächstes tun?", nil),
            ("Was habe ich auf diesem Planeten zu „Teich“ notiert? Wonach könnte ich als Nächstes suchen?", nil),
            ("Was soll ich zu Hause verkaufen? Nutze die Daten aus meinem gespeicherten Laden und vergleiche 12 × Erdbeere.", nil),
            ("Wie komme ich mit möglichst wenigen Einheiten auf mindestens 500 Moneten? Nutze die Daten aus dem Beispielladen und vergleiche 12 × Erdbeere.", nil),
            ("Was habe ich für „Beerentorte“ gespeichert? Lass den Status so, wie er ist.", nil),
        ], playerLanguage: "de")
    }

    func testARegionalGermanAndALanguageWithoutPhrases() {
        XCTAssertEqual(SproutSignpost("Wer ist Sprout?", playerLanguage: "de-DE"), .whoIsSprout)
        XCTAssertNil(SproutSignpost("Wer ist Sprout?", playerLanguage: "und"))
        XCTAssertEqual(SproutSignpost("Who is Sprout?", playerLanguage: "und"), .whoIsSprout)
    }

    func testANameIsShortPlainWordsOrTheQuestionIsLeftAlone() {
        // Counts, pronouns and whole sentences are not the name of a dish, an item or a Neighbor.
        XCTAssertEqual(SproutSignpost("How much do 5 strawberries sell for?"), .price(item: "strawberries"))
        XCTAssertNil(SproutSignpost("how much is it worth"))
        XCTAssertNil(SproutSignpost("What do I need for the soup I promised Glenn with my 12 mushrooms and 3 butter?"))
        XCTAssertNil(SproutSignpost(""))
        XCTAssertNil(SproutSignpost("   "))
    }

    func testOneListedDishIsReadFromTheLinesOfANameSearch() {
        XCTAssertEqual(RecipeLookup.slugs(in: "1 recipe matches.\nMushroom Soup (slug: mushroom-soup)"), ["mushroom-soup"])
        XCTAssertEqual(RecipeLookup.slugs(in: "Berry Tart (slug: berry-tart)\nBerry Jam (slug: berry-jam)"),
                       ["berry-tart", "berry-jam"])
        XCTAssertEqual(RecipeLookup.slugs(in: "No recipe matches “soup of the day”."), [])
        // A slug is only ever what the catalogue wrote, never words lifted from a sentence.
        XCTAssertEqual(RecipeLookup.slugs(in: "Try (slug: Not A Slug) again"), [])
    }
}
